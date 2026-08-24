// Test harness — dependency-free so it runs with plain swiftc.
// SwiftPM cannot build here: this CommandLineTools install ships a
// libPackageDescription.dylib exporting no symbols. See docs/BUILDING.md.

import Foundation

nonisolated(unsafe) var failures = 0
nonisolated(unsafe) var checks = 0
nonisolated(unsafe) var currentTest = ""

func expect(_ cond: Bool, _ msg: String = "", file: String = #file, line: Int = #line) {
    checks += 1
    if !cond {
        failures += 1
        let f = (file as NSString).lastPathComponent
        print("  FAIL \(currentTest) — \(f):\(line) \(msg)")
    }
}

func require<T>(_ value: T?, file: String = #file, line: Int = #line) -> T {
    if let v = value { return v }
    failures += 1
    let f = (file as NSString).lastPathComponent
    print("  FAIL \(currentTest) — \(f):\(line) required a value, got nil")
    fatalError("unrecoverable: required nil in \(currentTest)")
}

func run(_ name: String, _ body: () -> Void) {
    currentTest = name
    body()
}

import Foundation

// Helpers ---------------------------------------------------------------

private func rtp(seq: UInt16, ts: UInt32 = 1000, marker: Bool = false,
                 payload: [UInt8], padding: Int = 0, csrc: Int = 0) -> RTPPacket {
    var bytes: [UInt8] = [0x80 | UInt8(csrc), marker ? 0xE0 : 0x60]
    if padding > 0 { bytes[0] |= 0x20 }
    bytes += [UInt8(seq >> 8), UInt8(seq & 0xFF)]
    bytes += [UInt8(ts >> 24), UInt8((ts >> 16) & 0xFF), UInt8((ts >> 8) & 0xFF), UInt8(ts & 0xFF)]
    bytes += [0, 0, 0, 0] // SSRC
    bytes += [UInt8](repeating: 0xAA, count: csrc * 4)
    bytes += payload
    if padding > 0 {
        bytes += [UInt8](repeating: 0, count: padding - 1) + [UInt8(padding)]
    }
    return RTPPacket(Data(bytes))!
}

/// Splits AVCC output back into its NAL units so tests can assert on structure.
private func nals(_ data: Data) -> [[UInt8]] {
    var out: [[UInt8]] = []
    var i = 0
    let b = [UInt8](data)
    while i + 4 <= b.count {
        let len = Int(b[i]) << 24 | Int(b[i+1]) << 16 | Int(b[i+2]) << 8 | Int(b[i+3])
        i += 4
        guard len > 0, i + len <= b.count else { break }
        out.append(Array(b[i..<(i+len)]))
        i += len
    }
    return out
}

// RTP parsing -----------------------------------------------------------

func parsesBasicRTPHeader() {
    let p = rtp(seq: 42, ts: 9000, marker: true, payload: [0x61, 0x01, 0x02])
    expect(p.sequence == 42)
    expect(p.timestamp == 9000)
    expect(p.marker == true)
    expect([UInt8](p.payload) == [0x61, 0x01, 0x02])
}

func skipsCSRCEntries() {
    let p = rtp(seq: 1, payload: [0x61, 0xFF], csrc: 3)
    expect([UInt8](p.payload) == [0x61, 0xFF])
}

func stripsPadding() {
    let p = rtp(seq: 1, payload: [0x61, 0xFF], padding: 4)
    expect([UInt8](p.payload) == [0x61, 0xFF])
}

func rejectsTruncatedPacket() {
    expect(RTPPacket(Data([0x80, 0x60, 0x00])) == nil)
}

func rejectsWrongVersion() {
    // version 1 instead of 2
    expect(RTPPacket(Data([0x40, 0x60, 0, 1, 0,0,0,0, 0,0,0,0, 0x61])) == nil)
}

// Single NAL ------------------------------------------------------------

func emitsSingleNALOnMarker() {
    let d = H264Depacketizer()
    let unit = d.append(rtp(seq: 1, marker: true, payload: [0x61, 0xAA, 0xBB]))
    let u = require(unit)
    expect(nals(u.data) == [[0x61, 0xAA, 0xBB]])
    expect(u.isKeyframe == false)
}

func marksIDRAsKeyframe() {
    let d = H264Depacketizer()
    let u = require(d.append(rtp(seq: 1, marker: true, payload: [0x65, 0x01])))
    expect(u.isKeyframe == true)
}

