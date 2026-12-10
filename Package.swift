// swift-tools-version:6.0
import PackageDescription

let settings: [SwiftSetting] = [.swiftLanguageMode(.v5)]

var products: [Product] = [
    .executable(name: "pcc", targets: ["pcc"]),
    .library(name: "CAMCore", targets: ["CAMCore"]),
]
var targets: [Target] = [
    .target(name: "CAMCore", swiftSettings: settings),
    .executableTarget(name: "pcc", dependencies: ["CAMCore"], swiftSettings: settings),
    .testTarget(name: "CAMCoreTests", dependencies: ["CAMCore"], swiftSettings: settings),
]

#if os(macOS)
// The SwiftUI/AppKit app only builds on macOS. The Windows front end will be added as its own target.
products.insert(.executable(name: "PlasmaCutCam", targets: ["PlasmaCutCam"]), at: 0)
targets.append(.executableTarget(name: "PlasmaCutCam", dependencies: ["CAMCore"], swiftSettings: settings))
#endif

let package = Package(
    name: "PlasmaCutCam",
    platforms: [.macOS(.v14)],
    products: products,
    targets: targets
)
