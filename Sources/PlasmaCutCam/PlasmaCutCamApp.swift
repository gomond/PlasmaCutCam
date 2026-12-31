import SwiftUI
import AppKit
import CAMCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: AppModel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        DebugSnapshot.scheduleIfRequested(self)
        SplashController.shared.showAtLaunchIfWanted()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else { return .terminateNow }
        return model.confirmDiscard() ? .terminateNow : .terminateCancel
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for u in urls { model?.openAsked(url: u) }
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
            // Menu contents live in small views: SwiftUI only refreshes menu items (enabled state,
            // checkmarks, Open Recent) when they are inside a View that reads the model.
            CommandGroup(replacing: .appInfo) {
                Button("About PlasmaCutCam") { SplashController.shared.show() }
            }
            CommandGroup(replacing: .newItem) { FileMenuItems(model: model) }
            CommandGroup(replacing: .saveItem) {
                Button("Save") { model.save() }.keyboardShortcut("s")
                Button("Save As…") { model.save(as: true) }.keyboardShortcut("s", modifiers: [.command, .shift])
                Divider()
                Button("Post G-code…") { model.exportGCode() }.keyboardShortcut("e")
                Button("Send to MASSO…") { model.sendToMasso() }.keyboardShortcut("e", modifiers: [.command, .option])
            }
            CommandGroup(replacing: .undoRedo) { UndoMenuItems(model: model) }
            CommandMenu("Part") { PartMenuItems(model: model) }
            CommandMenu("View") { ViewMenuItems(model: model) }
            CommandGroup(replacing: .help) { HelpMenuItems() }
        }

        Window("PlasmaCutCam Help", id: "help") {
            HelpView()
        }
        .defaultSize(width: 1040, height: 760)
        .commandsRemoved()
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
            // PCC_HELPTEST=1: drives the Help menu, links, search and back, logs what happened, then quits.
            if env["PCC_HELPTEST"] != nil { HelpTest.run(prefix: prefix); return }
            // PCC_QTY=a,b,…: quantity for each drawing, in order (for nesting screenshots).
            if let q = env["PCC_QTY"] {
                for (i, n) in q.split(separator: ",").compactMap({ Int($0) }).enumerated() where i < model.project.drawings.count {
                    model.project.drawings[i].quantity = n
                }
            }
            // PCC_EDIT=1: opens the first part in the drawing editor (for help screenshots).
            if env["PCC_EDIT"] != nil, let pl = model.project.placements.first { model.beginEditing(pl.drawingID) }
            // PCC_EDITCIRCLE=1: with PCC_EDIT, selects the first circle; PCC_EDITRESIZE=<mm> then resizes it.
            if env["PCC_EDITCIRCLE"] != nil, let c = model.sketch.circles().first {
                model.sketchSelection = Set(c.items)
                if let d = env["PCC_EDITRESIZE"].flatMap(Double.init) { model.sketchResizeCircles(diameter: d) }
            }
            if env["PCC_SIM"] != nil { model.simActive = true; model.simTime = model.timeline.total * 0.45 }
            if env["PCC_GCODE"] != nil { model.showGCode = true }
            // PCC_DARK=1: dark mode, to check colours.
            if env["PCC_DARK"] != nil { NSApp.appearance = NSAppearance(named: .darkAqua) }
            // PCC_POSTTO=<file.nc>: post the job there as Post G-code does, without the save dialog.
            if let path = env["PCC_POSTTO"] {
                model.toolpath = ToolpathGenerator.generate(model.project)   // don't wait for the background one
                model.writeGCode(to: URL(fileURLWithPath: path))
            }
            if env["PCC_DIMS"] != nil { model.showDimensions = true }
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
            // PCC_MENUDUMP=1 logs File ▸ Open Recent; PCC_MENUPICK=<title> also picks that item.
            if env["PCC_MENUDUMP"] != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + (Double(env["PCC_MENUDELAY"] ?? "0.5") ?? 0.5)) {
                    func log(_ s: String) { FileHandle.standardError.write("menu: \(s)\n".data(using: .utf8)!) }
                    guard let file = NSApp.mainMenu?.items.first(where: { $0.title == "File" })?.submenu,
                          let recent = file.items.first(where: { $0.title == "Open Recent" })?.submenu else {
                        log("no Open Recent menu"); return
                    }
                    log("app active: \(NSApp.isActive), File delegate: \(String(describing: file.delegate.map { Swift.type(of: $0) })), Recent delegate: \(String(describing: recent.delegate.map { Swift.type(of: $0) }))")
                    // what AppKit does when the user opens the menus
                    let edit = NSApp.mainMenu?.items.first(where: { $0.title == "Edit" })?.submenu
                    for m in [file, recent] + (edit.map { [$0] } ?? []) {
                        m.delegate?.menuNeedsUpdate?(m)
                        m.delegate?.menuWillOpen?(m)
                        m.update()
                    }
                    if let undo = NSApp.mainMenu?.items.first(where: { $0.title == "Edit" })?.submenu?.items.first(where: { $0.title == "Undo" }) {
                        log("Undo enabled: \(undo.isEnabled), model.canUndo: \(model.canUndo), recentFiles: \(model.recentFiles.count)")
                    }
                    for item in recent.items {
                        log(item.isSeparatorItem ? "----" : "\(item.title)\(item.isEnabled ? "" : " [disabled]")")
                    }
                    if let pick = env["PCC_MENUPICK"], let i = recent.items.firstIndex(where: { $0.title == pick }) {
                        recent.performActionForItem(at: i)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                            log("picked \(pick): job \(model.fileURL?.lastPathComponent ?? "none"), \(model.project.placements.count) parts, dirty \(model.isDirty)")
                        }
                    }
                }
            }
            // PCC_SKETCHTEST=1: opens the drawing editor by double-clicking the first part and edits it
            // with synthetic mouse and key events (see SketchTest).
            // PCC_JOINUI=1: presses the real Join button in the editor's sidebar (see SketchTest.joinUI).
            if env["PCC_JOINUI"] != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { SketchTest.joinUI(model, snapshot: prefix) }
            }
            // PCC_SKETCHJOIN=<gap mm>: opens the first part in the drawing editor and presses Join.
            if let g = env["PCC_SKETCHJOIN"].flatMap(Double.init) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { SketchTest.join(model, gap: g, snapshot: prefix) }
            }
            if env["PCC_SKETCHTEST"] != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { SketchTest.run(model, snapshot: prefix) }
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
            } else if env["PCC_SKETCHTEST"] != nil || env["PCC_SKETCHJOIN"] != nil || env["PCC_JOINUI"] != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 11) { shot(0) }
            } else if env["PCC_DRAGTEST"] != nil || env["PCC_MENUDUMP"] != nil {
                let wait = 2.0 + (Double(env["PCC_MENUDELAY"] ?? "1") ?? 1)
                DispatchQueue.main.asyncAfter(deadline: .now() + wait) { shot(0) }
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

// MARK: - Menu contents

struct FileMenuItems: View {
    let model: AppModel

    var body: some View {
        Button("New Job") { model.newProject() }.keyboardShortcut("n")
        Button("Open…") { model.openProject() }.keyboardShortcut("o")
        OpenRecentMenu(model: model)
        Divider()
        Button("Import Drawing…") { model.importDrawingPanel() }.keyboardShortcut("i")
    }
}

struct OpenRecentMenu: View {
    let model: AppModel

    var body: some View {
        Menu("Open Recent") {
            let jobs = model.recentJobs, drawings = model.recentDrawings
            ForEach(Array(zip(jobs, RecentFiles.titles(jobs))), id: \.0) { url, title in
                Button(title) { model.openAsked(url: url) }
            }
            if !drawings.isEmpty {
                if !jobs.isEmpty { Divider() }
                Text("Drawings \u{2014} imported into the current job")
                ForEach(Array(zip(drawings, RecentFiles.titles(drawings))), id: \.0) { url, title in
                    Button(title) { model.openAsked(url: url) }
                }
            }
            if !model.recentFiles.isEmpty { Divider() }
            Button("Clear Menu") { model.clearRecentFiles() }.disabled(model.recentFiles.isEmpty)
        }
    }
}

struct UndoMenuItems: View {
    let model: AppModel

    var body: some View {
        Button("Undo") { model.undo() }.keyboardShortcut("z").disabled(!model.canUndo)
        Button("Redo") { model.redo() }.keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!model.canRedo)
    }
}

