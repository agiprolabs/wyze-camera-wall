// display-tool — enumerate connected displays as JSON.
//
// A tiny helper because only AppKit knows what is plugged in. The setup wizard
// shells out to this rather than the Go service guessing from system_profiler,
// which reports differently across macOS versions and misses resolution.
//
//   display-tool            → JSON array of displays
//
// Each entry carries a stable `id` (the CoreGraphics display ID) plus enough
// human detail to pick the right one from a list: an appliance is usually
// headless apart from the TV, but a person setting it up may have a laptop
// screen and a monitor attached too.

import AppKit
import CoreGraphics

struct Display: Codable {
    var id: UInt32
    var name: String
    var width: Int
    var height: Int
    var refreshHz: Int
    var isBuiltin: Bool
    var isMain: Bool
}

let screens = NSScreen.screens
var displays: [Display] = []

for screen in screens {
    guard let number = screen.deviceDescription[
        NSDeviceDescriptionKey("NSScreenNumber")
    ] as? NSNumber else { continue }

    let id = CGDirectDisplayID(number.uint32Value)
    let frame = screen.frame

    // Refresh rate can legitimately report 0 on some displays; treat that as
    // unknown rather than pretending it is 0 Hz.
    var refresh = 0
    if let mode = CGDisplayCopyDisplayMode(id) {
        refresh = Int(mode.refreshRate.rounded())
    }

    displays.append(Display(
        id: number.uint32Value,
        name: screen.localizedName,
        width: Int(frame.width),
        height: Int(frame.height),
        refreshHz: refresh,
        isBuiltin: CGDisplayIsBuiltin(id) != 0,
        isMain: screen == NSScreen.main
    ))
}

// Externals first: on an appliance the TV is what you want, and it should be
// the obvious default rather than something to hunt for below the laptop panel.
displays.sort { a, b in
    if a.isBuiltin != b.isBuiltin { return !a.isBuiltin }
    return a.id < b.id
}

let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
if let data = try? encoder.encode(displays), let text = String(data: data, encoding: .utf8) {
    print(text)
} else {
    print("[]")
    exit(1)
}
