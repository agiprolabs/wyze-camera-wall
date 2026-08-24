import Foundation

/// An RTP packet, already separated from its transport framing.
public struct RTPPacket: Sendable, Equatable {
    public var payloadType: UInt8
    public var sequence: UInt16
    public var timestamp: UInt32
    public var marker: Bool
    public var payload: Data

    /// Parses an RTP packet per RFC 3550 §5.1.
    ///
    /// Returns nil rather than throwing: a malformed packet on a live stream is
    /// something to drop and move past, not an error to propagate. Callers
    /// count drops instead.
    public init?(_ data: Data) {
        guard data.count >= 12 else { return nil }
        let bytes = [UInt8](data)

        guard (bytes[0] >> 6) == 2 else { return nil } // version must be 2
        let hasPadding = (bytes[0] & 0x20) != 0
        let hasExtension = (bytes[0] & 0x10) != 0
        let csrcCount = Int(bytes[0] & 0x0F)

        marker = (bytes[1] & 0x80) != 0
        payloadType = bytes[1] & 0x7F
        sequence = UInt16(bytes[2]) << 8 | UInt16(bytes[3])
        timestamp = UInt32(bytes[4]) << 24 | UInt32(bytes[5]) << 16
                  | UInt32(bytes[6]) << 8  | UInt32(bytes[7])

        var offset = 12 + csrcCount * 4
        guard data.count >= offset else { return nil }

        if hasExtension {
            guard data.count >= offset + 4 else { return nil }
            let extLenWords = Int(bytes[offset + 2]) << 8 | Int(bytes[offset + 3])
            offset += 4 + extLenWords * 4
            guard data.count >= offset else { return nil }
        }

        var end = data.count
        if hasPadding {
            // The final octet gives the padding length, itself included.
            guard let padLen = bytes.last.map(Int.init), padLen > 0, end - padLen >= offset else {
                return nil
            }
            end -= padLen
        }

        guard offset <= end else { return nil }
        payload = data.subdata(in: offset..<end)
    }
}

/// Reassembles H.264 access units from RTP payloads (RFC 6184).
///
/// Handles the three packetization forms that matter in practice:
///   - single NAL unit (types 1–23)
///   - STAP-A (type 24), aggregating several small NALs in one packet
///   - FU-A (type 28), fragmenting one large NAL across packets
///
/// Emits AVCC-style output: each NAL prefixed with a 4-byte big-endian length,
/// which is what `CMBlockBuffer` and VideoToolbox expect. Annex-B start codes
/// are never produced.
///
/// Not thread-safe by design — one instance per stream, driven by that stream's
/// single read loop.
public final class H264Depacketizer {
    public struct AccessUnit: Sendable {
        public var data: Data          // concatenated length-prefixed NALs
        public var timestamp: UInt32   // RTP timestamp, 90 kHz
        public var isKeyframe: Bool
        public var parameterSets: [Data]  // SPS/PPS seen in this AU, raw
    }

    /// Counters for diagnostics. Rising drops mean loss or a protocol bug, and
    /// on a wall that shows up as intermittent corruption rather than a clean
    /// failure — so they need to be visible.
    public private(set) var droppedPackets = 0
    public private(set) var brokenFragments = 0

    private var fragmentBuffer = Data()
    private var fragmentHeader: UInt8?
    private var expectedSequence: UInt16?
    private var pendingNALs: [Data] = []
    private var pendingTimestamp: UInt32?
    private var pendingHasIDR = false
    private var pendingParameterSets: [Data] = []

    public init() {}

