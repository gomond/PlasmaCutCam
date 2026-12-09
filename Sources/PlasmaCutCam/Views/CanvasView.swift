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
            _ = (model.showRapids, model.showLeads, model.showParts)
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

    private enum Drag { case none, pan(start: NSPoint, startOffset: Vec2), move(id: UUID, startMM: Vec2, starts: [UUID: Vec2]) }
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
        o.showParts = model.showParts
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
        if e.clickCount == 2 { fitAll(); return }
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
        }
        model.cursor = toMM(p)
    }

    override func mouseUp(with e: NSEvent) { drag = .none }

    override func rightMouseDown(with e: NSEvent) {
        drag = .pan(start: convert(e.locationInWindow, from: nil), startOffset: offset)
    }
    override func rightMouseDragged(with e: NSEvent) { mouseDragged(with: e) }
    override func rightMouseUp(with e: NSEvent) { drag = .none }
    override func otherMouseDown(with e: NSEvent) { rightMouseDown(with: e) }
    override func otherMouseDragged(with e: NSEvent) { mouseDragged(with: e) }
    override func otherMouseUp(with e: NSEvent) { drag = .none }

    override func mouseMoved(with e: NSEvent) {
        model?.cursor = toMM(convert(e.locationInWindow, from: nil))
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
        case 51, 117: model.deleteSelection()                // delete / fwd delete
        case 123: model.nudgeSelection(Vec2(-step, 0))       // left
        case 124: model.nudgeSelection(Vec2(step, 0))        // right
        case 125: model.nudgeSelection(Vec2(0, -step))       // down
        case 126: model.nudgeSelection(Vec2(0, step))        // up
        default:
            switch e.charactersIgnoringModifiers?.lowercased() {
            case "r": model.rotateSelection(by: e.modifierFlags.contains(.shift) ? -90 : 90)
            case "f": fitAll()
            case " ": model.simToggle()
            default: super.keyDown(with: e)
            }
        }
    }
}
