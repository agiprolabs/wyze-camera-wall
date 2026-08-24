import Foundation

/// The parts of an SDP description the wall actually needs.
///
/// Deliberately not a general SDP parser. We consume exactly one server —
/// go2rtc on loopback — and need one video track's payload type, clock rate,
/// control URL, and out-of-band parameter sets. Everything else is skipped.
public struct SessionDescription: Sendable, Equatable {
    public struct MediaTrack: Sendable, Equatable {
        public var kind: String            // "video" / "audio"
        public var payloadType: UInt8
        public var encoding: String        // "H264", "PCMA", …
        public var clockRate: UInt32
        public var control: String         // absolute or relative control URL
        public var spropParameterSets: [Data] // SPS/PPS from fmtp, if present
        public var packetizationMode: Int?
    }

    public var tracks: [MediaTrack]
    public var sessionControl: String?

    /// The first H.264 video track, which is the only thing the wall renders.
    public var h264Track: MediaTrack? {
        tracks.first { $0.kind == "video" && $0.encoding.uppercased() == "H264" }
    }
}

public enum SDPParseError: Error, Equatable {
    case noVideoTrack
    case malformed(String)
}

public enum SDPParser {
    /// Parses SDP into the subset we care about.
    ///
    /// SDP lines are CRLF-delimited by spec but servers are inconsistent, so
    /// both CRLF and bare LF are accepted.
    public static func parse(_ text: String) throws -> SessionDescription {
        var tracks: [SessionDescription.MediaTrack] = []
        var sessionControl: String?
        var current: SessionDescription.MediaTrack?

        func flush() {
            if let c = current { tracks.append(c) }
            current = nil
        }

        for rawLine in text.split(whereSeparator: { $0 == "\r\n" || $0 == "\n" || $0 == "\r" }) {
            let line = String(rawLine)
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = line[line.startIndex..<eq]
            let value = String(line[line.index(after: eq)...])

            switch key {
            case "m":
                // m=<media> <port> <proto> <fmt ...>
                flush()
                let parts = value.split(separator: " ").map(String.init)
                guard parts.count >= 4, let pt = UInt8(parts[3]) else {
                    current = nil
                    continue
                }
                current = .init(kind: parts[0], payloadType: pt, encoding: "",
                                clockRate: 90_000, control: "",
                                spropParameterSets: [], packetizationMode: nil)

            case "a":
                if current == nil {
                    // Session-level attribute.
                    if value.hasPrefix("control:") {
                        sessionControl = String(value.dropFirst("control:".count))
                    }
                    continue
                }
                if value.hasPrefix("control:") {
                    current?.control = String(value.dropFirst("control:".count))
                } else if value.hasPrefix("rtpmap:") {
                    // a=rtpmap:96 H264/90000
                    let rest = value.dropFirst("rtpmap:".count)
                    let bits = rest.split(separator: " ", maxSplits: 1).map(String.init)
                    if bits.count == 2 {
                        let codec = bits[1].split(separator: "/").map(String.init)
                        current?.encoding = codec.first ?? ""
                        if codec.count > 1, let rate = UInt32(codec[1]) {
                            current?.clockRate = rate
                        }
                    }
                } else if value.hasPrefix("fmtp:") {
                    parseFmtp(String(value.dropFirst("fmtp:".count)), into: &current)
                }

            default:
                continue
            }
        }
        flush()

        guard !tracks.isEmpty else { throw SDPParseError.malformed("no media tracks") }
        return SessionDescription(tracks: tracks, sessionControl: sessionControl)
    }

    private static func parseFmtp(_ value: String, into track: inout SessionDescription.MediaTrack?) {
        // fmtp:96 packetization-mode=1;sprop-parameter-sets=Z0LgHtoBQBboQAAAMABAAAAPI8YMqA==,aM48gA==
        guard let space = value.firstIndex(of: " ") else { return }
        let params = value[value.index(after: space)...]
        for param in params.split(separator: ";") {
            let kv = param.split(separator: "=", maxSplits: 1).map {
                $0.trimmingCharacters(in: .whitespaces)
            }
            guard kv.count == 2 else { continue }
            switch kv[0] {
            case "sprop-parameter-sets":
                // Comma-separated base64 NAL units, SPS first then PPS.
                //
                // Note: the value can legitimately contain '=' padding, which is
                // why the split above is maxSplits: 1.
                track?.spropParameterSets = kv[1]
                    .split(separator: ",")
                    .compactMap { Data(base64Encoded: String($0)) }
                    .filter { !$0.isEmpty }
            case "packetization-mode":
                track?.packetizationMode = Int(kv[1])
            default:
                continue
            }
        }
    }
}
