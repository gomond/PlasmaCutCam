// swift-tools-version:6.0
import PackageDescription

let settings: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
    name: "PlasmaCutCam",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "PlasmaCutCam", targets: ["PlasmaCutCam"]),
        .executable(name: "pcc", targets: ["pcc"]),
        .library(name: "CAMCore", targets: ["CAMCore"]),
    ],
    targets: [
        .target(name: "CAMCore", swiftSettings: settings),
        .executableTarget(name: "PlasmaCutCam", dependencies: ["CAMCore"], swiftSettings: settings),
        .executableTarget(name: "pcc", dependencies: ["CAMCore"], swiftSettings: settings),
        .testTarget(name: "CAMCoreTests", dependencies: ["CAMCore"], swiftSettings: settings),
    ]
)
