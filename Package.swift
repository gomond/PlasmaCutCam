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

#if os(Windows)
// Native Win32 front end (see docs/windows-port-plan.md).
products.insert(.executable(name: "PlasmaCutCam", targets: ["PlasmaCutCamWin"]), at: 0)
targets.append(.target(name: "CGdiPlus", linkerSettings: [.linkedLibrary("gdiplus")]))
targets.append(.executableTarget(
    name: "PlasmaCutCamWin",
    dependencies: ["CAMCore", "CGdiPlus"],
    exclude: ["Resources"],
    swiftSettings: settings,
    linkerSettings: [
        .linkedLibrary("user32"), .linkedLibrary("gdi32"), .linkedLibrary("comctl32"),
        .linkedLibrary("comdlg32"), .linkedLibrary("shell32"), .linkedLibrary("ole32"),
        // common controls v6 (visual styles), DPI awareness; GUI subsystem (no console window)
        .unsafeFlags(["-Xlinker", "/MANIFEST:EMBED",
                      "-Xlinker", "/MANIFESTINPUT:\(Context.packageDirectory)/Sources/PlasmaCutCamWin/Resources/PlasmaCutCam.manifest",
                      "-Xlinker", "/SUBSYSTEM:WINDOWS", "-Xlinker", "/ENTRY:mainCRTStartup"]),
    ]))
#endif

#if os(macOS)
// The SwiftUI/AppKit app only builds on macOS.
products.insert(.executable(name: "PlasmaCutCam", targets: ["PlasmaCutCam"]), at: 0)
targets.append(.executableTarget(name: "PlasmaCutCam", dependencies: ["CAMCore"], swiftSettings: settings))
#endif

let package = Package(
    name: "PlasmaCutCam",
    platforms: [.macOS(.v14)],
    products: products,
    targets: targets
)
