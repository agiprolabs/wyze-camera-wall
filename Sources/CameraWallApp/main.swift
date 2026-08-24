// CameraWall — the display app.
//
// Strictly a renderer (docs/AMENDMENT-01-setup-dashboard.md): it reads
// configuration from the config service and draws tiles. It owns no
// credentials and writes no state, so a wall that is failing can always be
// fixed from the dashboard rather than from itself.
//
// Interaction is TV-first (PRD V4 §11.3): arrows select, Enter fullscreens,
// Escape returns to the grid. No mouse required.

import AppKit
import AVFoundation

final class WallViewController: NSViewController {
    private var tiles: [CameraTileView] = []
    private var focusedIndex = 0
    private var fullscreenIndex: Int?
    private let statusLabel = NSTextField(labelWithString: "Connecting to camera service…")
    private let config = WallConfigClient()
    private var refreshTimer: Timer?
    private var fullscreenTimer: Timer?

    /// Seconds before a fullscreen tile returns to the grid. 0 disables.
    private let fullscreenTimeout: TimeInterval = 30

    override func loadView() {
        let root = NSView(frame: .init(x: 0, y: 0, width: 1280, height: 720))
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.black.cgColor

        statusLabel.font = .systemFont(ofSize: 22, weight: .medium)
        statusLabel.textColor = .white
        statusLabel.alignment = .center
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(statusLabel)
        NSLayoutConstraint.activate([
            statusLabel.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            statusLabel.centerYAnchor.constraint(equalTo: root.centerYAnchor),
        ])
        view = root
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(self)
        Task { await loadCameras() }
        // Re-read config periodically so renames, reordering and enable/disable
        // from the dashboard land without restarting the wall.
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { await self?.loadCameras() }
        }
    }

    // MARK: - configuration

    private func loadCameras() async {
        do {
            let cameras = try await config.cameras()
            await MainActor.run { self.apply(cameras) }
        } catch {
            await MainActor.run {
                // The service being down is a normal startup state, not an
                // error page. Keep retrying and say so plainly.
                if self.tiles.isEmpty {
                    self.statusLabel.stringValue = "Connecting to camera service…"
                    self.statusLabel.isHidden = false
                }
            }
        }
    }

    private func apply(_ cameras: [WallCamera]) {
        // Only rebuild when the set actually changes; otherwise a periodic
        // refresh would tear down every live stream every 15 seconds.
        let current = tiles.map(\.camera)
        guard current != cameras else { return }

        tiles.forEach { $0.stop(); $0.removeFromSuperview() }
        tiles = cameras.map(CameraTileView.init(camera:))
        tiles.forEach { view.addSubview($0); $0.start() }

        statusLabel.isHidden = !tiles.isEmpty
        if tiles.isEmpty {
            statusLabel.stringValue = "No cameras enabled for this location"
        }
        focusedIndex = min(focusedIndex, max(0, tiles.count - 1))
        fullscreenIndex = nil
        relayout()
    }

    // MARK: - layout

    override func viewDidLayout() {
        super.viewDidLayout()
        relayout()
    }

    private func relayout() {
        guard !tiles.isEmpty else { return }
        let bounds = view.bounds
        let gap: CGFloat = 2 // video should dominate; chrome is minimal

        if let index = fullscreenIndex, tiles.indices.contains(index) {
            for (i, tile) in tiles.enumerated() {
                tile.isHidden = i != index
                tile.isFocused = false
                if i == index { tile.frame = bounds }
            }
            return
        }

        let (columns, rows) = GridLayout.dimensions(for: tiles.count)
        let cellWidth = (bounds.width - gap * CGFloat(columns - 1)) / CGFloat(columns)
        let cellHeight = (bounds.height - gap * CGFloat(rows - 1)) / CGFloat(rows)

        for (index, tile) in tiles.enumerated() {
            tile.isHidden = false
            let column = index % columns
            let row = index / columns
            tile.frame = CGRect(
                x: CGFloat(column) * (cellWidth + gap),
                // AppKit's origin is bottom-left; fill top-down so tile order
                // reads the way people expect.
                y: bounds.height - CGFloat(row + 1) * cellHeight - CGFloat(row) * gap,
                width: cellWidth,
                height: cellHeight
            )
            tile.isFocused = (index == focusedIndex) && tiles.count > 1
        }
    }

    // MARK: - remote / keyboard

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        let (columns, _) = GridLayout.dimensions(for: max(tiles.count, 1))
        switch event.keyCode {
        case 123: move(by: -1)                      // ←
        case 124: move(by: 1)                       // →
        case 126: move(by: -columns)                // ↑
        case 125: move(by: columns)                 // ↓
        case 36, 76: toggleFullscreen()             // Return / Enter
        case 53: exitFullscreen()                   // Escape
        default: super.keyDown(with: event)
        }
    }

    private func move(by delta: Int) {
        guard !tiles.isEmpty, fullscreenIndex == nil else { return }
        focusedIndex = max(0, min(tiles.count - 1, focusedIndex + delta))
        relayout()
    }

    private func toggleFullscreen() {
        guard !tiles.isEmpty else { return }
        if fullscreenIndex == nil {
            fullscreenIndex = focusedIndex
            // Auto-return so a tile left fullscreen by a passer-by does not
            // silently hide the rest of the wall indefinitely.
            if fullscreenTimeout > 0 {
                fullscreenTimer?.invalidate()
                fullscreenTimer = Timer.scheduledTimer(withTimeInterval: fullscreenTimeout,
                                                       repeats: false) { [weak self] _ in
                    Task { @MainActor in self?.exitFullscreen() }
                }
            }
        } else {
            exitFullscreen()
            return
        }
        relayout()
    }

    private func exitFullscreen() {
        fullscreenTimer?.invalidate()
        fullscreenTimer = nil
        guard fullscreenIndex != nil else { return }
        fullscreenIndex = nil
        relayout()
    }
}

// MARK: - application

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow!
    private var activity: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // An appliance must never be throttled or slept out from under itself.
        // Without this macOS will nap a long-running foreground-idle app, which
        // presents as mysterious frame stutter (PRD V4 §8).
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled, .idleDisplaySleepDisabled],
            reason: "Camera wall must render continuously"
        )
        ProcessInfo.processInfo.disableSuddenTermination()

        window = NSWindow(
            contentRect: .init(x: 0, y: 0, width: 1280, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Camera Wall"
        window.backgroundColor = .black
        window.contentViewController = WallViewController()
        window.center()
        window.makeKeyAndOrderFront(nil)

        if CommandLine.arguments.contains("--fullscreen") {
            window.toggleFullScreen(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
