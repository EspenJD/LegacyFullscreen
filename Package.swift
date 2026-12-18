// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "LegacyFullscreenKit",
    platforms: [.macOS(.v26)],
    products: [.library(name: "LegacyFullscreenKit", targets: ["LegacyFullscreenKit"])],
    targets: [
        .target(name: "FullscreenAppKit"),
        .target(name: "LegacyFullscreenKit", dependencies: ["FullscreenAppKit"]),
        .testTarget(name: "LegacyFullscreenTests", dependencies: ["LegacyFullscreenKit"], path: "Tests")
    ]
)
