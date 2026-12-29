// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "braw-test",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "BrawKit"),
        .executableTarget(name: "braw-test", dependencies: ["BrawKit"]),
        .executableTarget(name: "BrawApp", dependencies: ["BrawKit"]),
        .testTarget(name: "BrawKitTests", dependencies: ["BrawKit"]),
    ],
    swiftLanguageModes: [.v5]
)
