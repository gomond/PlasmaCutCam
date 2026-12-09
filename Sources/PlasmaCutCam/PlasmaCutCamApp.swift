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
                Toggle("Edit Lead-ins", isOn: $model.editLeads).keyboardShortcut("l")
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
            // PCC_LEADDEMO=1: lead-in editing mode, the first outer lead-in slid to the top edge and the
            // first hole given a free pierce point (same calls the canvas mouse handlers make).
            if env["PCC_LEADDEMO"] != nil {
                model.editLeads = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    if let c = model.toolpath.cuts.first(where: { !$0.isHole && $0.kind == .cut }),
                       let hit = model.pierceHit(c.pierce, tolerance: 0.5),
                       let pl = model.project.placements.first(where: { $0.id == hit.target.placementID }),
                       let d = model.project.drawing(pl.drawingID) {
                        let bb = pl.placedBounds(for: d.bounds)
                        model.moveLeadStart(hit.target, to: Vec2(bb.center.x + bb.width * 0.3, bb.maxY + 3))
                    }
                    if let h = model.toolpath.cuts.first(where: { $0.isHole && $0.leadInSegments > 0 }),
                       let hit = model.pierceHit(h.pierce, tolerance: 0.5) {
                        model.pinLeadStart(hit.target, at: h.contourStart)
                        model.moveLeadPierce(hit.target, to: h.contourStart + (h.pierce - h.contourStart) * 2.5)
                    }
                }
            }
            // PCC_DRAGTEST=1: drags pierce points with synthetic mouse events sent through the window
            // (normal mode: slide the first hole's lead-in; ⌥-drag the outline's pierce point).
            if env["PCC_DRAGTEST"] != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { DragTest.run(model) }
            }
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
            } else if env["PCC_DRAGTEST"] != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { shot(0) }
            } else {
                shot(0)
            }
        }
    }
}

/// Synthetic mouse drags for DebugSnapshot (PCC_DRAGTEST).
enum DragTest {
    static func canvas(in v: NSView) -> CanvasNSView? {
        if let c = v as? CanvasNSView { return c }
        for s in v.subviews { if let c = canvas(in: s) { return c } }
        return nil
    }

    static func run(_ model: AppModel) {
        guard let win = NSApp.windows.first(where: { $0.isVisible }), let root = win.contentView,
              let cv = canvas(in: root) else { FileHandle.standardError.write("dragtest: no canvas\n".data(using: .utf8)!); return }
        func wp(_ mm: Vec2) -> NSPoint {
            cv.convert(NSPoint(x: mm.x * cv.scale + cv.offset.x, y: mm.y * cv.scale + cv.offset.y), to: nil)
        }
        func send(_ type: NSEvent.EventType, _ mm: Vec2, _ flags: NSEvent.ModifierFlags = []) {
            if let e = NSEvent.mouseEvent(with: type, location: wp(mm), modifierFlags: flags,
                                          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber,
                                          context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) {
                win.sendEvent(e)
            }
        }
        func log(_ s: String) { FileHandle.standardError.write("dragtest: \(s)\n".data(using: .utf8)!) }
        func fmt(_ v: Vec2) -> String { String(format: "(%.1f, %.1f)", v.x, v.y) }
        func body(_ c: CutPath) -> Polyline {
            let segs = c.path.segments
            return Polyline(segments: Array(segs[c.leadInSegments..<(segs.count - c.leadOutSegments)]), closed: false)
        }
        // 1. slide the first hole's lead-in 120° around the hole (no modifier, Edit Leads off)
        if let h = model.toolpath.cuts.first(where: { $0.isHole && $0.leadInSegments > 0 }) {
            let c = body(h).bounds.center, r = h.contourStart - c
            log("hole pierce before \(fmt(h.pierce)) start \(fmt(h.contourStart))")
            send(.leftMouseDown, h.pierce)
            for k in 1...12 {
                let a = Double(k) / 12 * 2 * Double.pi / 3
                send(.leftMouseDragged, c + Vec2(r.x * cos(a) - r.y * sin(a), r.x * sin(a) + r.y * cos(a)))
            }
            send(.leftMouseUp, c + Vec2(r.x * cos(2 * Double.pi / 3) - r.y * sin(2 * Double.pi / 3),
                                        r.x * sin(2 * Double.pi / 3) + r.y * cos(2 * Double.pi / 3)))
        }
        // 2. ⌥-drag the outline's pierce point 15 mm further out
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            if let o = model.toolpath.cuts.first(where: { !$0.isHole && $0.kind == .cut && $0.leadInSegments > 0 }) {
                log("outline pierce before \(fmt(o.pierce)) start \(fmt(o.contourStart))")
                let dir = (o.pierce - o.contourStart).normalized
                let to = o.pierce + dir * 15
                send(.leftMouseDown, o.pierce, .option)
                for k in 1...6 { send(.leftMouseDragged, o.pierce + (to - o.pierce) * (Double(k) / 6), .option) }
                send(.leftMouseUp, to, .option)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                for c in model.toolpath.cuts where c.leadInSegments > 0 {
                    log("after: \(c.isHole ? "hole" : "outline") pierce \(fmt(c.pierce)) start \(fmt(c.contourStart)) edited \(c.leadEdited) problem \(c.leadProblem)")
                }
                log("placement \(fmt(model.project.placements[0].position)) edits \(model.project.drawings[0].leadEdits.count) undo \(model.canUndo)")
                // 3. Edit Leads mode: click the top of the outline to start its cut there
                model.editLeads = true
                let pl = model.project.placements[0]
                if let d = model.project.drawing(pl.drawingID) {
                    let bb = pl.placedBounds(for: d.bounds)
                    let top = Vec2(bb.center.x + 30, bb.maxY)
                    let onOutline = model.toolpath.cuts.first { !$0.isHole }.map { body($0).closestLocation(to: top).point } ?? top
                    log("edit mode: clicking outline at \(fmt(onOutline))")
                    send(.leftMouseDown, onOutline)
                    send(.leftMouseUp, onOutline)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                        for c in model.toolpath.cuts where !c.isHole && c.leadInSegments > 0 {
                            log("after click: outline start \(fmt(c.contourStart)) pierce \(fmt(c.pierce))")
                        }
                    }
                }
            }
        }
    }
}
