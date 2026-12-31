import WinSDK
import Foundation
import CAMCore

/// Developer aid, like the Mac's: PCC_SNAPSHOT=C:\path\prefix PCC_OPEN=file.dxf makes the app open a
/// file, drive itself and write PNGs of its window (and a log, prefix.log), then quit. Options:
/// PCC_QTY=a,b  PCC_NEST=1  PCC_SIM=1  PCC_GCODE=1  PCC_DIMS=1  PCC_GCODE_OUT=file.nc  PCC_EDIT=1  PCC_LEADDEMO=1  PCC_TABS=Parts,Job
/// PCC_DRAGTEST=1 (drags on the sheet with mouse messages)  PCC_SKETCHTEST=1 (draws in the editor).
enum DebugSnapshot {
    static var prefix = ""
    static var logLines: [String] = []

    static func log(_ s: String) {
        logLines.append(s)
        try? (logLines.joined(separator: "\n") + "\n").write(toFile: prefix + ".log", atomically: true, encoding: .utf8)
    }

    static func snap(_ win: MainWindow, _ name: String) {
        let path = "\(prefix)-\(name).png"
        RedrawWindow(win.hwnd, nil, nil, UINT(RDW_INVALIDATE | RDW_UPDATENOW | RDW_ALLCHILDREN))
        log("snapshot \(name): \(snapshotWindow(win.hwnd, to: path) ? "ok" : "FAILED")")
    }

    static func quit(_ win: MainWindow) {
        win.model.isDirty = false
        PostMessageW(win.hwnd, UINT(WM_CLOSE), 0, 0)
    }

    static func scheduleIfRequested(_ win: MainWindow) {
        let env = ProcessInfo.processInfo.environment
        guard let p = env["PCC_SNAPSHOT"] else { return }
        prefix = p
        let model = win.model
        UI.after(1.0) {
            log("dpi scale \(DPI.scale), client \(clientSize(win.hwnd))")
            log("help folder: \(Help.folder.map { nativePath($0) } ?? "missing")")
            if let f = env["PCC_OPEN"] {
                for path in f.split(separator: ",") { model.open(url: URL(fileURLWithPath: String(path))) }
            }
            log("opened: \(model.project.drawings.count) drawings, \(model.project.placements.count) placed")
            if let q = env["PCC_QTY"] {
                for (i, n) in q.split(separator: ",").compactMap({ Int($0) }).enumerated() where i < model.project.drawings.count {
                    model.project.drawings[i].quantity = n
                }
            }
            if env["PCC_EDIT"] != nil, let pl = model.project.placements.first { model.beginEditing(pl.drawingID) }
            if env["PCC_GCODE"] != nil { model.showGCode = true }
            if env["PCC_DIMS"] != nil { model.showDimensions = true }
            if env["PCC_LEADDEMO"] != nil { model.editLeads = true }
            var tabs = SidebarTab.allCases
            if let t = env["PCC_TABS"] { tabs = t.split(separator: ",").compactMap { SidebarTab(rawValue: String($0)) } }

            func shoot(_ i: Int) {
                guard i < tabs.count else {
                    log("toolpath: \(model.toolpath.cuts.count) cuts, \(model.stats.pierces) pierces, warnings \(model.toolpath.warnings.count)")
                    if let out = env["PCC_GCODE_OUT"] { try? model.gcode.write(toFile: out, atomically: true, encoding: .utf8) }
                    quit(win); return
                }
                model.tab = tabs[i]
                if tabs[i] == .operations { model.selectedOperation = model.project.operations.last?.id }
                if env["PCC_SIM"] != nil { model.simActive = true; model.simTime = model.timeline.total * 0.45 }
                UI.after(1.0) {
                    snap(win, model.editingDrawingID != nil ? "Editor" : tabs[i].rawValue)
                    shoot(i + 1)
                }
            }

            if env["PCC_NEST"] != nil {
                model.nest()
                var t = 0
                func wait() {
                    t += 1
                    if t == 2 { snap(win, "nesting") }
                    if model.nestProgress == nil || t > 600 { log("nest done: \(model.message ?? "")"); shoot(0); return }
                    UI.after(0.1, wait)
                }
                UI.after(0.1, wait)
            } else if env["PCC_DRAGTEST"] != nil {
                UI.after(1.0) { DragTest.run(win) { shoot(0) } }
            } else if env["PCC_SKETCHTEST"] != nil {
                UI.after(1.0) { SketchTest.run(win) { shoot(0) } }
            } else {
                UI.after(1.0) { shoot(0) }
            }
        }
    }
}

