// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NekoPane",
    platforms: [.macOS(.v14)],
    targets: [
        .systemLibrary(name: "CSQLite", pkgConfig: "sqlite3", providers: [.apt(["libsqlite3-dev"])]),
        .target(name: "NekoCore", dependencies: ["CSQLite"]),
        .testTarget(name: "NekoCoreTests", dependencies: ["NekoCore"])
    ]
)
