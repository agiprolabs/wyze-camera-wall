import AppKit
import AVFoundation
import CoreMedia

/// One camera tile: a display layer plus its status chrome.
///
/// The layer is fed directly from `CameraStreamSource`, so decoded frames go
/// VideoToolbox → IOSurface → Core Animation without passing through app code
/// (PRD V4 §6.2).
final class CameraTileView: NSView {
    let camera: WallCamera
    private let displayLayer = AVSampleBufferDisplayLayer()
    private let overlay = NSTextField(labelWithString: "")
    private let statusDot = NSView()
    private let statusText = NSTextField(labelWithString: "Connecting…")
    private let statusStack = NSStackView()

    private var source: CameraStreamSource?
    private var state: StreamState = .idle
    private var stats = StreamStats()

    /// Focus ring for remote/keyboard navigation. Must read from across a
    /// room, so it is a thick accent border rather than a hairline.
    var isFocused = false { didSet { needsLayout = true; updateFocusRing() } }

    init(camera: WallCamera) {
        self.camera = camera
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        setUpLayers()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func setUpLayers() {
        displayLayer.videoGravity = camera.aspect == "contain" ? .resizeAspect : .resizeAspectFill
        displayLayer.backgroundColor = NSColor.black.cgColor
        layer?.addSublayer(displayLayer)

        overlay.stringValue = camera.name
        overlay.font = .systemFont(ofSize: 15, weight: .semibold)
        overlay.textColor = .white
        overlay.shadow = {
            let s = NSShadow()
            s.shadowColor = .black
            s.shadowBlurRadius = 4
            s.shadowOffset = .init(width: 0, height: -1)
            return s
        }()
        addSubview(overlay)

        statusDot.wantsLayer = true
        statusDot.layer?.cornerRadius = 5
        statusDot.translatesAutoresizingMaskIntoConstraints = false
        statusDot.widthAnchor.constraint(equalToConstant: 10).isActive = true
        statusDot.heightAnchor.constraint(equalToConstant: 10).isActive = true

        statusText.font = .systemFont(ofSize: 12)
        statusText.textColor = .white

        statusStack.orientation = .horizontal
        statusStack.spacing = 6
        statusStack.addArrangedSubview(statusDot)
        statusStack.addArrangedSubview(statusText)
        addSubview(statusStack)

        applyState(.idle)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true) // no implicit animation on resize
        displayLayer.frame = bounds
        CATransaction.commit()

        overlay.sizeToFit()
        overlay.frame.origin = .init(x: 14, y: bounds.height - overlay.frame.height - 12)
        statusStack.frame.origin = .init(x: 14, y: 12)
        statusStack.frame.size = statusStack.fittingSize
    }

    private func updateFocusRing() {
        layer?.borderWidth = isFocused ? 4 : 0
        layer?.borderColor = NSColor.controlAccentColor.cgColor
    }

    // MARK: - streaming

    func start() {
        guard source == nil else { return }
        let src = CameraStreamSource(
            config: {
                var c = CameraStreamSource.Config(url: camera.rtspURL)
                c.stallTimeout = 10
                return c
            }(),
            enqueue: { [weak self] sample in
                guard let self else { return }
                // Enqueue on the main thread: AVSampleBufferDisplayLayer is not
                // thread-safe, and the decode callback arrives off-main.
                DispatchQueue.main.async {
                    if self.displayLayer.status == .failed {
                        // A failed layer never recovers; it must be replaced.
                        self.displayLayer.flush()
                    }
                    if self.displayLayer.isReadyForMoreMediaData {
                        self.displayLayer.enqueue(sample)
                    }
                }
            },
            onState: { [weak self] state in
                DispatchQueue.main.async { self?.applyState(state) }
            },
            onStats: { [weak self] stats in
                DispatchQueue.main.async { self?.stats = stats; self?.refreshStatusText() }
            }
        )
        source = src
        Task { await src.start() }
    }

    func stop() {
        guard let source else { return }
        Task { await source.stop() }
        self.source = nil
    }

    private func applyState(_ state: StreamState) {
        self.state = state
        switch state {
        case .streaming: statusDot.layer?.backgroundColor = NSColor.systemGreen.cgColor
        case .connecting: statusDot.layer?.backgroundColor = NSColor.systemYellow.cgColor
        case .reconnecting: statusDot.layer?.backgroundColor = NSColor.systemOrange.cgColor
        case .failed: statusDot.layer?.backgroundColor = NSColor.systemRed.cgColor
        case .idle: statusDot.layer?.backgroundColor = NSColor.systemGray.cgColor
        }
        refreshStatusText()
    }

    private func refreshStatusText() {
        var text: String
        switch state {
        case .idle: text = "Idle"
        case .connecting: text = "Connecting…"
        case .streaming:
            text = stats.width > 0 ? "\(stats.width)×\(stats.height)" : "Live"
        case .reconnecting(let attempt, let delay):
            // Attempt count and delay are shown because a tile that reconnects
            // every few seconds looks identical to a healthy one otherwise.
            text = "Reconnecting · attempt \(attempt) · retry \(Int(delay))s"
        case .failed(let why):
            text = "Failed — \(why)"
        }
        // A camera that recovers repeatedly is failing, and must not read as
        // healthy just because it happens to be up right now (PRD V4 §9.2).
        if stats.stalls > 0 { text += "  ·  \(stats.stalls) stall\(stats.stalls == 1 ? "" : "s")" }
        statusText.stringValue = text
    }
}
