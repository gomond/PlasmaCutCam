import CGtk
import Foundation
import CAMCore

/// The sheet: parts, toolpaths and simulation (the GTK twin of Windows' SheetCanvas). Coordinates
/// inside are points with y up, like the Mac; `toMM` converts mouse positions.
final class SheetCanvas {
    let model: AppModel
    let widget: W
    private var tracker: Tracker?
    private var pointer: PointerInput!
    private var lastFitRequest = -1
    private var didInitialFit = false

    /// points per mm, and where mm (0,0) is (points, y up)
    var scale: Double = 0.5
    var offset = Vec2(40, 40)

    private enum Drag {
        case none
        case pan(start: Vec2, startOffset: Vec2)
        case move(id: UUID, startMM: Vec2, starts: [UUID: Vec2])
        case lead(AppModel.LeadTarget, pierce: Bool)
    }
    private var drag: Drag = .none

    init(model: AppModel) {
        self.model = model
        widget = gtk_drawing_area_new()!
        gtk_widget_set_hexpand(widget, 1)
        gtk_widget_set_vexpand(widget, 1)
        gtk_widget_set_focusable(widget, 1)
        setDrawFunc(widget) { [weak self] cr, w, h in self?.paint(cr, Double(w), Double(h)) }
        onResize(rawp(widget)) { [weak self] w, _ in
            guard let self else { return }
            if !self.didInitialFit, w > 10 { self.didInitialFit = true; self.fitAll() }
        }
        pointer = PointerInput(widget)
        pointer.onPress = { [weak self] e in self?.press(e) }
        pointer.onDrag = { [weak self] e in self?.dragged(e) }
        pointer.onRelease = { [weak self] e in self?.released(e) }
        pointer.onMove = { [weak self] x, y, _ in
            guard let self, case .none = self.drag else { return }
            let p = self.toPt(x, y)
            self.model.cursor = self.toMM(p)
            self.updateCursor(at: p)
        }
        pointer.onLeave = { [weak self] in self?.model.cursor = nil }
        pointer.onScroll = { [weak self] dx, dy, x, y, mods in
            guard let self else { return }
            if mods.shift || dx != 0 {
                self.offset = self.offset - Vec2((mods.shift ? dy : dx) * 40, 0)
                self.invalidate()
            } else {
                self.zoom(by: pow(1.2, -dy), at: self.toPt(x, y))
            }
        }
        pointer.onPinch = { [weak self] f, x, y in guard let self else { return }; self.zoom(by: f, at: self.toPt(x, y)) }
        addKeyHandler(widget) { [weak self] kv, mods in self?.keyDown(kv, mods) ?? false }
        tracker = Tracker { [weak self] in self?.observe() }
    }

    func invalidate() { gtk_widget_queue_draw(widget) }

    /// Reads everything the renderer uses, so any change repaints.
    private func observe() {
        _ = model.project
        _ = model.toolpath.cuts.count
        _ = model.toolpath.warnings
        _ = model.selection
        _ = model.simTime
        _ = model.simActive
        _ = (model.showRapids, model.showLeads, model.showParts, model.editLeads, model.showDimensions)
        if model.fitRequest != lastFitRequest {
            lastFitRequest = model.fitRequest
            fitAll()
        }
        invalidate()
    }

    var sizePt: (w: Double, h: Double) { (Double(gtk_widget_get_width(widget)), Double(gtk_widget_get_height(widget))) }

    var view: Affine { Affine(a: scale, b: 0, c: 0, d: scale, tx: offset.x, ty: offset.y) }

    /// Widget position (y down) → points, y up.
    func toPt(_ x: Double, _ y: Double) -> Vec2 { Vec2(x, sizePt.h - y) }
    func toMM(_ p: Vec2) -> Vec2 { Vec2((p.x - offset.x) / scale, (p.y - offset.y) / scale) }

    /// Fits the sheet and all parts, or just the area the model asked for (e.g. a newly imported drawing).
    func fitAll() {
        let (w, h) = sizePt
        guard w > 10 else { return }
        let p = model.project
        var r: Rect
        if let target = model.pendingFitRect {
            model.pendingFitRect = nil
            r = target.expanded(by: Swift.max(5, 0.05 * Swift.max(target.width, target.height)))
        } else {
            r = Rect(minX: 0, minY: 0, maxX: p.sheet.width, maxY: p.sheet.height)
            for pl in p.placements { if let d = p.drawing(pl.drawingID) { r = r.union(pl.placedBounds(for: d.bounds)) } }
        }
        let a = SceneRenderer.fit(r, width: w, height: h, margin: 30)
        scale = a.a
        offset = Vec2(a.tx, a.ty)
        invalidate()
    }

