import Foundation

/// A camera as the wall needs it.
///
/// Mirrors the normalized model the config service serves (PRD V3 §10). No
/// Wyze-specific field appears here — that boundary is what lets other camera
/// vendors become tiles later without touching the wall.
struct WallCamera: Codable, Equatable, Sendable {
    var id: String
    var name: String
    var streamName: String
    var enabled: Bool
    var order: Int
    var aspect: String
    var audio: Bool
    var site: String?
    var cloudDependent: Bool?
    var rtspPath: String?
    var pannable: Bool?

    var rtspURL: URL {
        if let path = rtspPath, let url = URL(string: path) { return url }
        return URL(string: "rtsp://127.0.0.1:8554/\(streamName)")!
    }
}

private struct WallResponse: Codable {
    var cameras: [WallCamera]
    var displayId: UInt32
    var ready: Bool
}

/// What the wall should render right now.
struct WallState {
    var cameras: [WallCamera]
    /// CoreGraphics display ID chosen during setup. 0 means "not chosen yet".
    var displayID: UInt32
    var ready: Bool
}

/// Reads wall configuration from the config service, and sends camera
/// commands to it.
///
/// The wall is a renderer, not a config owner: it never writes configuration.
/// Everything editable lives behind the dashboard, so a crash-looping wall can
/// always be fixed from elsewhere (docs/AMENDMENT-01-setup-dashboard.md).
/// Pan/tilt is a command, not state — it changes where a camera points, never
/// what the appliance believes.
struct WallConfigClient {
    var baseURL = URL(string: "http://127.0.0.1:5081")!

    func wall() async throws -> WallState {
        let (data, response) = try await URLSession.shared.data(from: baseURL.appending(path: "api/wall"))
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw WallError.configUnavailable
        }
        let decoded = try JSONDecoder().decode(WallResponse.self, from: data)
        // The service already filters to enabled cameras; sorting here keeps
        // tile order stable regardless of map iteration order upstream.
        return WallState(
            cameras: decoded.cameras.sorted {
                $0.order == $1.order ? $0.name < $1.name : $0.order < $1.order
            },
            displayID: decoded.displayId,
            ready: decoded.ready
        )
    }

    /// Nudges a camera. Fire-and-forget by design: the wall is unattended, so
    /// a failed pan is logged and dropped rather than shown. Never blocks the
    /// render loop and never changes what is drawn.
    func ptz(cameraID: String, dir: String) async {
        var req = URLRequest(url: baseURL.appendingPathComponent("api/cameras/\(cameraID)/ptz"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data("{\"dir\":\"\(dir)\"}".utf8)
        req.timeoutInterval = 3

        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            if let http = resp as? HTTPURLResponse,
               http.statusCode != 204 && http.statusCode != 409 {
                // 409 is an expected drop (rate limit), not worth logging.
                NSLog("ptz \(cameraID) \(dir): HTTP \(http.statusCode)")
            }
        } catch {
            NSLog("ptz \(cameraID) \(dir): \(error.localizedDescription)")
        }
    }
}

enum WallError: Error, CustomStringConvertible {
    case configUnavailable

    var description: String {
        switch self {
        case .configUnavailable: "Camera service unavailable"
        }
    }
}

/// Grid geometry for the wall.
///
/// Tiles are always **16:9**, because camera video is 16:9 and anything else
/// either crops it or pillarboxes every tile. Choosing rows and columns from
/// the camera count alone is not enough: two cameras side by side in a 16:9
/// window produces 8:9 tiles — taller than they are wide — and `resizeAspectFill`
/// then throws away most of each frame.
///
/// So the arrangement is chosen to maximise tile area subject to staying 16:9,
/// and the resulting grid is centred, letterboxing the leftover space.
enum GridLayout {
    static let tileAspect: CGFloat = 16.0 / 9.0

    struct Layout {
        var columns: Int
        var rows: Int
        var tileSize: CGSize
        var origin: CGPoint   // bottom-left of the grid within the container
    }

    /// Preferred arrangement for a camera count, ignoring container shape.
    /// Used for keyboard navigation, where only the column count matters.
    static func dimensions(for count: Int) -> (columns: Int, rows: Int) {
        switch count {
        case 0, 1: return (1, 1)
        case 2:    return (2, 1)
        case 3, 4: return (2, 2)
        case 5, 6: return (3, 2)
        case 7, 8: return (4, 2)
        case 9:    return (3, 3)
        case 10...12: return (4, 3)
        default:
            let columns = Int(ceil(Double(count).squareRoot()))
            return (columns, Int(ceil(Double(count) / Double(columns))))
        }
    }

    /// Best 16:9 layout for `count` tiles inside `bounds`.
    ///
    /// Every column count is tried rather than assuming one: which arrangement
    /// wins depends on the screen's shape as much as the camera count. On a
    /// 16:9 TV two cameras are best side by side; on a portrait or ultrawide
    /// display the answer differs, and the appliance should not look wrong
    /// because someone plugged in an unusual screen.
    static func layout(count: Int, in bounds: CGRect, gap: CGFloat) -> Layout {
        guard count > 0, bounds.width > 0, bounds.height > 0 else {
            return Layout(columns: 1, rows: 1, tileSize: bounds.size, origin: .zero)
        }

        var best = Layout(columns: 1, rows: count, tileSize: .zero, origin: .zero)
        var bestArea: CGFloat = -1

        for columns in 1...count {
            let rows = Int(ceil(Double(count) / Double(columns)))

            let availableW = bounds.width - gap * CGFloat(columns - 1)
            let availableH = bounds.height - gap * CGFloat(rows - 1)
            guard availableW > 0, availableH > 0 else { continue }

            // Largest 16:9 tile that fits both constraints.
            let widthFromColumns = availableW / CGFloat(columns)
            let widthFromRows = (availableH / CGFloat(rows)) * tileAspect
            let tileW = min(widthFromColumns, widthFromRows)
            let tileH = tileW / tileAspect
            guard tileW > 0, tileH > 0 else { continue }

            let area = tileW * tileH
            if area > bestArea {
                bestArea = area
                let gridW = tileW * CGFloat(columns) + gap * CGFloat(columns - 1)
                let gridH = tileH * CGFloat(rows) + gap * CGFloat(rows - 1)
                best = Layout(
                    columns: columns,
                    rows: rows,
                    tileSize: CGSize(width: tileW, height: tileH),
                    // Centre so the black bars are shared top/bottom rather
                    // than dumped on one edge.
                    origin: CGPoint(x: bounds.minX + (bounds.width - gridW) / 2,
                                    y: bounds.minY + (bounds.height - gridH) / 2)
                )
            }
        }
        return best
    }
}