/// Mouse messages sent straight to a canvas window.
private func mouse(_ h: HWND?, _ msg: Int32, _ p: (Int, Int), keys: Int32 = 0) {
    let l = LPARAM((p.0 & 0xFFFF) | ((p.1 & 0xFFFF) << 16))
    _ = SendMessageW(h, UINT(msg), WPARAM(keys), l)
}

private func fmt(_ v: Vec2) -> String { String(format: "(%.1f, %.1f)", v.x, v.y) }

enum DragTest {
    static func run(_ win: MainWindow, done: @escaping () -> Void) {
        let model = win.model, cv = win.sheet!
        let log = DebugSnapshot.log
        func body(_ c: CutPath) -> Polyline {
            let segs = c.path.segments
            return Polyline(segments: Array(segs[c.leadInSegments..<(segs.count - c.leadOutSegments)]), closed: false)
        }
        // 1. drag the first part 50 mm right
        if let pl = model.project.placements.first, let d = model.project.drawing(pl.drawingID) {
            let bb = pl.placedBounds(for: d.bounds)
            // a point on the part's outline region but away from pierce points
            let grab = Vec2(bb.center.x, bb.minY + bb.height * 0.5)
            let start = pl.position
            mouse(cv.hwnd, WM_LBUTTONDOWN, cv.toClient(grab), keys: MK_LBUTTON)
            for k in 1...5 { mouse(cv.hwnd, WM_MOUSEMOVE, cv.toClient(grab + Vec2(10 * Double(k), 0)), keys: MK_LBUTTON) }
            mouse(cv.hwnd, WM_LBUTTONUP, cv.toClient(grab + Vec2(50, 0)))
            let now = model.project.placements[0].position
            log("drag part: \(fmt(start)) -> \(fmt(now)) (moved \(fmt(now - start))), selection \(model.selection.count)")
        }
        UI.after(0.8) {
            // 2. slide the first hole's lead-in 120° around the hole
            if let h = model.toolpath.cuts.first(where: { $0.isHole && $0.leadInSegments > 0 }) {
                let c = body(h).bounds.center, r = h.contourStart - c
                log("hole pierce before \(fmt(h.pierce)) start \(fmt(h.contourStart))")
                mouse(cv.hwnd, WM_LBUTTONDOWN, cv.toClient(h.pierce), keys: MK_LBUTTON)
                for k in 1...12 {
                    let a = Double(k) / 12 * 2 * Double.pi / 3
                    mouse(cv.hwnd, WM_MOUSEMOVE, cv.toClient(c + Vec2(r.x * cos(a) - r.y * sin(a), r.x * sin(a) + r.y * cos(a))), keys: MK_LBUTTON)
                }
                mouse(cv.hwnd, WM_LBUTTONUP, cv.toClient(c))
            } else { log("no hole with a lead-in") }
            UI.after(0.8) {
                for c in model.toolpath.cuts where c.isHole && c.leadInSegments > 0 {
                    log("after: hole pierce \(fmt(c.pierce)) start \(fmt(c.contourStart)) edited \(c.leadEdited)")
                    break
                }
                // 3. zoom with the wheel at the centre and undo the hole edit
                let before = cv.scale
                var sp = POINT(x: LONG(clientSize(cv.hwnd).w / 2), y: LONG(clientSize(cv.hwnd).h / 2))
                ClientToScreen(cv.hwnd, &sp)
                _ = SendMessageW(cv.hwnd, UINT(WM_MOUSEWHEEL), WPARAM(120 << 16), LPARAM((Int(sp.x) & 0xFFFF) | ((Int(sp.y) & 0xFFFF) << 16)))
                log("wheel zoom: scale \(String(format: "%.3f", before)) -> \(String(format: "%.3f", cv.scale))")
                model.undo()
                log("after undo: lead edits \(model.project.drawings.first?.leadEdits.count ?? -1), can undo \(model.canUndo)")
                // 4. keyboard: R rotates the selected part, F fits
                _ = cv.hwnd.map { SetFocus($0) }
                _ = SendMessageW(cv.hwnd, UINT(WM_KEYDOWN), WPARAM(0x52), 0)
                log("after R: rotation \(model.project.placements.first?.rotation ?? -1)")
                // 5. double-click the part: opens the drawing editor
                if let pl = model.project.placements.first, let d = model.project.drawing(pl.drawingID) {
                    let bb = pl.placedBounds(for: d.bounds)
                    mouse(cv.hwnd, WM_LBUTTONDOWN, cv.toClient(bb.center), keys: MK_LBUTTON)
                    mouse(cv.hwnd, WM_LBUTTONUP, cv.toClient(bb.center))
                    mouse(cv.hwnd, WM_LBUTTONDBLCLK, cv.toClient(bb.center), keys: MK_LBUTTON)
                    mouse(cv.hwnd, WM_LBUTTONUP, cv.toClient(bb.center))
                    log("double-click: editing \(model.editingDrawingID != nil)")
                }
                UI.after(0.8) {
                    DebugSnapshot.snap(win, "dragtest-editor")
                    model.endEditing()
                    done()
                }
            }
        }
    }
}

