import Foundation
import Network

/// Minimal RTSP 1.0 client for one video track over TCP-interleaved transport.
///
/// Scope is deliberately narrow (PRD V4 §6.3): it talks to go2rtc on loopback,
/// pulls one H.264 track, and forces `RTP/AVP/TCP` interleaved. UDP is never
/// negotiated — the server is on this machine, so there is no NAT to traverse
/// and no reason to manage UDP sockets or worry about loss.
public actor RTSPClient {
    public enum ClientError: Error, CustomStringConvertible {
        case connectionFailed(String)
        case badResponse(String)
        case status(Int, String)
        case noVideoTrack
        case timeout(String)
        case cancelled

        public var description: String {
            switch self {
            case .connectionFailed(let m): "connection failed: \(m)"
            case .badResponse(let m):      "bad response: \(m)"
            case .status(let c, let m):    "RTSP \(c) \(m)"
            case .noVideoTrack:            "no H.264 video track in SDP"
            case .timeout(let m):          "timeout: \(m)"
            case .cancelled:               "cancelled"
            }
        }

        /// Whether retrying is worthwhile.
        ///
        /// 404 is retryable and that is not a detail. go2rtc answers 404 while a
        /// producer is still being established, and TUTK P2P discovery routinely
        /// takes tens of seconds on a cold start — so treating 404 as fatal
        /// would make every cold boot look like a dead camera.
        public var isRetryable: Bool {
            switch self {
            case .cancelled: false
            case .status(let code, _): code == 404 || code == 503 || code >= 500
            default: true
            }
        }
    }

    /// Timeouts. The connect budget is deliberately large: measured TUTK
    /// first-connect on real hardware exceeded 25 s, and anything tighter turns
    /// a working camera into a permanent failure. See docs/CAMERAS.md.
    public struct Timeouts: Sendable {
        public var connect: TimeInterval = 10
        public var request: TimeInterval = 75
        public var keepAlive: TimeInterval = 30
        public init() {}
    }

    private let url: URL
    private let timeouts: Timeouts
    private var connection: NWConnection?
    private var cseq = 0
    private var sessionID: String?
    private var buffer = Data()
    /// RTP channel assigned by the server in the SETUP response.
    ///
    /// The client does NOT get to choose this. go2rtc allocates interleaved
    /// channels by track index and ignores what we ask for: with audio as
    /// track 0 it hands video 2-3 even when we request 0-1. Assuming 0 silently
    /// discards every video packet while the session otherwise looks healthy.
    private var rtpChannel: UInt8 = 0
    private var readContinuation: CheckedContinuation<Void, Error>?

    public init(url: URL, timeouts: Timeouts = .init()) {
        self.url = url
        self.timeouts = timeouts
    }

    // MARK: - lifecycle

    /// Performs DESCRIBE → SETUP → PLAY and returns the negotiated track.
    public func start() async throws -> SessionDescription.MediaTrack {
        try await connect()
        let sdp = try await describe()
        guard let track = sdp.h264Track else { throw ClientError.noVideoTrack }
        try await setup(track: track, sessionControl: sdp.sessionControl)
        try await play()
        return track
    }

    /// Streams access units until the task is cancelled or the peer closes.
    ///
    /// Yields RTP packets rather than decoded frames; assembly is the caller's
    /// job via `H264Depacketizer`, which keeps the protocol and the codec
    /// concerns independently testable.
    public func packets() -> AsyncThrowingStream<RTPPacket, Error> {
        AsyncThrowingStream { continuation in
            let task = Task { [weak self] in
                guard let self else { return }
                do {
                    try await self.readLoop { packet in
                        continuation.yield(packet)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func stop() async {
        if sessionID != nil {
            // Best effort. A server that has already gone away is not an error
            // worth surfacing during teardown.
            _ = try? await request("TEARDOWN", url: url.absoluteString)
        }
        connection?.cancel()
        connection = nil
        sessionID = nil
    }

    // MARK: - connection

    private func connect() async throws {
        guard let host = url.host else { throw ClientError.connectionFailed("no host in \(url)") }
        let port = UInt16(url.port ?? 554)

        let params = NWParameters.tcp
        // Interactive video: Nagle would add latency for no benefit.
        if let tcp = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
            tcp.noDelay = true
            tcp.connectionTimeout = Int(timeouts.connect)
        }

        let conn = NWConnection(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(rawValue: port)!,
            using: params
        )
        self.connection = conn

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            nonisolated(unsafe) var resumed = false
            conn.stateUpdateHandler = { state in
                guard !resumed else { return }
                switch state {
                case .ready:
                    resumed = true
                    cont.resume()
                case .failed(let err):
                    resumed = true
                    cont.resume(throwing: ClientError.connectionFailed(err.localizedDescription))
                case .cancelled:
                    resumed = true
                    cont.resume(throwing: ClientError.cancelled)
                default:
                    break
                }
            }
            conn.start(queue: .global(qos: .userInitiated))
        }
    }

    // MARK: - RTSP methods

    private func describe() async throws -> SessionDescription {
        let response = try await request("DESCRIBE", url: url.absoluteString,
                                         headers: ["Accept": "application/sdp"])
        guard let body = response.body, !body.isEmpty else {
            throw ClientError.badResponse("DESCRIBE returned no SDP")
        }
        guard let text = String(data: body, encoding: .utf8) else {
            throw ClientError.badResponse("SDP is not UTF-8")
        }
        return try SDPParser.parse(text)
    }

    private func setup(track: SessionDescription.MediaTrack, sessionControl: String?) async throws {
        let target = controlURL(track.control, sessionControl: sessionControl)
        // Channels 0/1 = RTP/RTCP for our single track.
        let response = try await request("SETUP", url: target, headers: [
            "Transport": "RTP/AVP/TCP;unicast;interleaved=0-1"
        ])
        if let session = response.headers["session"] {
            // "Session: 12345678;timeout=60" — keep only the id.
            sessionID = session.split(separator: ";").first.map {
                $0.trimmingCharacters(in: .whitespaces)
            }
        }
        // Honour the server's channel assignment, not our request.
        if let transport = response.headers["transport"],
           let channel = Self.parseInterleavedChannel(transport) {
            rtpChannel = channel
        }
    }

    /// Extracts the RTP channel from a Transport header's `interleaved=A-B`.
    /// RTP is A; RTCP is B and we ignore it.
    static func parseInterleavedChannel(_ transport: String) -> UInt8? {
        for part in transport.split(separator: ";") {
            let token = part.trimmingCharacters(in: .whitespaces)
            guard token.lowercased().hasPrefix("interleaved=") else { continue }
            let value = token.dropFirst("interleaved=".count)
            let channels = value.split(separator: "-")
            if let first = channels.first, let channel = UInt8(first) { return channel }
        }
        return nil
    }

    private func play() async throws {
        _ = try await request("PLAY", url: url.absoluteString, headers: ["Range": "npt=0.000-"])
    }

    /// Resolves a track's control attribute against the session URL.
    private func controlURL(_ control: String, sessionControl: String?) -> String {
        if control.isEmpty { return url.absoluteString }
        if control.lowercased().hasPrefix("rtsp://") { return control }
        var base = sessionControl?.lowercased().hasPrefix("rtsp://") == true
            ? sessionControl! : url.absoluteString
        if base.hasSuffix("/") { base.removeLast() }
        return base + "/" + control
    }

    // MARK: - request/response

    private struct Response {
        var code: Int
        var reason: String
        var headers: [String: String]  // lowercased keys
        var body: Data?
    }

    private func request(_ method: String, url target: String,
                         headers: [String: String] = [:]) async throws -> Response {
        cseq += 1
        var message = "\(method) \(target) RTSP/1.0\r\nCSeq: \(cseq)\r\n"
        message += "User-Agent: CameraWall/1.0\r\n"
        if let sessionID { message += "Session: \(sessionID)\r\n" }
        for (k, v) in headers { message += "\(k): \(v)\r\n" }
        message += "\r\n"

        try await send(Data(message.utf8))
        let response = try await readResponse()
        guard (200...299).contains(response.code) else {
            throw ClientError.status(response.code, response.reason)
        }
        return response
    }

    private func send(_ data: Data) async throws {
        guard let connection else { throw ClientError.cancelled }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    cont.resume(throwing: ClientError.connectionFailed(error.localizedDescription))
                } else {
                    cont.resume()
                }
            })
        }
    }

    /// Reads until a complete RTSP response is buffered.
    ///
    /// Interleaved media can arrive between the request and its response — the
    /// server starts sending as soon as PLAY is processed — so binary frames
    /// encountered here are skipped rather than treated as protocol errors.
    private func readResponse() async throws -> Response {
        let deadline = Date().addingTimeInterval(timeouts.request)
        while true {
            if Date() > deadline { throw ClientError.timeout("no RTSP response") }

            if buffer.first == 0x24 {           // '$' — interleaved frame
                if try skipInterleavedFrame() { continue }
            } else if let response = try parseResponse() {
                return response
            }
            try await readMore(deadline: deadline)
        }
    }

    private func parseResponse() throws -> Response? {
        guard let headerEnd = buffer.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let headerData = buffer[buffer.startIndex..<headerEnd.lowerBound]
        guard let headerText = String(data: headerData, encoding: .utf8) else {
            throw ClientError.badResponse("headers are not UTF-8")
        }

        var lines = headerText.split(separator: "\r\n", omittingEmptySubsequences: false)
        guard let statusLine = lines.first else { return nil }
        let statusParts = statusLine.split(separator: " ", maxSplits: 2).map(String.init)
        guard statusParts.count >= 2, let code = Int(statusParts[1]) else {
            throw ClientError.badResponse("malformed status line: \(statusLine)")
        }
        lines.removeFirst()

        var headers: [String: String] = [:]
        for line in lines where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[line.startIndex..<colon].lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }

        let bodyLength = headers["content-length"].flatMap(Int.init) ?? 0
        let bodyStart = headerEnd.upperBound
        guard buffer.distance(from: bodyStart, to: buffer.endIndex) >= bodyLength else {
            return nil // body still arriving
        }
        let bodyEnd = buffer.index(bodyStart, offsetBy: bodyLength)
        let body = bodyLength > 0 ? Data(buffer[bodyStart..<bodyEnd]) : nil
        buffer.removeSubrange(buffer.startIndex..<bodyEnd)

        return Response(code: code,
                        reason: statusParts.count > 2 ? statusParts[2] : "",
                        headers: headers,
                        body: body)
    }

    // MARK: - interleaved media

    /// Consumes one `$`-framed packet if fully buffered. Returns whether it did.
    private func skipInterleavedFrame() throws -> Bool {
        guard let (_, payload, total) = peekInterleaved() else { return false }
        _ = payload
        buffer.removeSubrange(buffer.startIndex..<buffer.index(buffer.startIndex, offsetBy: total))
        return true
    }

    private func peekInterleaved() -> (channel: UInt8, payload: Data, totalBytes: Int)? {
        guard buffer.count >= 4 else { return nil }
        let b = buffer[buffer.startIndex...]
        let channel = b[b.index(b.startIndex, offsetBy: 1)]
        let hi = Int(b[b.index(b.startIndex, offsetBy: 2)])
        let lo = Int(b[b.index(b.startIndex, offsetBy: 3)])
        let length = hi << 8 | lo
        guard buffer.count >= 4 + length else { return nil }
        let start = buffer.index(buffer.startIndex, offsetBy: 4)
        let end = buffer.index(start, offsetBy: length)
        return (channel, Data(buffer[start..<end]), 4 + length)
    }

    private func readLoop(_ onPacket: (RTPPacket) -> Void) async throws {
        var lastKeepAlive = Date()
        while !Task.isCancelled {
            // Drain everything already buffered before waiting on the socket.
            while buffer.first == 0x24 {
                guard let (channel, payload, total) = peekInterleaved() else { break }
                buffer.removeSubrange(buffer.startIndex..<buffer.index(buffer.startIndex, offsetBy: total))
                // Only the server-assigned RTP channel. Its RTCP companion
                // (rtpChannel + 1) and any other track's channels are skipped.
                if channel == rtpChannel, let packet = RTPPacket(payload) {
                    onPacket(packet)
                }
            }

            // A response to an out-of-band request (our keepalive) may appear
            // mid-stream; consume and discard it.
            if buffer.first != 0x24, buffer.range(of: Data("\r\n\r\n".utf8)) != nil {
                _ = try? parseResponse()
                continue
            }

            if Date().timeIntervalSince(lastKeepAlive) > timeouts.keepAlive {
                lastKeepAlive = Date()
                cseq += 1
                var msg = "OPTIONS \(url.absoluteString) RTSP/1.0\r\nCSeq: \(cseq)\r\n"
                if let sessionID { msg += "Session: \(sessionID)\r\n" }
                msg += "\r\n"
                try? await send(Data(msg.utf8))
            }

            try await readMore(deadline: Date().addingTimeInterval(timeouts.request))
        }
        throw ClientError.cancelled
    }

    private func readMore(deadline: Date) async throws {
        guard let connection else { throw ClientError.cancelled }
        let chunk: Data = try await withCheckedThrowingContinuation { cont in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, isComplete, error in
                if let error {
                    cont.resume(throwing: ClientError.connectionFailed(error.localizedDescription))
                } else if let data, !data.isEmpty {
                    cont.resume(returning: data)
                } else if isComplete {
                    cont.resume(throwing: ClientError.connectionFailed("peer closed the connection"))
                } else {
                    cont.resume(returning: Data())
                }
            }
        }
        if Date() > deadline && chunk.isEmpty {
            throw ClientError.timeout("no data")
        }
        buffer.append(chunk)
    }
}
