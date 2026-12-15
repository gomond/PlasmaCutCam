import SwiftUI
import AppKit
import CAMCore

struct CanvasView: NSViewRepresentable {
    var model: AppModel

    func makeNSView(context: Context) -> CanvasNSView {
        let v = CanvasNSView()
        v.model = model
        return v
    }

    func updateNSView(_ v: CanvasNSView, context: Context) {
        v.model = model
        if v.lastFitRequest != model.fitRequest {
            v.lastFitRequest = model.fitRequest
            DispatchQueue.main.async { v.fitAll() }
        }
        v.needsDisplay = true
    }
}

final class CanvasNSView: NSView {
    weak var model: AppModel? {
        didSet { if model !== oldValue { observe() } }
    }

    /// Redraw whenever anything the renderer reads changes.
    private func observe() {
        guard let model else { return }
        withObservationTracking {
            _ = model.project
            _ = model.toolpath.cuts.count
            _ = model.toolpath.warnings
            _ = model.selection
            _ = model.simTime
            _ = model.simActive
            _ = (model.showRapids, model.showLeads, model.showParts, model.editLeads, model.showDimensions)
            _ = model.fitRequest
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                if let m = self.model, m.fitRequest != self.lastFitRequest {
                    self.lastFitRequest = m.fitRequest
                    self.fitAll()
                }
                self.needsDisplay = true
                self.observe()
            }
        }
    }
    var lastFitRequest = -1

    /// pixels per mm and origin offset (device coordinates of mm (0,0))
    var scale: Double = 0.5
    var offset = Vec2(40, 40)
    private var didInitialFit = false

    private enum Drag {
        case none, pan(start: NSPoint, startOffset: Vec2), move(id: UUID, startMM: Vec2, starts: [UUID: Vec2])
        case lead(AppModel.LeadTarget, pierce: Bool)
    }
    /// Contour the lead-in context menu acts on.
    private var menuTarget: AppModel.LeadTarget?
    private var drag: Drag = .none

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { false }

    var view: Affine { Affine(a: scale, b: 0, c: 0, d: scale, tx: offset.x, ty: offset.y) }

    func toMM(_ p: NSPoint) -> Vec2 { Vec2((Double(p.x) - offset.x) / scale, (Double(p.y) - offset.y) / scale) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.acceptsMouseMovedEvents = true
        let ta = NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited], owner: self)
        addTrackingArea(ta)
    }

    override func layout() {
        super.layout()
        if !didInitialFit && bounds.width > 10 { didInitialFit = true; fitAll() }
    }

    /// Fits the sheet and all parts, or just the area the model asked for (e.g. a newly imported drawing).
    func fitAll() {
        guard let model else { return }
        let p = model.project
        var r: Rect
        if let target = model.pendingFitRect, bounds.width > 10 {
            model.pendingFitRect = nil
            // leave room around the part for lead-ins and pierce points
            r = target.expanded(by: Swift.max(5, 0.05 * Swift.max(target.width, target.height)))
        } else {
            r = Rect(minX: 0, minY: 0, maxX: p.sheet.width, maxY: p.sheet.height)
            for pl in p.placements { if let d = p.drawing(pl.drawingID) { r = r.union(pl.placedBounds(for: d.bounds)) } }
        }
        let a = SceneRenderer.fit(r, in: bounds.size, margin: 30)
        scale = a.a
        offset = Vec2(a.tx, a.ty)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let model, let ctx = NSGraphicsContext.current?.cgContext else { return }
        var o = SceneRenderer.Options()
        o.dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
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
        r.draw(in: ctx, size: bounds.size)
    }

    // MARK: Mouse

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        guard let model else { return }
        let p = convert(e.locationInWindow, from: nil)
        if model.editLeads { leadMouseDown(e, at: p); return }
        // pierce points can be dragged at any time (without the Edit Leads mode)
        if e.clickCount == 1, !model.simActive, let hit = model.pierceHit(toMM(p), tolerance: 8 / scale) {
            beginPierceDrag(hit.target, from: hit.cut, event: e)
            return
        }
        if e.clickCount == 2 {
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
            if e.modifierFlags.contains(.shift) {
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
            if !e.modifierFlags.contains(.shift) { model.selection = [] }
            drag = .pan(start: p, startOffset: offset)
        }
    }

    override func mouseDragged(with e: NSEvent) {
        guard let model else { return }
        let p = convert(e.locationInWindow, from: nil)
        switch drag {
        case .none: break
        case .pan(let start, let startOffset):
            offset = startOffset + Vec2(Double(p.x - start.x), Double(p.y - start.y))
            needsDisplay = true
        case .move(_, let startMM, let starts):
            var d = toMM(p) - startMM
            if e.modifierFlags.contains(.option) {   // snap to 1 mm
                d = Vec2(d.x.rounded(), d.y.rounded())
            }
            for (pid, s) in starts { model.movePlacement(pid, to: s + d) }
        case .lead(let target, let pierce):
            if pierce { model.moveLeadPierce(target, to: toMM(p)) } else { model.moveLeadStart(target, to: toMM(p)) }
        }
        model.cursor = toMM(p)
    }

    override func mouseUp(with e: NSEvent) {
        drag = .none
        updateCursor(at: convert(e.locationInWindow, from: nil))
    }

    override func rightMouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if let model, !model.simActive {
            let mm = toMM(p)
            if let t = model.pierceHit(mm, tolerance: 8 / scale)?.target
                ?? (model.editLeads ? model.contourHit(mm, tolerance: 6 / scale) : nil) {
                showLeadMenu(for: t, event: e)
                return
            }
        }
        drag = .pan(start: p, startOffset: offset)
    }

    // MARK: Lead-in editing

    /// Pierce points are grabbed within 8 px, contours within 6 px.
    private func leadTarget(at p: NSPoint) -> AppModel.LeadTarget? {
        guard let model else { return nil }
        let mm = toMM(p)
        return model.pierceHit(mm, tolerance: 8 / scale)?.target ?? model.contourHit(mm, tolerance: 6 / scale)
    }

    private func leadMouseDown(_ e: NSEvent, at p: NSPoint) {
        guard let model else { return }
        let mm = toMM(p)
        if let hit = model.pierceHit(mm, tolerance: 8 / scale) {
            beginPierceDrag(hit.target, from: hit.cut, event: e)
        } else if let t = model.contourHit(mm, tolerance: 6 / scale) {
            // click on a contour: start the cut there (and keep dragging along it)
            model.breakUndoCoalescing()
            model.moveLeadStart(t, to: mm)
            drag = .lead(t, pierce: false)
            NSCursor.closedHand.set()
        } else if e.clickCount == 2 {
            fitAll()
        } else {
            drag = .pan(start: p, startOffset: offset)
        }
    }

    /// Drag a pierce point: it slides along the contour, or (⌥) goes anywhere.
    private func beginPierceDrag(_ t: AppModel.LeadTarget, from cut: CutPath, event e: NSEvent) {
        guard let model else { return }
        model.breakUndoCoalescing()
        let free = e.modifierFlags.contains(.option)
        if free { model.pinLeadStart(t, at: cut.contourStart) }
        drag = .lead(t, pierce: free)
        NSCursor.closedHand.set()
    }

    private func showLeadMenu(for t: AppModel.LeadTarget, event: NSEvent) {
        guard let model, let d = model.project.drawing(t.drawingID) else { return }
        menuTarget = t
        let menu = NSMenu()
        let isHole = model.cut(for: t)?.isHole ?? false
        let forced = d.leadEdit(t.contour)?.hole
        let hole = NSMenuItem(title: "Cut as Hole \u{2014} Lead-in Inside", action: #selector(cutAsHole), keyEquivalent: "")
        hole.state = isHole ? .on : .off
        let outline = NSMenuItem(title: "Cut as Outline \u{2014} Lead-in Outside", action: #selector(cutAsOutline), keyEquivalent: "")
        outline.state = isHole ? .off : .on
        let auto = NSMenuItem(title: "Choose Side Automatically", action: #selector(cutSideAuto), keyEquivalent: "")
        auto.isEnabled = forced != nil
        for item in [hole, outline, auto] { item.target = self; menu.addItem(item) }
        menu.addItem(.separator())
        let one = NSMenuItem(title: "Reset This Lead-in", action: #selector(resetThisLead), keyEquivalent: "")
        one.target = self
        one.isEnabled = d.leadEdit(t.contour) != nil
        let all = NSMenuItem(title: "Reset All Lead-ins on \u{201C}\(d.name)\u{201D}", action: #selector(resetPartLeads), keyEquivalent: "")
        all.target = self
        all.isEnabled = !d.leadEdits.isEmpty
        menu.autoenablesItems = false
        menu.addItem(one)
        menu.addItem(all)
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @objc private func cutAsHole() { if let t = menuTarget { model?.setCutAsHole(t, true) } }
    @objc private func cutAsOutline() { if let t = menuTarget { model?.setCutAsHole(t, false) } }
    @objc private func cutSideAuto() { if let t = menuTarget { model?.setCutAsHole(t, nil) } }
    @objc private func resetThisLead() { if let t = menuTarget { model?.resetLeads(t, wholePart: false) } }
    @objc private func resetPartLeads() { if let t = menuTarget { model?.resetLeads(t, wholePart: true) } }

    private func updateCursor(at p: NSPoint) {
        guard let model, !model.simActive else { NSCursor.arrow.set(); return }
        let mm = toMM(p)
        if model.pierceHit(mm, tolerance: 8 / scale) != nil { NSCursor.openHand.set() }
        else if model.editLeads, model.contourHit(mm, tolerance: 6 / scale) != nil { NSCursor.pointingHand.set() }
        else { NSCursor.arrow.set() }
    }
    override func rightMouseDragged(with e: NSEvent) { mouseDragged(with: e) }
    override func rightMouseUp(with e: NSEvent) { drag = .none }
    override func otherMouseDown(with e: NSEvent) { rightMouseDown(with: e) }
    override func otherMouseDragged(with e: NSEvent) { mouseDragged(with: e) }
    override func otherMouseUp(with e: NSEvent) { drag = .none }

    override func mouseMoved(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        model?.cursor = toMM(p)
        updateCursor(at: p)
    }
    override func mouseExited(with event: NSEvent) { model?.cursor = nil }

    override func scrollWheel(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if e.hasPreciseScrollingDeltas && !e.modifierFlags.contains(.command) && !e.modifierFlags.contains(.option) {
            // trackpad two-finger scroll pans
            offset = offset + Vec2(Double(e.scrollingDeltaX), -Double(e.scrollingDeltaY))
            needsDisplay = true
            return
        }
        let dy = e.hasPreciseScrollingDeltas ? Double(e.scrollingDeltaY) * 0.01 : Double(e.scrollingDeltaY) * 0.1
        zoom(by: exp(dy), at: p)
    }

    override func magnify(with e: NSEvent) {
        zoom(by: 1 + Double(e.magnification), at: convert(e.locationInWindow, from: nil))
    }

    func zoom(by f: Double, at p: NSPoint) {
        let before = toMM(p)
        scale = min(200, max(0.02, scale * f))
        offset = Vec2(Double(p.x) - before.x * scale, Double(p.y) - before.y * scale)
        needsDisplay = true
    }

    // MARK: Keyboard

    override func keyDown(with e: NSEvent) {
        guard let model else { return super.keyDown(with: e) }
        let step: Double = e.modifierFlags.contains(.shift) ? 10 : 1
        switch e.keyCode {
        case 53 where model.editLeads: model.editLeads = false   // esc leaves lead-in editing
        case 51, 117: model.deleteSelection()                // delete / fwd delete
        case 123: model.nudgeSelection(Vec2(-step, 0))       // left
        case 124: model.nudgeSelection(Vec2(step, 0))        // right
        case 125: model.nudgeSelection(Vec2(0, -step))       // down
        case 126: model.nudgeSelection(Vec2(0, step))        // up
        default:
            switch e.charactersIgnoringModifiers?.lowercased() {
            case "r": model.rotateSelection(by: e.modifierFlags.contains(.shift) ? -90 : 90)
            case "f": fitAll()
            case "l": model.editLeads.toggle()
            case " ": model.simToggle()
            default: super.keyDown(with: e)
            }
        }
    }
}