enum SketchTest {
    static func run(_ win: MainWindow, done: @escaping () -> Void) {
        let model = win.model
        let log = DebugSnapshot.log
        guard let pl = model.project.placements.first else { log("no part"); done(); return }
        model.beginEditing(pl.drawingID)
        UI.after(0.8) {
            let sk = win.sketch!
            func click(_ mm: Vec2, clicks: Int = 1) {
                mouse(sk.hwnd, clicks == 2 ? WM_LBUTTONDBLCLK : WM_LBUTTONDOWN, sk.toClient(mm), keys: MK_LBUTTON)
                mouse(sk.hwnd, WM_LBUTTONUP, sk.toClient(mm))
            }
            func type(_ s: String) { for u in s.unicodeScalars { _ = SendMessageW(sk.hwnd, UINT(WM_CHAR), WPARAM(u.value), 0) } }
            func key(_ vk: Int32) { _ = SendMessageW(sk.hwnd, UINT(WM_KEYDOWN), WPARAM(vk), 0) }
            let b = model.sketch.bounds
            log("editor: items \(model.sketch.items.count), bounds \(fmt(b.min))-\(fmt(b.max)), open ends \(model.sketch.openEnds().count)")
            // pick the bottom edge, then the whole outline
            click(Vec2(b.center.x, b.minY))
            log("click bottom edge: \(model.sketchSelection.count) selected")
            click(Vec2(b.center.x, b.minY), clicks: 2)
            log("double-click: \(model.sketchSelection.count) selected")
            key(VK_ESCAPE)
            // circle: C, click the centre, type the radius
            let before = model.editingDrawing?.contours.count ?? 0
            type("c")
            click(Vec2(b.minX + 20, b.minY + 20))
            type("8"); key(VK_RETURN)
            log("circle: tool \(model.sketchTool.rawValue), contours \(before) -> \(model.editingDrawing?.contours.count ?? -1)")
            // rectangle by typed coordinates inside the part
            type("r")
            click(Vec2(b.center.x - 10, b.center.y - 5))
            type("@20,10"); key(VK_RETURN)
            log("rectangle: contours \(model.editingDrawing?.contours.count ?? -1)")
            // window-select the rectangle (left to right) and delete it
            type("v")
            let a = sk.toClient(Vec2(b.center.x - 11, b.center.y - 6)), z = sk.toClient(Vec2(b.center.x + 11, b.center.y + 6))
            mouse(sk.hwnd, WM_LBUTTONDOWN, a, keys: MK_LBUTTON)
            for k in 1...5 { mouse(sk.hwnd, WM_MOUSEMOVE, (a.0 + (z.0 - a.0) * k / 5, a.1 + (z.1 - a.1) * k / 5), keys: MK_LBUTTON) }
            mouse(sk.hwnd, WM_LBUTTONUP, z)
            log("window: \(model.sketchSelection.count) selected")
            DebugSnapshot.snap(win, "sketch-selected")
            key(VK_DELETE)
            log("after delete: contours \(model.editingDrawing?.contours.count ?? -1)")
            model.undo()
            log("after undo: contours \(model.editingDrawing?.contours.count ?? -1)")
            // join gaps through the model (the sidebar button does the same)
            model.sketchJoinGaps(maxGap: 0.5)
            log("join: \(model.sketchCleanupNote ?? "")")
            type("l")
            click(Vec2(b.minX + 5, b.maxY - 5))
            UI.after(0.8) {
                DebugSnapshot.snap(win, "sketch")
                key(VK_ESCAPE); key(VK_ESCAPE)
                model.endEditing()
                log("done: editing \(model.editingDrawingID != nil), cuts \(model.toolpath.cuts.count)")
                done()
            }
        }
    }
}
