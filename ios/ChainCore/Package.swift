// swift-tools-version: 6.0
// ChainCore: the app's platform-neutral logic (config, ranging logic, and
// later protocol models, networking and game state). It builds for macOS too,
// so its tests run with `swift test` on a Mac — no Simulator, no Xcode build.
// iOS-only glue (SwiftUI views, NearbyInteraction) stays in the app target.
import PackageDescription

let package = Package(
    name: "ChainCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "ChainCore", targets: ["ChainCore"]),
    ],
    targets: [
        .target(name: "ChainCore"),
        .testTarget(name: "ChainCoreTests", dependencies: ["ChainCore"]),
    ]
)