struct PartMenuItems: View {
    let model: AppModel

    var body: some View {
        Button("Nest All Parts") { model.nest() }.keyboardShortcut("k").disabled(model.editingDrawingID != nil)
        Divider()
        if model.editingDrawingID != nil {
            Button("Finish Editing Drawing") { model.endEditing() }.keyboardShortcut("e", modifiers: [.command, .shift])
        } else {
            Button("Edit Drawing") { model.editSelectedDrawing() }.keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(model.drawingToEdit == nil)
        }
        Divider()
        Group {
            Button("Rotate 90° CCW") { model.rotateSelection(by: 90) }.disabled(model.selection.isEmpty)
            Button("Rotate 90° CW") { model.rotateSelection(by: -90) }.disabled(model.selection.isEmpty)
            Button("Duplicate") { model.duplicateSelection() }.keyboardShortcut("d").disabled(model.selection.isEmpty)
            Button("Select All Parts") { model.selection = Set(model.project.placements.map { $0.id }) }
                .keyboardShortcut("a", modifiers: [.command, .shift])
        }
        .disabled(model.editingDrawingID != nil)
    }
}

struct ViewMenuItems: View {
    @Bindable var model: AppModel

    var body: some View {
        Button("Zoom to Fit") {
            if model.editingDrawingID != nil { model.sketchFitRequest += 1 } else { model.fitRequest += 1 }
        }.keyboardShortcut("0")
        Toggle("Show Rapids", isOn: $model.showRapids)
        Toggle("Show Lead-ins", isOn: $model.showLeads)
        Toggle("Show Dimensions", isOn: $model.showDimensions).keyboardShortcut("d", modifiers: [.command, .option])
        Toggle("Edit Lead-ins", isOn: $model.editLeads).keyboardShortcut("l").disabled(model.editingDrawingID != nil)
        Toggle("Show G-code", isOn: $model.showGCode).keyboardShortcut("g", modifiers: [.command, .option])
        Divider()
        Group {
            Button(model.simPlaying ? "Pause Simulation" : "Play Simulation") { model.simToggle() }
                .keyboardShortcut("p", modifiers: [.command, .option])
            Button("Stop Simulation") { model.simStop() }
        }
        .disabled(model.editingDrawingID != nil)
    }
}

