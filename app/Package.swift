// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "app",
    platforms: [.macOS(.v15)],
    targets: [
        // The engine: no SwiftUI, no AppKit, never opens an original for writing.
        .target(name: "Engine"),
        .executableTarget(name: "EditorApp", dependencies: ["Engine"]),
        // Generated clips for the tests and the smoke run. The app does not use them.
        .target(name: "TestClips"),
        .executableTarget(name: "make-clips", dependencies: ["TestClips"]),
        .testTarget(name: "EngineTests", dependencies: ["Engine", "TestClips"]),
    ]
)
