// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "CameraWall",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "CameraWallKit", targets: ["CameraWallKit"]),
        .executable(name: "CameraWallApp", targets: ["CameraWallApp"]),
    ],
    targets: [
        .target(name: "CameraWallKit"),
        .executableTarget(name: "CameraWallApp", dependencies: ["CameraWallKit"]),
        .testTarget(name: "CameraWallKitTests", dependencies: ["CameraWallKit"]),
    ]
)
