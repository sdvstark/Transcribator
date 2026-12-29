// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Transcribator",
    platforms: [.macOS(.v14)],
    products: [.library(name: "TranscribatorCore", targets: ["TranscribatorCore"])],
    targets: [
        .target(name: "TranscribatorCore"),
        .testTarget(name: "TranscribatorCoreTests", dependencies: ["TranscribatorCore"]),
    ]
)
