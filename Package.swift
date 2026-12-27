// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Ladder",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "LadderCore"),
        .executableTarget(name: "Ladder", dependencies: ["LadderCore"]),
        .testTarget(name: "LadderCoreTests", dependencies: ["LadderCore"]),
    ]
)