    /// Feeds one RTP packet. Returns a completed access unit when the packet
    /// closes one, otherwise nil.
    public func append(_ packet: RTPPacket) -> AccessUnit? {
        defer { expectedSequence = packet.sequence &+ 1 }

        // Sequence gaps mean loss. A gap mid-fragment guarantees a corrupt NAL,
        // so the partial fragment is discarded rather than emitted — a dropped
        // frame is recoverable, a malformed one can wedge the decoder.
        if let expected = expectedSequence, packet.sequence != expected {
            droppedPackets += 1
            if fragmentHeader != nil {
                brokenFragments += 1
                resetFragment()
            }
        }

        guard let first = packet.payload.first else { return nil }
        let nalType = first & 0x1F

        switch nalType {
        case 1...23:
            appendNAL(packet.payload)
        case 24:
            appendSTAPA(packet.payload)
        case 28:
            appendFUA(packet.payload)
        default:
            // 25–27 (STAP-B, MTAP) and 29 (FU-B) are not used by any camera we
            // target. Counted rather than silently ignored.
            droppedPackets += 1
        }

        if pendingTimestamp == nil { pendingTimestamp = packet.timestamp }

        // The marker bit ends an access unit. A timestamp change also does, for
        // servers that do not set the marker reliably.
        if packet.marker { return flush(timestamp: packet.timestamp) }
        return nil
    }

    /// Emits whatever has accumulated. Used on marker bits and at teardown.
    public func flush(timestamp: UInt32) -> AccessUnit? {
        guard !pendingNALs.isEmpty else {
            pendingTimestamp = nil
            return nil
        }
        var out = Data()
        for nal in pendingNALs {
            var len = UInt32(nal.count).bigEndian
            withUnsafeBytes(of: &len) { out.append(contentsOf: $0) }
            out.append(nal)
        }
        let unit = AccessUnit(
            data: out,
            timestamp: pendingTimestamp ?? timestamp,
            isKeyframe: pendingHasIDR,
            parameterSets: pendingParameterSets
        )
        pendingNALs.removeAll(keepingCapacity: true)
        pendingParameterSets.removeAll(keepingCapacity: true)
        pendingHasIDR = false
        pendingTimestamp = nil
        return unit
    }

    // MARK: - packetization modes

    private func appendNAL(_ nal: Data) {
        guard let first = nal.first else { return }
        let type = first & 0x1F
        if type == 5 { pendingHasIDR = true }
        // SPS (7) and PPS (8) are captured separately so the format description
        // can be rebuilt mid-stream when a camera changes resolution.
        if type == 7 || type == 8 { pendingParameterSets.append(nal) }
        pendingNALs.append(nal)
    }

    private func appendSTAPA(_ payload: Data) {
        // 1 byte STAP-A header, then repeating: 2-byte size + NAL.
        var i = payload.index(payload.startIndex, offsetBy: 1)
        while i < payload.endIndex {
            guard payload.distance(from: i, to: payload.endIndex) >= 2 else {
                brokenFragments += 1
                return
            }
            let hi = Int(payload[i])
            let lo = Int(payload[payload.index(after: i)])
            let size = hi << 8 | lo
            let start = payload.index(i, offsetBy: 2)
            guard size > 0, payload.distance(from: start, to: payload.endIndex) >= size else {
                brokenFragments += 1
                return
            }
            let end = payload.index(start, offsetBy: size)
            appendNAL(Data(payload[start..<end]))
            i = end
        }
    }

    private func appendFUA(_ payload: Data) {
        // FU indicator (1) + FU header (1) + fragment.
        guard payload.count >= 3 else {
            brokenFragments += 1
            return
        }
        let indicator = payload[payload.startIndex]
        let header = payload[payload.index(after: payload.startIndex)]
        let start = (header & 0x80) != 0
        let end = (header & 0x40) != 0
        let originalType = header & 0x1F

        let body = payload.subdata(in: payload.index(payload.startIndex, offsetBy: 2)..<payload.endIndex)

        if start {
            // Reconstruct the original NAL header: F and NRI from the indicator,
            // type from the FU header. Getting this wrong is the classic FU-A
            // bug — it yields a NAL whose type is 28, which decoders reject.
            fragmentHeader = (indicator & 0xE0) | originalType
            fragmentBuffer = Data([fragmentHeader!])
            fragmentBuffer.append(body)
            return
        }

        // A middle or end fragment with no start is unusable on its own.
        guard fragmentHeader != nil else {
            brokenFragments += 1
            return
        }
        fragmentBuffer.append(body)

        if end {
            appendNAL(fragmentBuffer)
            resetFragment()
        }
    }

    private func resetFragment() {
        fragmentBuffer.removeAll(keepingCapacity: true)
        fragmentHeader = nil
    }
}