    private func paint(_ cr: OpaquePointer, _ w: Double, _ h: Double) {
        var o = SceneRenderer.Options()
        o.dark = Theme.dark
        o.selected = model.selection
        o.showRapids = model.showRapids
        o.showLeads = model.showLeads
        o.showDimensions = model.showDimensions
        o.showParts = model.showParts
        o.editLeads = model.editLeads
        if let s = model.simState() {
            o.simCutIndex = s.0
            o.simCutDone = s.1
            o.simTorch = s.2
            o.simTorchOn = s.3
        }
        let r = SceneRenderer(project: model.project, toolpath: model.toolpath, view: view, options: o)
        r.draw(on: CairoCanvas(cr, height: h), width: w, height: h)
    }

    // MARK: Mouse

    private func press(_ e: PointerInput.Event) {
        gtk_widget_grab_focus(widget)
        let p = toPt(e.x, e.y)
        switch e.button {
        case 1: mouseDown(p, clicks: e.clicks, alt: e.mods.alt, shift: e.mods.shift)
        case 3: rightMouseDown(p, x: e.x, y: e.y)
        default: drag = .pan(start: p, startOffset: offset)
        }
    }

    private func mouseDown(_ p: Vec2, clicks: Int, alt: Bool, shift: Bool) {
        if model.editLeads { leadMouseDown(p, clicks: clicks, alt: alt); return }
        // pierce points can be dragged at any time (without the Edit Leads mode)
        if clicks == 1, !model.simActive, let hit = model.pierceHit(toMM(p), tolerance: 8 / scale) {
            beginPierceDrag(hit.target, from: hit.cut, alt: alt)
            return
        }
        if clicks == 2 {
            // double-click a part to edit its drawing; empty space fits the view
            if let id = model.placementAt(toMM(p)), let pl = model.project.placements.first(where: { $0.id == id }) {
                drag = .none
                model.beginEditing(pl.drawingID)
            } else {
                fitAll()
            }
            return
        }
        let mm = toMM(p)
        if let id = model.placementAt(mm) {
            if shift {
                if model.selection.contains(id) { model.selection.remove(id) } else { model.selection.insert(id) }
            } else if !model.selection.contains(id) {
                model.selection = [id]
            }
            if let pl = model.project.placements.first(where: { $0.id == id }) { model.selectedDrawing = pl.drawingID }
            var starts: [UUID: Vec2] = [:]
            for pl in model.project.placements where model.selection.contains(pl.id) { starts[pl.id] = pl.position }
            model.breakUndoCoalescing()
            drag = .move(id: id, startMM: mm, starts: starts)
        } else {
            if !shift { model.selection = [] }
            drag = .pan(start: p, startOffset: offset)
        }
    }

    private func dragged(_ e: PointerInput.Event) {
        let p = toPt(e.x, e.y)
        switch drag {
        case .none: break
        case .pan(let start, let startOffset):
            offset = startOffset + (p - start)
            invalidate()
        case .move(_, let startMM, let starts):
            var d = toMM(p) - startMM
            if e.mods.alt { d = Vec2(d.x.rounded(), d.y.rounded()) }   // snap to 1 mm
            for (pid, s) in starts { model.movePlacement(pid, to: s + d) }
        case .lead(let target, let pierce):
            if pierce { model.moveLeadPierce(target, to: toMM(p)) } else { model.moveLeadStart(target, to: toMM(p)) }
        }
        model.cursor = toMM(p)
    }

    private func released(_ e: PointerInput.Event) {
        drag = .none
        updateCursor(at: toPt(e.x, e.y))
    }

    private func rightMouseDown(_ p: Vec2, x: Double, y: Double) {
        if !model.simActive {
            let mm = toMM(p)
            if let t = model.pierceHit(mm, tolerance: 8 / scale)?.target
                ?? (model.editLeads ? model.contourHit(mm, tolerance: 6 / scale) : nil) {
                drag = .none
                showLeadMenu(for: t, x: x, y: y)
                return
            }
        }
        drag = .pan(start: p, startOffset: offset)
    }