func lengthPrefixIsFourByteBigEndian() {
    let d = H264Depacketizer()
    let u = require(d.append(rtp(seq: 1, marker: true, payload: [0x61] + [UInt8](repeating: 0, count: 300))))
    let b = [UInt8](u.data)
    expect(Array(b.prefix(4)) == [0x00, 0x00, 0x01, 0x2D]) // 301
}

// FU-A ------------------------------------------------------------------

func reassemblesFUAFragments() {
    let d = H264Depacketizer()
    // NRI=3, type=5 (IDR). indicator 0x7C = F/NRI bits + type 28.
    expect(d.append(rtp(seq: 1, payload: [0x7C, 0x85, 0x01, 0x02])) == nil)   // start
    expect(d.append(rtp(seq: 2, payload: [0x7C, 0x05, 0x03])) == nil)          // middle
    let u = require(d.append(rtp(seq: 3, marker: true, payload: [0x7C, 0x45, 0x04])))

    // Reconstructed header must be NRI from indicator + type from FU header,
    // i.e. 0x65 — NOT 0x7C. This is the classic FU-A bug.
    expect(nals(u.data) == [[0x65, 0x01, 0x02, 0x03, 0x04]])
    expect(u.isKeyframe == true)
    expect(d.brokenFragments == 0)
}

func discardsFragmentWhenSequenceGaps() {
    let d = H264Depacketizer()
    _ = d.append(rtp(seq: 1, payload: [0x7C, 0x85, 0x01]))
    // seq 2 lost; seq 3 arrives mid-fragment
    _ = d.append(rtp(seq: 3, payload: [0x7C, 0x05, 0x03]))
    let u = d.append(rtp(seq: 4, marker: true, payload: [0x7C, 0x45, 0x04]))

    // The corrupt NAL must NOT be emitted — a dropped frame is recoverable,
    // a malformed one can wedge the decoder.
    expect(u == nil || nals(u!.data).isEmpty)
    expect(d.droppedPackets > 0)
    expect(d.brokenFragments > 0)
}

func ignoresOrphanedMiddleFragment() {
    let d = H264Depacketizer()
    _ = d.append(rtp(seq: 1, payload: [0x7C, 0x05, 0xFF])) // middle, no start
    expect(d.brokenFragments == 1)
}

func rejectsTruncatedFUA() {
    let d = H264Depacketizer()
    _ = d.append(rtp(seq: 1, payload: [0x7C, 0x85])) // no body
    expect(d.brokenFragments == 1)
}

// STAP-A ----------------------------------------------------------------

func splitsSTAPAAggregate() {
    let d = H264Depacketizer()
    // STAP-A: hdr 0x78, then [len][nal] pairs — SPS then PPS.
    let payload: [UInt8] = [0x78,
                            0x00, 0x04, 0x67, 0x42, 0xE0, 0x1E,
                            0x00, 0x02, 0x68, 0xCE]
    let u = require(d.append(rtp(seq: 1, marker: true, payload: payload)))
    expect(nals(u.data) == [[0x67, 0x42, 0xE0, 0x1E], [0x68, 0xCE]])
    expect(u.parameterSets.count == 2) // SPS + PPS captured for the decoder
}

func rejectsSTAPAWithOverrunLength() {
    let d = H264Depacketizer()
    // Declares 16 bytes but supplies 2.
    _ = d.append(rtp(seq: 1, marker: true, payload: [0x78, 0x00, 0x10, 0x67, 0x42]))
    expect(d.brokenFragments == 1)
}

// Access unit grouping --------------------------------------------------

func groupsMultipleNALsIntoOneAccessUnit() {
    let d = H264Depacketizer()
    expect(d.append(rtp(seq: 1, payload: [0x67, 0x01])) == nil)
    expect(d.append(rtp(seq: 2, payload: [0x68, 0x02])) == nil)
    let u = require(d.append(rtp(seq: 3, marker: true, payload: [0x65, 0x03])))
    expect(nals(u.data).count == 3)
    expect(u.isKeyframe == true)
    expect(u.parameterSets.count == 2)
}

func flushReturnsNilWhenEmpty() {
    let d = H264Depacketizer()
    expect(d.flush(timestamp: 0) == nil)
}

// Transport header parsing ---------------------------------------------
//
// Regression tests for a bug that cost real debugging time: go2rtc ignores the
// requested interleaved channels and assigns by track index. With audio as
// track 0, video lands on 2-3. Assuming channel 0 discards every video packet
// while the session still reports "streaming".

func parsesServerAssignedChannel() {
    let t = "RTP/AVP/TCP;unicast;interleaved=2-3"
    expect(RTSPClient.parseInterleavedChannel(t) == 2)
}

