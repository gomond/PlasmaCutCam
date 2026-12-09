import SwiftUI
import AppKit
import CAMCore

/// Canvas of the drawing editor: one part on its own, in its own coordinates (mm).
struct SketchCanvasView: NSViewRepresentable {
    var model: AppModel

    func makeNSView(context: Context) -> SketchNSView {
        let v = SketchNSView()
        v.model = model
        return v
    }

    func updateNSView(_ v: SketchNSView, context: Context) {
        v.model = model
        v.needsDisplay = true
    }
}

final class SketchNSView: NSView {
    weak var model: AppModel? {
        didSet { if model !== oldValue { observe() } }
    }

    /// pixels per mm, and where mm (0,0) is in view coordinates (y up)
    var scale: Double = 2
    var offset = Vec2(60, 60)
    private var lastFit = -1
    private var lastShift = 0

    /// Points clicked so far for the shape being drawn.
    private(set) var points: [Vec2] = [] {
        didSet { if model?.sketchPointCount != points.count { model?.sketchPointCount = points.count } }
    }
    private var hover: Int?

    private enum Drag {
        case none
        case pan(start: NSPoint, startOffset: Vec2, moved: Bool)
        case window(start: Vec2, current: Vec2)
        case pendingMove(startPx: NSPoint, base: Vec2, copy: Bool)
        case move(base: Vec2, current: Vec2, copy: Bool)
    }
    private var drag = Drag.none

    override var acceptsFirstResponder: Bool { true }

    /// Gives the keyboard back to the drawing editor's canvas in `window`.
    static func focus(in window: NSWindow?) {
        func find(_ v: NSView) -> SketchNSView? {
            if let c = v as? SketchNSView { return c }
            for s in v.subviews { if let c = find(s) { return c } }
            return nil
        }
        if let w = window, let root = w.contentView, let canvas = find(root) { w.makeFirstResponder(canvas) }
    }
    override var isFlipped: Bool { false }

