// rtsp-probe — connect to an RTSP URL, decode frames, report.
//
// The headless proof that the RTSP client works, independent of any UI. Also
// the tool to reach for when a tile is dark and you need to know whether the
// problem is the stream or the app.
//
//   rtsp-probe rtsp://127.0.0.1:8554/midtown_register [seconds]

import Foundation
import CoreMedia

let args = CommandLine.arguments
guard args.count >= 2, let url = URL(string: args[1]) else {
    FileHandle.standardError.write(Data("usage: rtsp-probe <rtsp-url> [seconds]\n".utf8))
    exit(2)
}
let duration = args.count >= 3 ? (Double(args[2]) ?? 10) : 10

// Wide enough to cover a TUTK cold start, which measured over 25 s on real
// hardware. See docs/CAMERAS.md.
let connectBudget: TimeInterval = 75

print("probing \(url.absoluteString)")
print("  decode window \(Int(duration))s, connect budget \(Int(connectBudget))s\n")

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var _frames = 0
    private var _keyframes = 0
    private var _bytes = 0
    private var _firstFrame: Date?
    private var _size = (0, 0)

    func record(_ sample: CMSampleBuffer, keyframe: Bool) {
        lock.lock(); defer { lock.unlock() }
        _frames += 1
        if keyframe { _keyframes += 1 }
        _bytes += CMSampleBufferGetTotalSampleSize(sample)
        if _firstFrame == nil { _firstFrame = Date() }
    }
    func setSize(_ w: Int, _ h: Int) { lock.lock(); _size = (w, h); lock.unlock() }
    var snapshot: (frames: Int, keyframes: Int, bytes: Int, first: Date?, size: (Int, Int)) {
        lock.lock(); defer { lock.unlock() }
        return (_frames, _keyframes, _bytes, _firstFrame, _size)
    }
}

let counter = Counter()
let started = Date()

let source = CameraStreamSource(
    config: {
        var c = CameraStreamSource.Config(url: url)
        c.stallTimeout = 15
        return c
    }(),
    enqueue: { sample in
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
        var keyframe = true
        if let attachments, CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFDictionary.self)
            let notSync = CFDictionaryGetValue(dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque())
            keyframe = (notSync == nil)
        }
        counter.record(sample, keyframe: keyframe)
    },
    onState: { state in
        switch state {
        case .connecting:    print("  [state] connecting…")
        case .streaming:     print("  [state] streaming")
        case .reconnecting(let attempt, let delay):
            print("  [state] reconnecting (attempt \(attempt), retry in \(Int(delay))s)")
        case .failed(let why): print("  [state] failed: \(why)")
        case .idle: break
        }
    },
    onStats: { stats in
        if stats.droppedPackets > 0 || stats.brokenFragments > 0 {
            print("  [warn] dropped=\(stats.droppedPackets) brokenFragments=\(stats.brokenFragments)")
        }
    },
    onFormat: { dims in
        counter.setSize(Int(dims.width), Int(dims.height))
        print("  [format] \(dims.width)x\(dims.height)")
    }
)

await source.start()

// Wait for first frame (bounded by the connect budget), then decode for the
// requested window.
var deadline = Date().addingTimeInterval(connectBudget)
while counter.snapshot.frames == 0 && Date() < deadline {
    try? await Task.sleep(nanoseconds: 200_000_000)
}

guard let firstFrame = counter.snapshot.first else {
    print("\nFAIL — no frames within \(Int(connectBudget))s")
    await source.stop()
    exit(1)
}
let timeToFirstFrame = firstFrame.timeIntervalSince(started)
print("  [first frame] after \(String(format: "%.1f", timeToFirstFrame))s")

deadline = Date().addingTimeInterval(duration)
while Date() < deadline { try? await Task.sleep(nanoseconds: 200_000_000) }

let final = counter.snapshot
await source.stop()

let elapsed = Date().timeIntervalSince(firstFrame)
let fps = elapsed > 0 ? Double(final.frames) / elapsed : 0
let mbps = elapsed > 0 ? Double(final.bytes) * 8 / elapsed / 1_000_000 : 0

print("""

  resolution      \(final.size.0)x\(final.size.1)
  frames          \(final.frames)  (\(final.keyframes) keyframes)
  rate            \(String(format: "%.1f", fps)) fps
  bitrate         \(String(format: "%.2f", mbps)) Mbps
  time to first   \(String(format: "%.1f", timeToFirstFrame))s
""")

if final.frames > 0 && final.keyframes > 0 {
    print("\nPASS")
    exit(0)
} else {
    print("\nFAIL — decoded \(final.frames) frames, \(final.keyframes) keyframes")
    exit(1)
}