func parsesChannelZero() {
    expect(RTSPClient.parseInterleavedChannel("RTP/AVP/TCP;unicast;interleaved=0-1") == 0)
}

func toleratesSpacesAndOrdering() {
    let t = "RTP/AVP/TCP; unicast ; interleaved=4-5 ;mode=play"
    expect(RTSPClient.parseInterleavedChannel(t) == 4)
}

func returnsNilWithoutInterleaved() {
    expect(RTSPClient.parseInterleavedChannel("RTP/AVP;unicast;client_port=5000-5001") == nil)
}

// SDP -------------------------------------------------------------------

private let realSDP = """
v=0
o=- 1 1 IN IP4 0.0.0.0
s=go2rtc/1.9.14
c=IN IP4 0.0.0.0
t=0 0
m=audio 0 RTP/AVP 96
a=rtpmap:96 L16/8000/1
a=recvonly
a=control:trackID=0
m=video 0 RTP/AVP 97
a=rtpmap:97 H264/90000
a=fmtp:97 packetization-mode=1;profile-level-id=4d0032;sprop-parameter-sets=J00AMudAUBf8s1AQEB8AAAMAAQAAAwAoM1AE4gB1N//wKA==,KO48gA==
a=recvonly
a=control:trackID=1
"""

func picksVideoTrackNotFirstTrack() {
    let sdp = try! SDPParser.parse(realSDP)
    expect(sdp.tracks.count == 2)
    let video = require(sdp.h264Track)
    // Audio is listed first; selecting by position would pick the wrong track.
    expect(video.control == "trackID=1")
    expect(video.payloadType == 97)
    expect(video.clockRate == 90_000)
}

func decodesSpropParameterSets() {
    let sdp = try! SDPParser.parse(realSDP)
    let video = require(sdp.h264Track)
    expect(video.spropParameterSets.count == 2, "expected SPS and PPS")
    // Base64 padding contains '=', so splitting fmtp on '=' must be bounded.
    let sps = video.spropParameterSets[0]
    let pps = video.spropParameterSets[1]
    expect((sps.first! & 0x1F) == 7, "first set should be SPS")
    expect((pps.first! & 0x1F) == 8, "second set should be PPS")
    expect(video.packetizationMode == 1)
}

func handlesBareLFLineEndings() {
    let sdp = try! SDPParser.parse(realSDP.replacingOccurrences(of: "\r\n", with: "\n"))
    expect(sdp.h264Track != nil)
}


// --- entry point ---

print("CameraWallKit tests")
run("parsesBasicRTPHeader", parsesBasicRTPHeader)
run("skipsCSRCEntries", skipsCSRCEntries)
run("stripsPadding", stripsPadding)
run("rejectsTruncatedPacket", rejectsTruncatedPacket)
run("rejectsWrongVersion", rejectsWrongVersion)
run("emitsSingleNALOnMarker", emitsSingleNALOnMarker)
run("marksIDRAsKeyframe", marksIDRAsKeyframe)
run("lengthPrefixIsFourByteBigEndian", lengthPrefixIsFourByteBigEndian)
run("reassemblesFUAFragments", reassemblesFUAFragments)
run("discardsFragmentWhenSequenceGaps", discardsFragmentWhenSequenceGaps)
run("ignoresOrphanedMiddleFragment", ignoresOrphanedMiddleFragment)
run("rejectsTruncatedFUA", rejectsTruncatedFUA)
run("splitsSTAPAAggregate", splitsSTAPAAggregate)
run("rejectsSTAPAWithOverrunLength", rejectsSTAPAWithOverrunLength)
run("groupsMultipleNALsIntoOneAccessUnit", groupsMultipleNALsIntoOneAccessUnit)
run("flushReturnsNilWhenEmpty", flushReturnsNilWhenEmpty)
run("parsesServerAssignedChannel", parsesServerAssignedChannel)
run("parsesChannelZero", parsesChannelZero)
run("toleratesSpacesAndOrdering", toleratesSpacesAndOrdering)
run("returnsNilWithoutInterleaved", returnsNilWithoutInterleaved)
run("picksVideoTrackNotFirstTrack", picksVideoTrackNotFirstTrack)
run("decodesSpropParameterSets", decodesSpropParameterSets)
run("handlesBareLFLineEndings", handlesBareLFLineEndings)
print("")
if failures == 0 {
    print("PASS — \(checks) checks across \(23) tests")
    exit(0)
} else {
    print("FAIL — \(failures) failed of \(checks) checks")
    exit(1)
}
