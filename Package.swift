// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "StreamTally",
    platforms: [.macOS(.v14)],
    targets: [
        // Everything that isn't the window: the Whatnot connection, totals and fees.
        .target(name: "StreamTallyCore", path: "Sources/StreamTallyCore"),
        .executableTarget(name: "StreamTally", dependencies: ["StreamTallyCore"], path: "Sources/StreamTally"),
        .testTarget(name: "StreamTallyCoreTests", dependencies: ["StreamTallyCore"],
                    path: "Tests/StreamTallyCoreTests"),
    ]
)
