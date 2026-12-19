import SwiftUI
import AppKit
import CAMCore

/// Version and build details, read from the app's Info.plist (written by scripts/build_app.sh).
/// A `swift run` debug build has no Info.plist, so it reports itself as a development build.
enum AppInfo {
    private static var info: [String: Any] { Bundle.main.infoDictionary ?? [:] }

    static var version: String { info["CFBundleShortVersionString"] as? String ?? "development build" }
    static var build: String? { info["CFBundleVersion"] as? String }
    static var commit: String? { (info["PCCGitCommit"] as? String).flatMap { $0.isEmpty ? nil : $0 } }
    static var buildDate: String? { (info["PCCBuildDate"] as? String).flatMap { $0.isEmpty ? nil : $0 } }

    static var versionLine: String {
        var s = "Version \(version)"
        if let build, Bundle.main.infoDictionary?["CFBundleShortVersionString"] != nil { s += " (build \(build))" }
        return s
    }

    static var buildLine: String? {
        let parts = [commit.map { "commit \($0)" }, buildDate.map { "built \($0)" }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static var systemLine: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        #if arch(arm64)
        let arch = "Apple Silicon"
        #else
        let arch = "Intel"
        #endif
        return "macOS \(v.majorVersion).\(v.minorVersion).\(v.patchVersion) · \(arch)"
    }

    /// The splash picture: Contents/Resources/splash.jpg in the app; the repository's Resources folder in debug builds.
    static let splashImage: NSImage? = {
        if let u = Bundle.main.url(forResource: "splash", withExtension: "jpg"), let i = NSImage(contentsOf: u) { return i }
        #if DEBUG
        let dev = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/splash.jpg")
        return NSImage(contentsOf: dev)
        #else
        return nil
        #endif
    }()
}

/// The splash / About window: shown briefly at launch, and on demand from PlasmaCutCam ▸ About PlasmaCutCam.
@MainActor
final class SplashController {
    static let shared = SplashController()
    static let showAtLaunchKey = "showSplashAtLaunch"

    private var panel: NSPanel?
    private var autoCloseWork: DispatchWorkItem?

    /// Called once at launch: shows the splash unless the user turned it off or a developer test is running.
    func showAtLaunchIfWanted() {
        UserDefaults.standard.register(defaults: [Self.showAtLaunchKey: true])
        let env = ProcessInfo.processInfo.environment
        guard UserDefaults.standard.bool(forKey: Self.showAtLaunchKey),
              env["PCC_SNAPSHOT"] == nil, env["PCC_NOSPLASH"] == nil else { return }
        show(atLaunch: true)
    }

    /// `atLaunch`: closes itself after a few seconds (or on a click). Otherwise it stays until closed.
    func show(atLaunch: Bool = false) {
        close()
        let view = SplashView(atLaunch: atLaunch) { [weak self] in self?.close() }
        let host = NSHostingView(rootView: view)
        host.frame.size = host.fittingSize

        let p = SplashPanel(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                            styleMask: [.borderless], backing: .buffered, defer: false)
        p.contentView = host
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .floating
        p.isMovableByWindowBackground = true
        p.isReleasedWhenClosed = false
        p.onCancel = { [weak self] in self?.close() }
        p.center()
        p.alphaValue = 0
        p.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { $0.duration = 0.2; p.animator().alphaValue = 1 }
        panel = p

        if atLaunch {
            let work = DispatchWorkItem { [weak self] in self?.fadeOut() }
            autoCloseWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.5, execute: work)
        }
    }

    func close() {
        autoCloseWork?.cancel()
        autoCloseWork = nil
        panel?.orderOut(nil)
        panel = nil
    }

    private func fadeOut() {
        guard let p = panel else { return }
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.35; p.animator().alphaValue = 0 },
                                             completionHandler: { [weak self] in
            MainActor.assumeIsolated { if self?.panel === p { self?.close() } }
        })
    }
}

/// A borderless panel that can still take key focus, so Esc / Return close it.
final class SplashPanel: NSPanel {
    var onCancel: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

struct SplashView: View {
    let atLaunch: Bool
    let dismiss: () -> Void
    @AppStorage(SplashController.showAtLaunchKey) private var showAtLaunch = true

    private let width: CGFloat = 720

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .bottomLeading) {
                if let img = AppInfo.splashImage {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: width, height: width * 9 / 16)
                        .clipped()
                } else {
                    Rectangle().fill(.black).frame(width: width, height: width * 9 / 16)
                }
                LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .center, endPoint: .bottom)
                    .frame(width: width, height: width * 9 / 16)
                VStack(alignment: .leading, spacing: 2) {
                    Text("PlasmaCutCam")
                        .font(.system(size: 38, weight: .heavy, design: .rounded))
                    Text("CAM for CNC plasma tables")
                        .font(.system(size: 15, weight: .medium))
                        .opacity(0.9)
                }
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.6), radius: 4)
                .padding(20)
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text(AppInfo.versionLine).font(.headline)
                    Spacer()
                    Text(AppInfo.systemLine).font(.caption).foregroundStyle(.secondary)
                }
                if let b = AppInfo.buildLine {
                    Text(b).font(.caption.monospaced()).foregroundStyle(.secondary)
                }

                Text("Import a drawing → assign operations and tools → nest → simulate → post G-code.")
                    .font(.callout)

                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                    GridRow {
                        Text("Imports").foregroundStyle(.secondary)
                        Text("DXF, SVG, SolidCraft designs")
                    }
                    GridRow {
                        Text("Posts").foregroundStyle(.secondary)
                        Text(PostProcessor.builtIns.map(\.name).joined(separator: "\n"))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .font(.caption)

                Divider()

                HStack {
                    Toggle("Show this window at startup", isOn: $showAtLaunch)
                        .toggleStyle(.checkbox)
                        .font(.caption)
                    Spacer()
                    if atLaunch {
                        Text("Click anywhere to continue").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Button("Close", action: dismiss)
                            .keyboardShortcut(.defaultAction)
                    }
                }
            }
            .padding(18)
            .frame(width: width, alignment: .leading)
            .background(.regularMaterial)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.15)))
        .contentShape(Rectangle())
        .onTapGesture { if atLaunch { dismiss() } }
    }
}
