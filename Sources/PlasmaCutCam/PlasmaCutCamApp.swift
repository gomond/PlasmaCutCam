import SwiftUI
import AppKit
import CAMCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: AppModel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        DebugSnapshot.scheduleIfRequested(self)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else { return .terminateNow }
        return model.confirmDiscard() ? .terminateNow : .terminateCancel
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for u in urls { model?.open(url: u) }
    }
}

@main
struct PlasmaCutCamApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @State private var model = AppModel()

    var body: some Scene {
        Window("PlasmaCutCam", id: "main") {
            ContentView(model: model)
                .frame(minWidth: 1000, minHeight: 640)
                .onAppear { delegate.model = model }
        }
        .defaultSize(width: 1400, height: 900)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Job") { model.newProject() }.keyboardShortcut("n")
                Button("Open…") { model.openProject() }.keyboardShortcut("o")
                Divider()
                Button("Import DXF / SVG…") { model.importDrawingPanel() }.keyboardShortcut("i")
            }
            CommandGroup(replacing: .saveItem) {
                Button("Save") { model.save() }.keyboardShortcut("s")
                Button("Save As…") { model.save(as: true) }.keyboardShortcut("s", modifiers: [.command, .shift])
                Divider()
                Button("Post G-code…") { model.exportGCode() }.keyboardShortcut("e")
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") { model.undo() }.keyboardShortcut("z").disabled(!model.canUndo)
                Button("Redo") { model.redo() }.keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!model.canRedo)
            }
            CommandMenu("Part") {
                Button("Nest All Parts") { model.nest() }.keyboardShortcut("k")
                Divider()
                Button("Rotate 90° CCW") { model.rotateSelection(by: 90) }.disabled(model.selection.isEmpty)
                Button("Rotate 90° CW") { model.rotateSelection(by: -90) }.disabled(model.selection.isEmpty)
                Button("Duplicate") { model.duplicateSelection() }.keyboardShortcut("d").disabled(model.selection.isEmpty)
                Button("Select All Parts") { model.selection = Set(model.project.placements.map { $0.id }) }
                    .keyboardShortcut("a", modifiers: [.command, .shift])
            }
            CommandMenu("View") {
                Button("Zoom to Fit") { model.fitRequest += 1 }.keyboardShortcut("0")
                Toggle("Show Rapids", isOn: $model.showRapids)
                Toggle("Show Lead-ins", isOn: $model.showLeads)
                Toggle("Show G-code", isOn: $model.showGCode).keyboardShortcut("g", modifiers: [.command, .option])
                Divider()
                Button(model.simPlaying ? "Pause Simulation" : "Play Simulation") { model.simToggle() }
                    .keyboardShortcut("p", modifiers: [.command, .option])
                Button("Stop Simulation") { model.simStop() }
            }
        }
    }
}

/// Developer aid: PCC_SNAPSHOT=/path/prefix PCC_OPEN=file.dxf makes the app open a file, then write
/// PNG snapshots of its window for each sidebar tab and quit. Not used in normal operation.
enum DebugSnapshot {
    static func scheduleIfRequested(_ delegate: AppDelegate) {
        let env = ProcessInfo.processInfo.environment
        guard let prefix = env["PCC_SNAPSHOT"] else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            guard let model = delegate.model else { return }
            if let f = env["PCC_OPEN"] {
                for p in f.split(separator: ",") { model.open(url: URL(fileURLWithPath: String(p))) }
            }
            if env["PCC_SIM"] != nil { model.simActive = true; model.simTime = model.timeline.total * 0.45 }
            if env["PCC_GCODE"] != nil { model.showGCode = true }
            var tabs = SidebarTab.allCases
            if let t = env["PCC_TABS"] { tabs = t.split(separator: ",").compactMap { SidebarTab(rawValue: String($0)) } }
            func shot(_ i: Int) {
                guard i < tabs.count else { model.isDirty = false; NSApp.terminate(nil); return }
                model.tab = tabs[i]
                if tabs[i] == .operations { model.selectedOperation = model.project.operations.last?.id }
                if env["PCC_SIM"] != nil { model.simActive = true; model.simTime = model.timeline.total * 0.45 }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    if env["PCC_SIM"] != nil { model.simActive = true; model.simTime = model.timeline.total * 0.45 }
                    if let v = NSApp.windows.first(where: { $0.isVisible })?.contentView,
                       let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                        v.cacheDisplay(in: v.bounds, to: rep)
                        try? rep.representation(using: .png, properties: [:])?
                            .write(to: URL(fileURLWithPath: "\(prefix)-\(tabs[i].rawValue).png"))
                    }
                    shot(i + 1)
                }
            }
            func snap(_ name: String) {
                if let v = NSApp.windows.first(where: { $0.isVisible })?.contentView,
                   let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                    v.cacheDisplay(in: v.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?
                        .write(to: URL(fileURLWithPath: "\(prefix)-\(name).png"))
                }
            }
            // PCC_NEST=1 runs the nester first (PCC_NEST=overlay also captures the progress overlay).
            if let n = env["PCC_NEST"] {
                model.nest()
                func waitForNest(_ t: Int) {
                    if model.nestProgress == nil || t > 600 { shot(0); return }
                    if n == "overlay" && t == 3 { snap("nesting") }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { waitForNest(t + 1) }
                }
                waitForNest(0)
            } else {
                shot(0)
            }
        }
    }
}
