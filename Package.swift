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

// Windows and Linux: Sources/Desktop/Shared (app model, sidebar panels, help) plus that platform's
// folder. Only one of the two targets exists in a build, so they can share the folder.

#if os(Windows)
// Native Win32 front end (see docs/windows-port-plan.md).
products.insert(.executable(name: "PlasmaCutCam", targets: ["PlasmaCutCamWin"]), at: 0)
targets.append(.target(name: "CGdiPlus", linkerSettings: [.linkedLibrary("gdiplus")]))
targets.append(.executableTarget(
    name: "PlasmaCutCamWin",
    dependencies: ["CAMCore", "CGdiPlus"],
    path: "Sources/Desktop",
    exclude: ["Linux", "Windows/Resources"],
    swiftSettings: settings,
    linkerSettings: [
        .linkedLibrary("user32"), .linkedLibrary("gdi32"), .linkedLibrary("comctl32"),
        .linkedLibrary("comdlg32"), .linkedLibrary("shell32"), .linkedLibrary("ole32"),
        // common controls v6 (visual styles), DPI awareness; GUI subsystem (no console window)
        .unsafeFlags(["-Xlinker", "/MANIFEST:EMBED",
                      "-Xlinker", "/MANIFESTINPUT:\(Context.packageDirectory)/Sources/Desktop/Windows/Resources/PlasmaCutCam.manifest",
                      "-Xlinker", "/SUBSYSTEM:WINDOWS", "-Xlinker", "/ENTRY:mainCRTStartup"]),
    ]))
#endif

#if os(Linux)
// GTK 4 front end (see docs/linux-port.md). Needs the GTK 4 development files: apt install libgtk-4-dev
products.insert(.executable(name: "PlasmaCutCam", targets: ["PlasmaCutCamLinux"]), at: 0)
targets.append(.systemLibrary(name: "CGtk", pkgConfig: "gtk4", providers: [.apt(["libgtk-4-dev"])]))
targets.append(.executableTarget(
    name: "PlasmaCutCamLinux",
    dependencies: ["CAMCore", "CGtk"],
    path: "Sources/Desktop",
    exclude: ["Windows"],
    swiftSettings: settings))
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