    private func observe() {
        guard let model else { return }
        withObservationTracking {
            _ = model.sketch
            _ = model.sketchSelection
            _ = model.sketchTool
            _ = model.snapOptions
            _ = model.sketchFitRequest
            _ = model.sketchShiftEvent
            _ = model.sketchInput
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                guard let self, let m = self.model else { return }
                if m.sketchShiftEvent != self.lastShift {
                    self.lastShift = m.sketchShiftEvent
                    self.offset = self.offset + m.sketchLastShift * self.scale
                }
                if m.sketchFitRequest != self.lastFit { self.lastFit = m.sketchFitRequest; self.fit() }
                if m.sketchTool != self.toolForPoints { self.points = []; self.toolForPoints = m.sketchTool }
                self.needsDisplay = true
                self.observe()
            }
        }
    }
    private var toolForPoints: SketchTool = .select

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited],
                                       owner: self))
        DispatchQueue.main.async { self.window?.makeFirstResponder(self) }
    }

    override func layout() {
        super.layout()
        if let m = model, lastFit != m.sketchFitRequest, bounds.width > 10 { lastFit = m.sketchFitRequest; fit() }
    }

    func fit() {
        guard let model else { return }
        var r = model.sketch.bounds
        if r.isEmpty { r = Rect(minX: 0, minY: 0, maxX: 100, maxY: 100) }
        r = r.expanded(by: Swift.max(5, 0.08 * Swift.max(r.width, r.height)))
        let a = SceneRenderer.fit(r, in: bounds.size, margin: 30)
        scale = a.a
        offset = Vec2(a.tx, a.ty)
        lastShift = model.sketchShiftEvent
        needsDisplay = true
    }

    func toMM(_ p: NSPoint) -> Vec2 { Vec2((Double(p.x) - offset.x) / scale, (Double(p.y) - offset.y) / scale) }
    func toView(_ v: Vec2) -> CGPoint { CGPoint(x: v.x * scale + offset.x, y: v.y * scale + offset.y) }

    /// Snap radius and pick tolerance in mm (8 and 6 pixels).
    private var snapRadius: Double { 8 / scale }
    private var pickTolerance: Double { 6 / scale }

    private func snapped(_ p: Vec2, excludingSelection: Bool = false) -> (Vec2, Sketch.SnapKind) {
        guard let model else { return (p, .none) }
        let r = model.sketch.snap(p, radius: snapRadius, options: model.snapOptions,
                                  excluding: excludingSelection ? model.sketchSelection : [])
        return (r.point, r.kind)
    }

    /// Shift held: keep the new point level, upright or at 45° from the last one.
    private func ortho(_ p: Vec2, from last: Vec2?, _ e: NSEvent) -> Vec2 {
        guard let last, e.modifierFlags.contains(.shift) else { return p }
        let d = p - last
        let a = (atan2(d.y, d.x) / (.pi / 4)).rounded() * (.pi / 4)
        let len = d.dot(Vec2(cos(a), sin(a)))
        return last + Vec2(cos(a), sin(a)) * len
    }

    // MARK: Mouse

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        guard let model else { return }
        let p = convert(e.locationInWindow, from: nil)
        let raw = toMM(p)
        switch model.sketchTool {
        case .select:
            if let i = model.sketch.hit(raw, tolerance: pickTolerance) {
                if e.clickCount == 2 {
                    model.sketchSelection = model.sketch.connected(to: i)
                    return
                }
                if e.modifierFlags.contains(.shift) {
                    if model.sketchSelection.contains(i) { model.sketchSelection.remove(i) } else { model.sketchSelection.insert(i) }
                    return
                }
                if !model.sketchSelection.contains(i) { model.sketchSelection = [i] }
                // drag from a snapped point of the selection so moves can land exactly
                let base = snapped(raw).0
                drag = .pendingMove(startPx: p, base: base, copy: e.modifierFlags.contains(.option))
            } else {
                if !e.modifierFlags.contains(.shift) { model.sketchSelection = [] }
                drag = .window(start: raw, current: raw)
            }
        case .trim:
            var s = model.sketch
            if s.trim(at: raw, tolerance: pickTolerance) { model.commitSketch(s) } else { NSSound.beep() }
        default:
            if e.clickCount == 2, model.sketchTool == .line { points = []; needsDisplay = true; return }
            let q = ortho(snapped(raw).0, from: points.last, e)
            addPoint(q)
        }
    }

    override func mouseDragged(with e: NSEvent) {
        guard let model else { return }
        let p = convert(e.locationInWindow, from: nil)
        let raw = toMM(p)
        switch drag {
        case .none: break
        case .pan(let start, let so, _):
            offset = so + Vec2(Double(p.x - start.x), Double(p.y - start.y))
            drag = .pan(start: start, startOffset: so, moved: true)
        case .window(let start, _):
            drag = .window(start: start, current: raw)
        case .pendingMove(let startPx, let base, let copy):
            if hypot(p.x - startPx.x, p.y - startPx.y) > 3 {
                drag = .move(base: base, current: ortho(snapped(raw, excludingSelection: !copy).0, from: base, e), copy: copy)
                NSCursor.closedHand.set()
            }
        case .move(let base, _, let copy):
            let q = ortho(snapped(raw, excludingSelection: !copy).0, from: base, e)
            drag = .move(base: base, current: q, copy: copy)
            model.sketchCursor = q
        }
        needsDisplay = true
    }

    override func mouseUp(with e: NSEvent) {
        guard let model else { return }
        switch drag {
        case .window(let start, let current):
            let r = Rect(minX: Swift.min(start.x, current.x), minY: Swift.min(start.y, current.y),
                         maxX: Swift.max(start.x, current.x), maxY: Swift.max(start.y, current.y))
            if r.width * scale > 2 || r.height * scale > 2 {
                let found = model.sketch.indices(inWindow: r, crossing: current.x < start.x)
                model.sketchSelection.formUnion(found)
            }
        case .move(let base, let current, let copy):
            model.sketchMove(by: current - base, copy: copy)
            NSCursor.arrow.set()
        default: break
        }
        drag = .none
        needsDisplay = true
    }

    override func rightMouseDown(with e: NSEvent) {
        drag = .pan(start: convert(e.locationInWindow, from: nil), startOffset: offset, moved: false)
    }
    override func rightMouseDragged(with e: NSEvent) { mouseDragged(with: e) }
    override func rightMouseUp(with e: NSEvent) {
        // a right-click without dragging ends the shape being drawn
        if case .pan(_, _, let moved) = drag, !moved { finishShape() }
        drag = .none
    }
    override func otherMouseDown(with e: NSEvent) { rightMouseDown(with: e) }
    override func otherMouseDragged(with e: NSEvent) { mouseDragged(with: e) }
    override func otherMouseUp(with e: NSEvent) { drag = .none }

    override func mouseMoved(with e: NSEvent) {
        guard let model else { return }
        let raw = toMM(convert(e.locationInWindow, from: nil))
        let tool = model.sketchTool
        if tool == .select || tool == .trim {
            hover = model.sketch.hit(raw, tolerance: pickTolerance)
            model.sketchCursor = raw
            model.sketchSnapKind = .none
            (tool == .trim && hover != nil ? NSCursor.pointingHand : NSCursor.arrow).set()
        } else {
            hover = nil
            let s = snapped(raw)
            let q = ortho(s.0, from: points.last, e)
            model.sketchCursor = q
            model.sketchSnapKind = q == s.0 ? s.1 : .none
            NSCursor.crosshair.set()
        }
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        model?.sketchCursor = nil
        hover = nil
        NSCursor.arrow.set()
        needsDisplay = true
    }

    override func scrollWheel(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if e.hasPreciseScrollingDeltas && !e.modifierFlags.contains(.command) && !e.modifierFlags.contains(.option) {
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

    private func zoom(by f: Double, at p: NSPoint) {
        let before = toMM(p)
        scale = Swift.min(Swift.max(scale * f, 0.02), 2000)
        offset = Vec2(Double(p.x) - before.x * scale, Double(p.y) - before.y * scale)
        needsDisplay = true
    }

    // MARK: Drawing shapes

    /// Adds a clicked or typed point to the shape being drawn; saves the shape when it is complete.
    func addPoint(_ q: Vec2) {
        guard let model else { return }
        var s = model.sketch
        let layer = model.sketchLayer
        switch model.sketchTool {
        case .line:
            if let last = points.last, last.distance(to: q) > 1e-9 {
                s.add([Segment(last, q)], layer: layer)
                let shift = model.commitSketch(s)
                points = [q - shift]          // the drawing's coordinates may have moved
            } else {
                points = [q]
            }
        case .rectangle:
            if let a = points.first {
                if abs(a.x - q.x) > 1e-9 && abs(a.y - q.y) > 1e-9 {
                    s.add(Sketch.rectangle(a, q), layer: layer)
                    model.commitSketch(s)
                }
                points = []
            } else { points = [q] }
        case .circle:
            if let c = points.first {
                let r = c.distance(to: q)
                if r > 1e-9 { s.add(Sketch.circle(center: c, radius: r), layer: layer); model.commitSketch(s) }
                points = []
            } else { points = [q] }
        case .arc:
            if points.count == 2 {
                if let a = Sketch.arc(points[0], through: points[1], q) { s.add([a], layer: layer); model.commitSketch(s) }
                else { NSSound.beep() }
                points = []
            } else { points.append(q) }
        default: break
        }
        needsDisplay = true
    }

    func finishShape() {
        points = []
        needsDisplay = true
    }

    // MARK: Keyboard

    override func keyDown(with e: NSEvent) {
        guard let model else { return }
        let chars = e.charactersIgnoringModifiers ?? ""
        if e.modifierFlags.contains(.command) { super.keyDown(with: e); return }
        switch e.keyCode {
        case 53: // esc
            if !model.sketchInput.isEmpty { model.sketchInput = "" }
            else if !points.isEmpty { finishShape() }
            else if !model.sketchSelection.isEmpty { model.sketchSelection = [] }
            else { model.sketchTool = .select }
            return
        case 51, 117: // delete
            if !model.sketchInput.isEmpty { model.sketchInput.removeLast() } else { model.sketchDelete() }
            return
        case 36, 76: // return / enter
            if !model.sketchInput.isEmpty { applyTypedInput() } else { finishShape() }
            return
        case 123, 124, 125, 126: // arrows nudge the selection
            let step = e.modifierFlags.contains(.shift) ? 10.0 : 1.0
            let d: Vec2 = [123: Vec2(-step, 0), 124: Vec2(step, 0), 125: Vec2(0, -step), 126: Vec2(0, step)][e.keyCode]!
            model.sketchMove(by: d, copy: false)
            return
        default: break
        }
        // typing coordinates while drawing
        if model.sketchTool != .select && model.sketchTool != .trim,
           let c = chars.first, "0123456789.,-@".contains(c) {
            model.sketchInput.append(c)
            return
        }
        guard model.sketchInput.isEmpty else { NSSound.beep(); return }
        switch chars.lowercased() {
        case "v", "s": model.sketchTool = .select
        case "l": model.sketchTool = .line
        case "r": model.sketchTool = .rectangle
        case "c": model.sketchTool = .circle
        case "a": model.sketchTool = .arc
        case "t": model.sketchTool = .trim
        case "f": fit()
        default: super.keyDown(with: e)
        }
    }

    private func applyTypedInput() {
        guard let model else { return }
        let circleCentre = model.sketchTool == .circle ? points.first : nil
        let last = model.sketchTool == .rectangle ? points.first : points.last
        if let q = model.pointFromTypedInput(model.sketchInput, last: last, cursor: model.sketchCursor, circleCentre: circleCentre) {
            model.sketchInput = ""
            addPoint(q)
        } else {
            NSSound.beep()
        }
    }

    override func selectAll(_ sender: Any?) { model?.sketchSelectAll() }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let model, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        func c(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
        let bg = dark ? c(0.13, 0.14, 0.15) : c(1, 1, 1)
        let gridMinor = dark ? c(1, 1, 1, 0.04) : c(0, 0, 0, 0.04)
        let gridMajor = dark ? c(1, 1, 1, 0.09) : c(0, 0, 0, 0.09)
        let selected = dark ? c(1.0, 0.8, 0.2) : c(0.95, 0.55, 0.0)
        let preview = dark ? c(0.4, 0.8, 1.0) : c(0.0, 0.45, 0.9)
        let gap = c(0.95, 0.2, 0.2)
        let layerColors = dark
            ? [c(0.85, 0.87, 0.9), c(0.75, 0.55, 1.0), c(0.35, 0.85, 0.5), c(1.0, 0.6, 0.3), c(0.4, 0.75, 1.0)]
            : [c(0.15, 0.17, 0.2), c(0.5, 0.2, 0.8), c(0.05, 0.55, 0.2), c(0.85, 0.4, 0.0), c(0.0, 0.45, 0.85)]

        ctx.setFillColor(bg)
        ctx.fill(bounds)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        // grid: lines at least 12 px apart, every 5th or 10th one stronger
        let lo = toMM(NSPoint(x: 0, y: 0)), hi = toMM(NSPoint(x: bounds.width, y: bounds.height))
        var step = 1.0
        for s in [0.1, 0.2, 0.5, 1, 2, 5, 10, 20, 50, 100, 200, 500, 1000] where s * scale >= 12 { step = s; break }
        let majorEvery = [1, 10, 100, 1000].contains(step) || step == 0.1 ? 10 : 5
        func gridLines(major: Bool) {
            var x = (lo.x / step).rounded(.down) * step
            while x <= hi.x {
                let isMajor = Int((x / step).rounded()) % majorEvery == 0
                if isMajor == major { ctx.move(to: toView(Vec2(x, lo.y))); ctx.addLine(to: toView(Vec2(x, hi.y))) }
                x += step
            }
            var y = (lo.y / step).rounded(.down) * step
            while y <= hi.y {
                let isMajor = Int((y / step).rounded()) % majorEvery == 0
                if isMajor == major { ctx.move(to: toView(Vec2(lo.x, y))); ctx.addLine(to: toView(Vec2(hi.x, y))) }
                y += step
            }
        }
        ctx.setLineWidth(1)
        ctx.setStrokeColor(gridMinor); gridLines(major: false); ctx.strokePath()
        ctx.setStrokeColor(gridMajor); gridLines(major: true); ctx.strokePath()
        // origin
        let o = toView(.zero)
        ctx.setLineWidth(1.5)
        ctx.setStrokeColor(c(0.9, 0.25, 0.25, 0.8))
        ctx.move(to: o); ctx.addLine(to: CGPoint(x: o.x + 30, y: o.y)); ctx.strokePath()
        ctx.setStrokeColor(c(0.25, 0.75, 0.35, 0.8))
        ctx.move(to: o); ctx.addLine(to: CGPoint(x: o.x, y: o.y + 30)); ctx.strokePath()

        // geometry
        let layers = model.sketch.layers
        var moving: Affine?
        if case .move(let base, let current, let copy) = drag, !copy { moving = .translation(current - base) }
        for (i, it) in model.sketch.items.enumerated() {
            let isSel = model.sketchSelection.contains(i)
            if isSel, moving != nil { continue }      // drawn at the new place below
            let li = layers.firstIndex(of: it.layer) ?? 0
            ctx.setStrokeColor(isSel ? selected : layerColors[li % layerColors.count])
            ctx.setLineWidth(isSel ? 2.4 : (i == hover ? 2.4 : 1.3))
            addSegment(ctx, it.seg)
            ctx.strokePath()
        }

        // move / copy preview
        if case .move(let base, let current, _) = drag {
            let m = Affine.translation(current - base)
            ctx.setStrokeColor(preview)
            ctx.setLineWidth(1.6)
            ctx.setLineDash(phase: 0, lengths: [5, 4])
            for i in model.sketchSelection where model.sketch.items.indices.contains(i) {
                for s in model.sketch.items[i].seg.transformed(m) { addSegment(ctx, s) }
            }
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
        }

        // gaps: ends that don't meet anything
        ctx.setFillColor(gap)
        for p in model.sketch.openEnds() {
            let v = toView(p)
            ctx.fillEllipse(in: CGRect(x: v.x - 3, y: v.y - 3, width: 6, height: 6))
        }

        // shape being drawn
        if let cur = model.sketchCursor, !points.isEmpty {
            ctx.setStrokeColor(preview)
            ctx.setLineWidth(1.4)
            switch model.sketchTool {
            case .line: addSegment(ctx, Segment(points[0], cur))
            case .rectangle: Sketch.rectangle(points[0], cur).forEach { addSegment(ctx, $0) }
            case .circle:
                Sketch.circle(center: points[0], radius: points[0].distance(to: cur)).forEach { addSegment(ctx, $0) }
                ctx.strokePath()
                ctx.setLineDash(phase: 0, lengths: [3, 3])
                addSegment(ctx, Segment(points[0], cur))
            case .arc:
                if points.count == 2, let a = Sketch.arc(points[0], through: points[1], cur) { addSegment(ctx, a) }
                else { addSegment(ctx, Segment(points[0], points.count == 2 ? points[1] : cur)) }
            default: break
            }
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
            ctx.setFillColor(preview)
            for p in points {
                let v = toView(p)
                ctx.fill(CGRect(x: v.x - 2.5, y: v.y - 2.5, width: 5, height: 5))
            }
        }

        // selection window
        if case .window(let a, let b) = drag {
            let crossing = b.x < a.x
            let va = toView(a), vb = toView(b)
            let r = CGRect(x: min(va.x, vb.x), y: min(va.y, vb.y), width: abs(vb.x - va.x), height: abs(vb.y - va.y))
            let col = crossing ? c(0.2, 0.75, 0.35) : c(0.2, 0.5, 1.0)
            ctx.setFillColor(col.copy(alpha: 0.1)!)
            ctx.fill(r)
            ctx.setStrokeColor(col)
            ctx.setLineWidth(1)
            if crossing { ctx.setLineDash(phase: 0, lengths: [4, 3]) }
            ctx.stroke(r)
            ctx.setLineDash(phase: 0, lengths: [])
        }

        // snap marker
        if let cur = model.sketchCursor, (model.sketchTool != .select && model.sketchTool != .trim) || isMoving {
            let v = toView(cur)
            ctx.setStrokeColor(c(1.0, 0.75, 0.1))
            ctx.setLineWidth(1.5)
            let r: CGFloat = 6
            switch model.sketchSnapKind {
            case .end: ctx.stroke(CGRect(x: v.x - r, y: v.y - r, width: 2 * r, height: 2 * r))
            case .mid:
                ctx.move(to: CGPoint(x: v.x, y: v.y + r)); ctx.addLine(to: CGPoint(x: v.x - r, y: v.y - r))
                ctx.addLine(to: CGPoint(x: v.x + r, y: v.y - r)); ctx.closePath(); ctx.strokePath()
            case .center: ctx.strokeEllipse(in: CGRect(x: v.x - r, y: v.y - r, width: 2 * r, height: 2 * r))
            case .intersection:
                ctx.move(to: CGPoint(x: v.x - r, y: v.y - r)); ctx.addLine(to: CGPoint(x: v.x + r, y: v.y + r))
                ctx.move(to: CGPoint(x: v.x - r, y: v.y + r)); ctx.addLine(to: CGPoint(x: v.x + r, y: v.y - r)); ctx.strokePath()
            case .grid:
                ctx.move(to: CGPoint(x: v.x - 4, y: v.y)); ctx.addLine(to: CGPoint(x: v.x + 4, y: v.y))
                ctx.move(to: CGPoint(x: v.x, y: v.y - 4)); ctx.addLine(to: CGPoint(x: v.x, y: v.y + 4)); ctx.strokePath()
            case .none: break
            }
        }
    }

    private var isMoving: Bool { if case .move = drag { return true }; return false }

    private func addSegment(_ ctx: CGContext, _ s: Segment) {
        ctx.move(to: toView(s.p0))
        if s.isArc, s.arcGeom.radius * scale < 1e6 {
            let g = s.arcGeom
            // a true arc, smooth at any zoom (y is up in this view, so counter-clockwise = clockwise: false)
            ctx.addArc(center: toView(g.center), radius: g.radius * scale, startAngle: g.startAngle,
                       endAngle: g.startAngle + g.sweep, clockwise: g.sweep < 0)
        } else {
            ctx.addLine(to: toView(s.p1))
        }
    }
}
