// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "app",
    platforms: [.macOS(.v15)],
    targets: [
        // The engine: no SwiftUI, no AppKit, never opens an original for writing.
        .target(name: "Engine"),
        // The film as a Mac document: its file, and where it may be written.
        .target(name: "FilmDocuments", dependencies: ["Engine"]),
        // TestClips only for the colours the smoke run checks pictures by.
        .executableTarget(name: "EditorApp", dependencies: ["Engine", "FilmDocuments", "TestClips"]),
        // Generated clips for the tests and the smoke run. The app does not use them.
        .target(name: "TestClips"),
        .executableTarget(name: "make-clips", dependencies: ["TestClips"]),
        .testTarget(name: "EngineTests", dependencies: ["Engine", "FilmDocuments", "TestClips", "EditorApp"]),
    ]
)
