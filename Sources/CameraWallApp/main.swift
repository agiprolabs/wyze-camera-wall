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
    /// Display chosen during setup. Published so the window can follow it.
    private(set) var chosenDisplayID: UInt32 = 0
    /// Columns in the current layout, for arrow-key navigation.
    private var gridColumns = 1
    var onDisplayChange: ((UInt32) -> Void)?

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
            let state = try await config.wall()
            await MainActor.run {
                if state.displayID != self.chosenDisplayID {
                    self.chosenDisplayID = state.displayID
                    self.onDisplayChange?(state.displayID)
                }
                self.apply(state.cameras)
            }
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
            // Distinguish "setup unfinished" from "cameras all disabled": they
            // need different things from whoever is standing in front of it.
            statusLabel.stringValue = "No cameras selected — finish setup at http://127.0.0.1:5081"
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

        let grid = GridLayout.layout(count: tiles.count, in: bounds, gap: gap)
        gridColumns = grid.columns

        for (index, tile) in tiles.enumerated() {
            tile.isHidden = false
            let column = index % grid.columns
            let row = index / grid.columns

            // Centre the last row when it is short, so three cameras read as a
            // deliberate arrangement rather than a gap on the right.
            let tilesInRow = min(grid.columns, tiles.count - row * grid.columns)
            let rowWidth = CGFloat(tilesInRow) * grid.tileSize.width + gap * CGFloat(tilesInRow - 1)
            let fullWidth = CGFloat(grid.columns) * grid.tileSize.width + gap * CGFloat(grid.columns - 1)
            let rowInset = (fullWidth - rowWidth) / 2

            tile.frame = CGRect(
                x: grid.origin.x + rowInset + CGFloat(column) * (grid.tileSize.width + gap),
                // AppKit's origin is bottom-left; fill top-down so tile order
                // reads the way people expect.
                y: grid.origin.y
                    + CGFloat(grid.rows - row - 1) * (grid.tileSize.height + gap),
                width: grid.tileSize.width,
                height: grid.tileSize.height
            )
            tile.isFocused = (index == focusedIndex) && tiles.count > 1
        }
    }

    // MARK: - remote / keyboard

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        let columns = max(gridColumns, 1)

        // In fullscreen the arrows drive the camera, not the selection.
        if fullscreenIndex != nil {
            switch event.keyCode {
            case 123: pan("left")
            case 124: pan("right")
            case 126: pan("up")
            case 125: pan("down")
            case 36, 76: toggleFullscreen()
            case 53: exitFullscreen()
            default: super.keyDown(with: event)
            }
            return
        }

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

    private func pan(_ dir: String) {
        guard let index = fullscreenIndex, index < tiles.count else { return }
        let camera = tiles[index].camera
        guard camera.pannable == true else { return }  // fixed cameras: silent no-op

        // Someone is actively adjusting this camera; don't yank it back to the
        // grid mid-pan.
        restartFullscreenTimer()

        Task { await config.ptz(cameraID: camera.id, dir: dir) }
    }

    private func toggleFullscreen() {
        guard !tiles.isEmpty else { return }
        if fullscreenIndex == nil {
            fullscreenIndex = focusedIndex
            // Auto-return so a tile left fullscreen by a passer-by does not
            // silently hide the rest of the wall indefinitely.
            restartFullscreenTimer()
        } else {
            exitFullscreen()
            return
        }
        relayout()
    }

    private func restartFullscreenTimer() {
        fullscreenTimer?.invalidate()
        fullscreenTimer = nil
        guard fullscreenTimeout > 0, fullscreenIndex != nil else { return }
        fullscreenTimer = Timer.scheduledTimer(withTimeInterval: fullscreenTimeout,
                                               repeats: false) { [weak self] _ in
            Task { @MainActor in self?.exitFullscreen() }
        }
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
    private var wantsFullscreen = false
    private var placedDisplayID: UInt32 = 0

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

        let controller = WallViewController()
        controller.onDisplayChange = { [weak self] id in self?.move(toDisplay: id) }
        window.contentViewController = controller
        window.center()
        window.makeKeyAndOrderFront(nil)

        wantsFullscreen = CommandLine.arguments.contains("--fullscreen")
        if wantsFullscreen {
            window.toggleFullScreen(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Moves the window to the display chosen during setup.
    ///
    /// Matching on CoreGraphics display ID rather than screen index matters:
    /// indices reshuffle when a display sleeps, is unplugged, or the Mac boots
    /// before the TV finishes waking, and an index-based choice would silently
    /// land the wall on the wrong screen.
    private func move(toDisplay id: UInt32) {
        guard id != 0, id != placedDisplayID else { return }
        guard let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
                .uint32Value == id
        }) else {
            // The chosen display is not attached — a TV that is off, or an
            // appliance that booted first. Stay where we are and try again on
            // the next poll rather than guessing at another screen.
            return
        }
        placedDisplayID = id

        let wasFullscreen = window.styleMask.contains(.fullScreen)
        if wasFullscreen { window.toggleFullScreen(nil) }

        window.setFrame(screen.frame, display: true)
        if wantsFullscreen || wasFullscreen {
            // Let the un-fullscreen animation settle before re-entering, or
            // AppKit drops the request.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                self?.window.toggleFullScreen(nil)
            }
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
