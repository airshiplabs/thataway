// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Wield",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "WieldCore"),
        .executableTarget(name: "Wield", dependencies: ["WieldCore"]),
        .executableTarget(name: "WieldE2E", dependencies: ["WieldCore"]),
        .executableTarget(name: "WieldFixture"),
        .testTarget(name: "WieldCoreTests", dependencies: ["WieldCore"]),
    ]
)
