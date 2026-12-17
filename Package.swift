// swift-tools-version:5.9
// The package exists for the tests: scripts/build-app.sh compiles the app with swiftc directly.
import PackageDescription

let package = Package(
    name: "LightWrite",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "LightWriteCore"),
        .testTarget(name: "LightWriteCoreTests", dependencies: ["LightWriteCore"]),
    ]
)
