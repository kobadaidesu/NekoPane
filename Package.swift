// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NekoPane",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "NekoCore"),
        .testTarget(name: "NekoCoreTests", dependencies: ["NekoCore"])
    ]
)
