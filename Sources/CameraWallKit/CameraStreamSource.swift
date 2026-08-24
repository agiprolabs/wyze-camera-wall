import Foundation
import AVFoundation
import CoreMedia

/// What a tile knows about its stream.
public enum StreamState: Sendable, Equatable {
    case idle
    case connecting
    case streaming
    case reconnecting(attempt: Int, nextRetry: TimeInterval)
    case failed(String)
}

/// Per-stream counters. Stalls especially must be visible: a camera that
/// recovers thirty times an hour is failing, and a naive UI paints it green
/// (PRD V4 §9.2).
public struct StreamStats: Sendable, Equatable {
    public var framesDecoded = 0
    public var stalls = 0
    public var reconnects = 0
    public var droppedPackets = 0
    public var brokenFragments = 0
    public var lastFrameAt: Date?
    public var width = 0
    public var height = 0
    public init() {}
}

/// Drives one camera tile: connect, decode, detect stalls, reconnect.
///
/// One actor per camera, with its own state machine and backoff, so a failing
/// camera can never restart another camera's session (PRD V4 §9.1).
public actor CameraStreamSource {
    public struct Config: Sendable {
        public var url: URL
        /// Frames must advance within this window or the session is rebuilt.
        /// The bridge cannot tell us a stream has frozen — it reports
        /// "streaming" for cameras with no media path at all — so this local
        /// signal is the only real liveness check we have.
        public var stallTimeout: TimeInterval = 10
        /// Capped exponential backoff, per PRD V4 §9.1.
        public var backoff: [TimeInterval] = [1, 2, 5, 10, 20, 30]
        public init(url: URL) { self.url = url }
    }

    private let config: Config
    private let onState: @Sendable (StreamState) -> Void
    private let onStats: @Sendable (StreamStats) -> Void
    private let enqueue: @Sendable (CMSampleBuffer) -> Void
    private let onFormat: @Sendable (CMVideoDimensions) -> Void

    private var stats = StreamStats()
    private var state: StreamState = .idle { didSet { onState(state) } }
    private var runTask: Task<Void, Never>?
    private var attempt = 0

    public init(
        config: Config,
        enqueue: @escaping @Sendable (CMSampleBuffer) -> Void,
        onState: @escaping @Sendable (StreamState) -> Void = { _ in },
        onStats: @escaping @Sendable (StreamStats) -> Void = { _ in },
        onFormat: @escaping @Sendable (CMVideoDimensions) -> Void = { _ in }
    ) {
        self.config = config
        self.enqueue = enqueue
        self.onState = onState
        self.onStats = onStats
        self.onFormat = onFormat
    }

    public func start() {
        guard runTask == nil else { return }
        runTask = Task { [weak self] in await self?.runForever() }
    }

    public func stop() {
        runTask?.cancel()
        runTask = nil
        state = .idle
    }

    public func currentStats() -> StreamStats { stats }

    // MARK: - supervision

    private func runForever() async {
        while !Task.isCancelled {
            do {
                state = .connecting
                try await runSession()
                // A clean return means the peer closed; reconnect like any
                // other interruption.
                attempt += 1
            } catch is CancellationError {
                return
            } catch {
                attempt += 1
                let retryable = (error as? RTSPClient.ClientError)?.isRetryable ?? true
                if !retryable {
                    state = .failed(String(describing: error))
                    return
                }
            }

            guard !Task.isCancelled else { return }
            stats.reconnects += 1
            onStats(stats)

            let delay = config.backoff[min(attempt - 1, config.backoff.count - 1)]
            state = .reconnecting(attempt: attempt, nextRetry: delay)
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        }
    }

    /// One connect → play → decode cycle. Returns when the stream ends.
    private func runSession() async throws {
        let client = RTSPClient(url: config.url)
        defer { Task { await client.stop() } }

        let track = try await client.start()

        let depacketizer = H264Depacketizer()
        let builder = H264SampleBuilder(clockRate: track.clockRate)
        // Parameter sets from SDP let the first keyframe decode immediately
        // rather than waiting for in-band SPS/PPS.
        try? builder.setParameterSets(track.spropParameterSets)

        attempt = 0
        state = .streaming
        var lastFrame = Date()
        // CMVideoDimensions is not Equatable; compare the fields we care about.
        var reportedSize: (width: Int32, height: Int32)?

        for try await packet in await client.packets() {
            try Task.checkCancellation()

            if let unit = depacketizer.append(packet) {
                do {
                    let sample = try builder.makeSampleBuffer(from: unit)
                    enqueue(sample)

                    lastFrame = Date()
                    stats.framesDecoded += 1
                    stats.lastFrameAt = lastFrame
                    stats.droppedPackets = depacketizer.droppedPackets
                    stats.brokenFragments = depacketizer.brokenFragments

                    if let dims = builder.dimensions,
                       reportedSize?.width != dims.width || reportedSize?.height != dims.height {
                        reportedSize = (dims.width, dims.height)
                        stats.width = Int(dims.width)
                        stats.height = Int(dims.height)
                        onFormat(dims)
                    }
                    if stats.framesDecoded % 30 == 0 { onStats(stats) }
                } catch H264SampleBuilder.BuildError.noParameterSets {
                    // Normal before the first keyframe; wait for SPS/PPS.
                    continue
                }
            }

            // Stall detection. The socket can stay open and the server can keep
            // claiming health while no frame has advanced for seconds — that is
            // precisely the failure this exists to catch.
            if Date().timeIntervalSince(lastFrame) > config.stallTimeout {
                stats.stalls += 1
                onStats(stats)
                throw RTSPClient.ClientError.timeout(
                    "no frame in \(Int(config.stallTimeout))s — rebuilding session")
            }
        }
    }
}
