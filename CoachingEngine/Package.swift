// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "CoachingEngine",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [
        .library(name: "CoachingEngine", targets: ["CoachingEngine"])
    ],
    targets: [
        .target(
            name: "CoachingEngine",
            // The neck detector works on pixels and is far too slow for live
            // video without optimisation, so Debug builds optimise it too.
            swiftSettings: [.unsafeFlags(["-O"], .when(configuration: .debug))]
        ),
        .testTarget(name: "CoachingEngineTests", dependencies: ["CoachingEngine"])
    ]
)
