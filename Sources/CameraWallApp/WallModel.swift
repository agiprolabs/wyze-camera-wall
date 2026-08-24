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
    var site: String
    var cloudDependent: Bool
    var rtspPath: String?

    var rtspURL: URL {
        if let path = rtspPath, let url = URL(string: path) { return url }
        return URL(string: "rtsp://127.0.0.1:8554/\(streamName)")!
    }
}

private struct CamerasResponse: Codable {
    var cameras: [WallCamera]
    var bridgeReachable: Bool
}

/// Reads wall configuration from the config service.
///
/// The wall is a renderer, not a config owner: it never writes. Everything
/// editable lives behind the dashboard, so a crash-looping wall can always be
/// fixed from elsewhere (docs/AMENDMENT-01-setup-dashboard.md).
struct WallConfigClient {
    var baseURL = URL(string: "http://127.0.0.1:5081")!

    func cameras() async throws -> [WallCamera] {
        let (data, response) = try await URLSession.shared.data(from: baseURL.appending(path: "api/cameras"))
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw WallError.configUnavailable
        }
        let decoded = try JSONDecoder().decode(CamerasResponse.self, from: data)
        // Only enabled cameras are rendered. Remote-site cameras default to
        // disabled, so an install at either location shows what it can stream.
        return decoded.cameras
            .filter(\.enabled)
            .sorted { $0.order == $1.order ? $0.name < $1.name : $0.order < $1.order }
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

/// Chooses a grid for a camera count (PRD V4 §11.3 / V1 §11).
enum GridLayout {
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
            // Beyond the specified layouts, stay as square as possible rather
            // than refusing to render.
            let columns = Int(ceil(Double(count).squareRoot()))
            return (columns, Int(ceil(Double(count) / Double(columns))))
        }
    }
}
