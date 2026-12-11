// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Thataway",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "ThatawayCore"),
        .executableTarget(name: "Thataway", dependencies: ["ThatawayCore"]),
        .testTarget(name: "ThatawayCoreTests", dependencies: ["ThatawayCore"]),
    ]
)