/// Drawing-editor test for DebugSnapshot (PCC_SKETCHTEST): real events through the window.
enum SketchTest {
    static func find<T: NSView>(_ type: T.Type, in v: NSView) -> T? {
        if let c = v as? T { return c }
        for s in v.subviews { if let c = find(type, in: s) { return c } }
        return nil
    }

    static func log(_ s: String) { FileHandle.standardError.write("sketchtest: \(s)\n".data(using: .utf8)!) }

    static func snap(_ v: NSView, _ path: String) {
        v.display()
        if let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
    }

    static func all<T: NSView>(_ type: T.Type, in v: NSView) -> [T] {
        (v as? T).map { [$0] } ?? [] + v.subviews.flatMap { all(type, in: $0) }
    }

    /// Accessibility element (role button) whose title or label is `title`, searched from `root`.
    static func axButton(_ title: String, in root: Any, depth: Int = 0) -> NSObject? {
        guard depth < 60, let el = root as? NSObject else { return nil }
        let role = el.accessibilityAttributeValue(.role) as? String
        let names = [NSAccessibility.Attribute.title, .description].compactMap { el.accessibilityAttributeValue($0) as? String }
        if role == NSAccessibility.Role.button.rawValue && names.contains(title) { return el }
        for k in (el.accessibilityAttributeValue(.children) as? [Any]) ?? [] {
            if let f = axButton(title, in: k, depth: depth + 1) { return f }
        }
        return nil
    }

    /// The editable number field showing `value` (the first one, top to bottom).
    static func field(showing value: String, in win: NSWindow) -> NSTextField? {
        all(NSTextField.self, in: win.contentView!).first { $0.isEditable && $0.stringValue == value }
    }