    private func leadMouseDown(_ p: Vec2, clicks: Int, alt: Bool) {
        let mm = toMM(p)
        if let hit = model.pierceHit(mm, tolerance: 8 / scale) {
            beginPierceDrag(hit.target, from: hit.cut, alt: alt)
        } else if let t = model.contourHit(mm, tolerance: 6 / scale) {
            // click on a contour: start the cut there (and keep dragging along it)
            model.breakUndoCoalescing()
            model.moveLeadStart(t, to: mm)
            drag = .lead(t, pierce: false)
            setCursor("move")
        } else if clicks == 2 {
            fitAll()
        } else {
            drag = .pan(start: p, startOffset: offset)
        }
    }

    /// Drag a pierce point: it slides along the contour, or (Alt) goes anywhere.
    private func beginPierceDrag(_ t: AppModel.LeadTarget, from cut: CutPath, alt: Bool) {
        model.breakUndoCoalescing()
        if alt { model.pinLeadStart(t, at: cut.contourStart) }
        drag = .lead(t, pierce: alt)
        setCursor("move")
    }

    private func showLeadMenu(for t: AppModel.LeadTarget, x: Double, y: Double) {
        guard let d = model.project.drawing(t.drawingID) else { return }
        let isHole = model.cut(for: t)?.isHole ?? false
        let forced = d.leadEdit(t.contour)?.hole
        let menu = PopupMenu()
        menu.add("Cut as Hole \u{2014} Lead-in Inside", checked: isHole) { [model] in model.setCutAsHole(t, true) }
        menu.add("Cut as Outline \u{2014} Lead-in Outside", checked: !isHole) { [model] in model.setCutAsHole(t, false) }
        menu.add("Choose Side Automatically", enabled: forced != nil) { [model] in model.setCutAsHole(t, nil) }
        menu.separator()
        menu.add("Reset This Lead-in", enabled: d.leadEdit(t.contour) != nil) { [model] in model.resetLeads(t, wholePart: false) }
        menu.add("Reset All Lead-ins on \u{201C}\(d.name)\u{201D}", enabled: !d.leadEdits.isEmpty) { [model] in model.resetLeads(t, wholePart: true) }
        menu.show(on: widget, x: x, y: y)
    }

    private func setCursor(_ name: String) { gtk_widget_set_cursor_from_name(widget, name) }

    private func updateCursor(at p: Vec2) {
        guard !model.simActive else { setCursor("default"); return }
        let mm = toMM(p)
        if model.pierceHit(mm, tolerance: 8 / scale) != nil { setCursor("move") }
        else if model.editLeads, model.contourHit(mm, tolerance: 6 / scale) != nil { setCursor("pointer") }
        else { setCursor("default") }
    }

    func zoom(by f: Double, at p: Vec2) {
        let before = toMM(p)
        scale = min(200, max(0.02, scale * f))
        offset = Vec2(p.x - before.x * scale, p.y - before.y * scale)
        invalidate()
    }

    // MARK: Keyboard

    private func keyDown(_ kv: UInt32, _ mods: Mods) -> Bool {
        if mods.ctrl || mods.alt { return false }
        let step: Double = mods.shift ? 10 : 1
        switch Int32(kv) {
        case GDK_KEY_Escape where model.editLeads: model.editLeads = false
        case GDK_KEY_Delete, GDK_KEY_BackSpace, GDK_KEY_KP_Delete: model.deleteSelection()
        case GDK_KEY_Left, GDK_KEY_KP_Left: model.nudgeSelection(Vec2(-step, 0))
        case GDK_KEY_Right, GDK_KEY_KP_Right: model.nudgeSelection(Vec2(step, 0))
        case GDK_KEY_Down, GDK_KEY_KP_Down: model.nudgeSelection(Vec2(0, -step))
        case GDK_KEY_Up, GDK_KEY_KP_Up: model.nudgeSelection(Vec2(0, step))
        case GDK_KEY_r: model.rotateSelection(by: 90)
        case GDK_KEY_R: model.rotateSelection(by: -90)
        case GDK_KEY_f, GDK_KEY_F: fitAll()
        case GDK_KEY_l, GDK_KEY_L: model.editLeads.toggle()
        case GDK_KEY_space: model.simToggle()
        default: return false
        }
        return true
    }
}

/// Light or dark canvases, following the desktop's theme.
enum Theme {
    static var dark: Bool = prefersDark
}
