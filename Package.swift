// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "BlockPixel",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "BlockPixel",
            path: "Sources/BlockPixel",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