    /// Clicks the button in the same sidebar row as `field` (SwiftUI draws button labels itself, so
    /// the buttons have no titles to look for).
    @discardableResult
    static func pressButton(nextTo field: NSTextField, in win: NSWindow) -> String {
        let f = field.convert(field.bounds, to: nil)
        let row = all(NSButton.self, in: win.contentView!).filter {
            let r = $0.convert($0.bounds, to: nil)
            return abs(r.midY - f.midY) < 30 && r.minX > f.maxX
        }
        guard let b = row.min(by: { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }) else { return "no button in the field's row" }
        b.performClick(nil)
        return "clicked \(Swift.type(of: b))"
    }

    static func joinUI(_ model: AppModel, snapshot prefix: String) {
        guard let d = model.project.drawings.first else { log("no drawing"); return }
        model.beginEditing(d.id)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            guard let win = NSApp.windows.first(where: { $0.isVisible }) else { return }
            // 1. nothing selected, default 0.5 mm limit
            guard let gapField = field(showing: "0.5", in: win) else { log("gap field not found"); return }
            log("1. press Join (\(pressButton(nextTo: gapField, in: win)))")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                log("   note = \(model.sketchCleanupNote ?? "nil")")
                snap(win.contentView!, "\(prefix)-joinui-1.png")
                // 2. type 15 in "Join gaps up to" without pressing Return, then press Join
                win.makeFirstResponder(gapField)
                if let editor = win.firstResponder as? NSTextView { editor.selectAll(nil); editor.insertText("15", replacementRange: editor.selectedRange()) }
                log("2. typed 15 without Return (field shows \(gapField.stringValue)); press Join (\(pressButton(nextTo: gapField, in: win)))")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    log("   note = \(model.sketchCleanupNote ?? "nil"); canvas has the keyboard again: \(win.firstResponder is SketchNSView)")
                    model.undo()
                    // 3. select one bolt hole's centre-line cross and press Join Selected (limit still 15)
                    let crossIdx = model.sketch.items.indices.filter { i in
                        let it = model.sketch.items[i]
                        return !it.seg.isArc && it.seg.length > 15 && it.seg.length < 25 && it.seg.bounds.minX < 30 && it.seg.bounds.minY < 30
                    }
                    model.sketchSelection = Set(crossIdx)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        guard let f15 = field(showing: "15", in: win) else { log("15 field not found"); return }
                        model.sketchSelection = Set(crossIdx)
                        log("3. selected \(crossIdx.count) lines; press Join Selected (\(pressButton(nextTo: f15, in: win)))")
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                            log("   note = \(model.sketchCleanupNote ?? "nil")")
                            snap(win.contentView!, "\(prefix)-joinui-3.png")
                        }
                    }
                }
            }
        }
    }

    static func join(_ model: AppModel, gap: Double, snapshot prefix: String) {
        guard let d = model.project.drawings.first else { log("no drawing"); return }
        model.beginEditing(d.id)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            guard let win = NSApp.windows.first(where: { $0.isVisible }), let root = win.contentView,
                  let sk = find(SketchNSView.self, in: root) else { log("no editor canvas"); return }
            log("before: open ends \(model.sketch.openEnds().count), open contours \(model.editingDrawing!.openContourCount)")
            snap(sk, "\(prefix)-join-before.png")
            model.sketchJoinGaps(maxGap: gap)
            log("join \(gap): \(model.sketchCleanupNote ?? "")")
            log("after: open ends \(model.sketch.openEnds().count), open contours \(model.editingDrawing!.openContourCount)")
            snap(sk, "\(prefix)-join-after.png")
            model.undo()
            log("after undo: open ends \(model.sketch.openEnds().count)")
        }
    }

    static func run(_ model: AppModel, snapshot prefix: String) {
        guard let win = NSApp.windows.first(where: { $0.isVisible }), let root = win.contentView,
              let sheet = find(CanvasNSView.self, in: root), let pl = model.project.placements.first,
              let d0 = model.project.drawing(pl.drawingID) else { log("no sheet canvas or part"); return }
        // A window in the background (the test runs while another app is in front) only uses a click to come
        // forward, and a background app can't bring itself forward, so deliver events the way a key window
        // does: mouse-down to the view under the pointer, drags and mouse-up to that same view, keys to the
        // first responder.
        var mouseTarget: NSView?
        func mouse(_ type: NSEvent.EventType, _ wp: NSPoint, clicks: Int = 1, _ flags: NSEvent.ModifierFlags = []) {
            guard let e = NSEvent.mouseEvent(with: type, location: wp, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: clicks,
                                             pressure: type == .leftMouseUp ? 0 : 1) else { return }
            switch type {
            case .leftMouseDown:
                mouseTarget = root.hitTest(root.superview?.convert(wp, from: nil) ?? wp)
                mouseTarget?.mouseDown(with: e)
            case .leftMouseDragged: mouseTarget?.mouseDragged(with: e)
            case .leftMouseUp: mouseTarget?.mouseUp(with: e); mouseTarget = nil
            default: win.sendEvent(e)
            }
        }
        func key(_ chars: String, _ code: UInt16 = 0) {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                guard let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: win.windowNumber, context: nil, characters: chars,
                                               charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) else { continue }
                if type == .keyDown { win.firstResponder?.keyDown(with: e) } else { win.firstResponder?.keyUp(with: e) }
            }
        }
        func type(_ text: String) { for ch in text { key(String(ch)) } }
        func fmt(_ v: Vec2) -> String { String(format: "(%.2f, %.2f)", v.x, v.y) }
        func sheetPoint(_ local: Vec2) -> Vec2 {
            let p = model.project.placements[0]
            return p.transform(for: model.project.drawing(p.drawingID)!.bounds).apply(local)
        }

        // 1. double-click the part on the sheet
        let bb = pl.placedBounds(for: d0.bounds)
        let at = sheet.convert(NSPoint(x: bb.center.x * sheet.scale + sheet.offset.x, y: bb.center.y * sheet.scale + sheet.offset.y), to: nil)
        log("app active \(NSApp.isActive), key window \(win.isKeyWindow), first responder \(String(describing: win.firstResponder.map { Swift.type(of: $0) })), hit view \(String(describing: root.hitTest(root.convert(at, from: nil)).map { Swift.type(of: $0) }))")
        mouse(.leftMouseDown, at); mouse(.leftMouseUp, at)
        log("after first click: selection \(model.selection.count), editing \(model.editingDrawingID != nil)")
        mouse(.leftMouseDown, at, clicks: 2); mouse(.leftMouseUp, at, clicks: 2)
        let holeBefore = sheetPoint(Vec2(120, 60))
        log("editing: \(model.editingDrawingID != nil), items \(model.sketch.items.count), open ends \(model.sketch.openEnds().count)")

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            guard let sk = find(SketchNSView.self, in: root) else { log("no editor canvas"); return }
            func wp(_ mm: Vec2) -> NSPoint { sk.convert(sk.toView(mm), to: nil) }
            func click(_ mm: Vec2, clicks: Int = 1) {
                mouse(.leftMouseDown, wp(mm), clicks: clicks); mouse(.leftMouseUp, wp(mm), clicks: clicks)
            }
            log("editor: items \(model.sketch.items.count), first responder \(String(describing: win.firstResponder.map { Swift.type(of: $0) })), view scale \(sk.scale), bottom-edge point in window \(wp(Vec2(100, 0))), hit view \(String(describing: root.hitTest(root.convert(wp(Vec2(100, 0)), from: nil)).map { Swift.type(of: $0) }))")
            // 2. pick an edge, then the whole outline
            click(Vec2(100, 0))
            log("click bottom edge: \(model.sketchSelection.count) selected")
            click(Vec2(100, 0), clicks: 2)
            log("double-click: \(model.sketchSelection.count) selected (whole outline)")
            key("\u{1b}", 53)
            // 3. circle: C, click the centre, type the radius
            key("c")
            click(Vec2(40, 20))
            type("8"); key("\r", 36)
            log("tool \(model.sketchTool.rawValue): contours \(model.editingDrawing?.contours.count ?? -1), holes \(model.editingDrawing?.contours.filter { $0.polyline.isCircle }.count ?? -1)")
            // 4. rectangle off to the left (inside the view): R, click, type @w,20 — the drawing's origin moves
            let w = Double(Int(-sk.toMM(NSPoint(x: 0, y: 0)).x - 4))
            key("r")
            click(Vec2(-w, 10))
            type("@\(Int(w)),20"); key("\r", 36)
            let d = model.editingDrawing!
            log("after \(Int(w)) mm rectangle: contours \(d.contours.count), size \(fmt(Vec2(d.bounds.width, d.bounds.height))), shift \(fmt(model.sketchLastShift))")
            log("big hole on the sheet before \(fmt(holeBefore)), after \(fmt(sheetPoint(Vec2(120 + w, 60))))")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                // 5. window (left to right) around the rectangle, now at x 0…w, then delete
                key("v")
                let a = wp(Vec2(-1, 8)), b = wp(Vec2(w + 0.5, 32))
                mouse(.leftMouseDown, a)
                for k in 1...5 { mouse(.leftMouseDragged, NSPoint(x: a.x + (b.x - a.x) * CGFloat(k) / 5, y: a.y + (b.y - a.y) * CGFloat(k) / 5)) }
                mouse(.leftMouseUp, b)
                log("window: \(model.sketchSelection.count) selected")
                key("\u{7f}", 51)
                let d2 = model.editingDrawing!
                log("after delete: contours \(d2.contours.count), size \(fmt(Vec2(d2.bounds.width, d2.bounds.height))); big hole on sheet \(fmt(sheetPoint(Vec2(120, 60))))")
                model.undo()
                log("after undo: contours \(model.editingDrawing!.contours.count), sketch items \(model.sketch.items.count)")
                // 6. drag the rectangle 10 mm further left by the middle of its left edge
                guard let rect = model.sketch.components().map(Set.init).first(where: {
                    let b = model.sketch.bounds(of: $0); return abs(b.width - w) < 0.01 && abs(b.height - 20) < 0.01 }) else {
                    log("rectangle not found"); return }
                model.sketchSelection = rect
                let rb = model.sketch.bounds(of: rect)
                let grab = Vec2(rb.minX, rb.minY + 10), drop = grab - Vec2(10, 0)
                mouse(.leftMouseDown, wp(grab))
                for k in 1...6 { let q = grab + (drop - grab) * (Double(k) / 6); mouse(.leftMouseDragged, wp(q)) }
                mouse(.leftMouseUp, wp(drop))
                let d3 = model.editingDrawing!
                log("after drag: size \(fmt(Vec2(d3.bounds.width, d3.bounds.height))) (expect \(Int(250 + w)) × 120), big hole on sheet \(fmt(sheetPoint(Vec2(130 + w, 60))))")
                // 7. trim the rectangle's top edge (nothing crosses it, so the whole edge goes), then join the gap
                let rb2 = model.sketch.bounds(of: model.sketchSelection)
                key("t")
                click(Vec2(rb2.center.x, rb2.maxY))
                log("after trim: open ends \(model.sketch.openEnds().count), contours \(model.editingDrawing!.contours.count)")
                model.sketchSelection = Set(model.sketch.connected(to: model.sketch.hit(Vec2(rb2.minX, rb2.center.y), tolerance: 0.5) ?? 0))
                sk.display()
                if let rep = sk.bitmapImageRepForCachingDisplay(in: sk.bounds) {
                    sk.cacheDisplay(in: sk.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(prefix)-trim.png"))
                }
                model.sketchJoinGaps(maxGap: 0.5)
                log("join 0.5: \(model.sketchCleanupNote ?? "")")
                model.sketchJoinGaps(maxGap: w + 1)
                log("join \(Int(w + 1)): \(model.sketchCleanupNote ?? ""), open ends \(model.sketch.openEnds().count)")
                key("v")
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    if let v = win.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                        v.cacheDisplay(in: v.bounds, to: rep)
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(prefix)-editor.png"))
                    }
                    log("cuts in toolpath: \(model.toolpath.cuts.count), warnings: \(model.toolpath.warnings)")
                    model.endEditing()
                    log("done: editing \(model.editingDrawingID != nil)")
                }
            }
        }
    }
}

/// Developer aid for PCC_HELPTEST: exercises the Help menu and window the way a user would.
enum HelpTest {
    static func log(_ s: String) { FileHandle.standardError.write("helptest: \(s)\n".data(using: .utf8)!) }

    static var helpMenu: NSMenu? { NSApp.mainMenu?.items.first { $0.title == "Help" }?.submenu }

    /// Chooses a Help menu item by title, through the menu itself.
    static func pick(_ title: String) {
        guard let m = helpMenu, let i = m.items.firstIndex(where: { $0.title == title }) else { log("FAIL no Help item '\(title)'"); return }
        m.performActionForItem(at: i)
    }

    static var helpWindow: NSWindow? { NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.contains("help") == true } }

    static func snapWindow(_ path: String) {
        guard let v = helpWindow?.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { log("FAIL no help window to snap"); return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    static func snapPage(_ path: String, then: @escaping () -> Void) {
        guard let web = HelpCenter.shared.webView else { log("FAIL no web view"); then(); return }
        web.takeSnapshot(with: nil) { img, _ in
            if let img, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
            then()
        }
    }

    static func after(_ s: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: f) }

    static func run(prefix: String) {
        let c = HelpCenter.shared
        let items = helpMenu?.items.map { $0.isSeparatorItem ? "—" : $0.title + ($0.keyEquivalent.isEmpty ? "" : " [\($0.keyEquivalentModifierMask.contains(.command) ? "cmd+" : "")\($0.keyEquivalent)]") } ?? []
        log("help menu: \(items.joined(separator: " | "))")
        log("help folder: \(HelpCenter.folder?.path ?? "MISSING")")
        pick("PlasmaCutCam Help")
        after(2.5) {
            log("window open: \(helpWindow != nil) title='\(helpWindow?.title ?? "")' page=\(c.page) url=\(c.webView?.url?.lastPathComponent ?? "nil")")
            snapWindow("\(prefix)-help-window.png")
            snapPage("\(prefix)-help-index.png") {
                // follow a link inside the page
                c.webView?.evaluateJavaScript("document.querySelector('a[href=\"drawing-editor.html\"]').click()") { _, err in
                    if let err { log("FAIL js click: \(err)") }
                }
                after(1.5) {
                    log("after link click: page=\(c.page) url=\(c.webView?.url?.lastPathComponent ?? "nil") canGoBack=\(c.canGoBack)")
                    snapPage("\(prefix)-help-editor.png") {
                        pick("Keyboard Shortcuts")
                        after(1.5) {
                            log("after menu pick: page=\(c.page) url=\(c.webView?.url?.lastPathComponent ?? "nil")")
                            c.query = "kerf"
                            after(1.0) {
                                log("search 'kerf': \(c.matches.map(\.file).joined(separator: ", "))")
                                snapWindow("\(prefix)-help-search.png")
                                c.query = "g200 touch"
                                log("search 'g200 touch': \(c.matches.map(\.file).joined(separator: ", "))")
                                c.query = "zzqx"
                                log("search 'zzqx': \(c.matches.count) matches")
                                c.query = ""
                                c.webView?.goBack()
                                after(1.5) {
                                    log("after back: page=\(c.page) canGoForward=\(c.canGoForward)")
                                    checkAll(HelpTopic.all) { NSApp.terminate(nil) }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// Loads every page and reports its title and any image that failed to load.
    static func checkAll(_ topics: [HelpTopic], done: @escaping () -> Void) {
        guard let t = topics.first else { done(); return }
        let c = HelpCenter.shared
        c.page = t.file
        after(1.0) {
            let js = "[document.title, [...document.images].filter(i => !i.complete || i.naturalWidth == 0).map(i => i.getAttribute('src')).join(',')]"
            c.webView?.evaluateJavaScript(js) { r, err in
                let a = r as? [Any]
                let broken = (a?[1] as? String) ?? "?"
                log("page \(t.file): url=\(c.webView?.url?.lastPathComponent ?? "nil") title='\(a?[0] as? String ?? "?")'\(broken.isEmpty ? "" : " BROKEN IMAGES: \(broken)")\(err.map { " ERR \($0)" } ?? "")")
                checkAll(Array(topics.dropFirst()), done: done)
            }
        }
    }
}
