import WinSDK
import Foundation
import CAMCore

/// Canvas of the drawing editor: one part on its own, in its own coordinates (mm). Port of SketchNSView.
final class SketchCanvas: Window {
    let model: AppModel
    private var tracker: Tracker?

    /// points per mm, and where mm (0,0) is (points, y up)
    var scale: Double = 2
    var offset = Vec2(60, 60)
    private var lastFit = -1
    private var lastShift = 0
    private var toolForPoints: SketchTool = .select

    /// Points clicked so far for the shape being drawn.
    private(set) var points: [Vec2] = [] {
        didSet { if model.sketchPointCount != points.count { model.sketchPointCount = points.count } }
    }
    private var hover: Int?

    private enum Drag {
        case none
        case pan(start: Vec2, startOffset: Vec2, moved: Bool)
        case window(start: Vec2, current: Vec2)
        case pendingMove(startPt: Vec2, base: Vec2, copy: Bool)
        case move(base: Vec2, current: Vec2, copy: Bool)
    }
    private var drag = Drag.none
    private var cursor: HCURSOR? = Cursors.arrow
    private var trackingLeave = false
    var swallowAltRelease = false

    static let className = "PCCSketchCanvas"

    init(model: AppModel, parent: HWND?) {
        self.model = model
        super.init()
        Window.register(Self.className, style: UINT(CS_DBLCLKS))
        create(className: Self.className, style: dw(WS_CHILD) | dw(WS_CLIPSIBLINGS) | dw(WS_TABSTOP), parent: parent)
        tracker = Tracker { [weak self] in self?.observe() }
    }

    private func observe() {
        _ = model.sketch
        _ = model.sketchSelection
        _ = model.snapOptions
        _ = model.sketchInput
        _ = model.editingDrawingID
        if model.sketchShiftEvent != lastShift {
            lastShift = model.sketchShiftEvent
            offset = offset + model.sketchLastShift * scale
        }
        if model.sketchFitRequest != lastFit, clientSize(hwnd).w > 10 { lastFit = model.sketchFitRequest; fit() }
        if model.sketchTool != toolForPoints { points = []; toolForPoints = model.sketchTool }
        invalidate()
    }

    var sizePt: (w: Double, h: Double) {
        let (w, h) = clientSize(hwnd)
        return (Double(w) / DPI.scale, Double(h) / DPI.scale)
    }

    func fit() {
        var r = model.sketch.bounds
        if r.isEmpty { r = Rect(minX: 0, minY: 0, maxX: 100, maxY: 100) }
        r = r.expanded(by: Swift.max(5, 0.08 * Swift.max(r.width, r.height)))
        let (w, h) = sizePt
        let a = SceneRenderer.fit(r, width: w, height: h, margin: 30)
        scale = a.a
        offset = Vec2(a.tx, a.ty)
        lastShift = model.sketchShiftEvent
        invalidate()
    }

    func toPt(_ l: LPARAM) -> Vec2 { Vec2(Double(xParam(l)) / DPI.scale, sizePt.h - Double(yParam(l)) / DPI.scale) }
    func toMM(_ p: Vec2) -> Vec2 { Vec2((p.x - offset.x) / scale, (p.y - offset.y) / scale) }
    func toView(_ v: Vec2) -> Vec2 { Vec2(v.x * scale + offset.x, v.y * scale + offset.y) }
    func toClient(_ mm: Vec2) -> (Int, Int) {
        let p = toView(mm)
        return (Int((p.x * DPI.scale).rounded()), Int(((sizePt.h - p.y) * DPI.scale).rounded()))
    }

    /// Snap radius and pick tolerance in mm (8 and 6 points).
    private var snapRadius: Double { 8 / scale }
    private var pickTolerance: Double { 6 / scale }

    private func snapped(_ p: Vec2, excludingSelection: Bool = false) -> (Vec2, Sketch.SnapKind) {
        let r = model.sketch.snap(p, radius: snapRadius, options: model.snapOptions,
                                  excluding: excludingSelection ? model.sketchSelection : [])
        return (r.point, r.kind)
    }

    /// Shift held: keep the new point level, upright or at 45° from the last one.
    private func ortho(_ p: Vec2, from last: Vec2?) -> Vec2 {
        guard let last, shiftDown else { return p }
        let d = p - last
        let a = (atan2(d.y, d.x) / (.pi / 4)).rounded() * (.pi / 4)
        let len = d.dot(Vec2(cos(a), sin(a)))
        return last + Vec2(cos(a), sin(a)) * len
    }

    // MARK: Mouse

    private func mouseDown(_ p: Vec2, clicks: Int) {
        SetFocus(hwnd)
        SetCapture(hwnd)
        let raw = toMM(p)
        let alt = altDown
        if alt { swallowAltRelease = true }
        switch model.sketchTool {
        case .select:
            if let i = model.sketch.hit(raw, tolerance: pickTolerance) {
                if clicks == 2 {
                    model.sketchSelection = model.sketch.connected(to: i)
                    return
                }
                if shiftDown {
                    if model.sketchSelection.contains(i) { model.sketchSelection.remove(i) } else { model.sketchSelection.insert(i) }
                    return
                }
                if !model.sketchSelection.contains(i) { model.sketchSelection = [i] }
                // drag from a snapped point of the selection so moves can land exactly
                let base = snapped(raw).0
                drag = .pendingMove(startPt: p, base: base, copy: alt)
            } else {
                if !shiftDown { model.sketchSelection = [] }
                drag = .window(start: raw, current: raw)
            }
        case .trim:
            var s = model.sketch
            if s.trim(at: raw, tolerance: pickTolerance) { model.commitSketch(s) } else { beep() }
        default:
            if clicks == 2, model.sketchTool == .line { points = []; invalidate(); return }
            let q = ortho(snapped(raw).0, from: points.last)
            addPoint(q)
        }
    }

    private func mouseDragged(_ p: Vec2) {
        let raw = toMM(p)
        switch drag {
        case .none: break
        case .pan(let start, let so, _):
            offset = so + (p - start)
            drag = .pan(start: start, startOffset: so, moved: true)
        case .window(let start, _):
            drag = .window(start: start, current: raw)
        case .pendingMove(let startPt, let base, let copy):
            if startPt.distance(to: p) > 3 {
                drag = .move(base: base, current: ortho(snapped(raw, excludingSelection: !copy).0, from: base), copy: copy)
                setCursor(Cursors.sizeAll)
            }
        case .move(let base, _, let copy):
            let q = ortho(snapped(raw, excludingSelection: !copy).0, from: base)
            drag = .move(base: base, current: q, copy: copy)
            model.sketchCursor = q
        }
        invalidate()
    }

    private func mouseUp() {
        ReleaseCapture()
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
            setCursor(Cursors.arrow)
        default: break
        }
        drag = .none
        invalidate()
    }

    private func mouseMoved(_ p: Vec2) {
        let raw = toMM(p)
        let tool = model.sketchTool
        if tool == .select || tool == .trim {
            hover = model.sketch.hit(raw, tolerance: pickTolerance)
            model.sketchCursor = raw
            model.sketchSnapKind = .none
            setCursor(tool == .trim && hover != nil ? Cursors.hand : Cursors.arrow)
        } else {
            hover = nil
            let s = snapped(raw)
            let q = ortho(s.0, from: points.last)
            model.sketchCursor = q
            model.sketchSnapKind = q == s.0 ? s.1 : .none
            setCursor(Cursors.cross)
        }
        invalidate()
    }

    private func setCursor(_ c: HCURSOR?) { cursor = c; SetCursor(c) }

    private func zoom(by f: Double, at p: Vec2) {
        let before = toMM(p)
        scale = Swift.min(Swift.max(scale * f, 0.02), 2000)
        offset = Vec2(p.x - before.x * scale, p.y - before.y * scale)
        invalidate()
    }

    // MARK: Drawing shapes

    /// Adds a clicked or typed point to the shape being drawn; saves the shape when it is complete.
    func addPoint(_ q: Vec2) {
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
                else { beep() }
                points = []
            } else { points.append(q) }
        default: break
        }
        invalidate()
    }

    func finishShape() {
        points = []
        invalidate()
    }

    // MARK: Keyboard

    private func keyDown(_ vk: Int32) -> Bool {
        if ctrlDown { return false }
        switch vk {
        case VK_ESCAPE:
            if !model.sketchInput.isEmpty { model.sketchInput = "" }
            else if !points.isEmpty { finishShape() }
            else if !model.sketchSelection.isEmpty { model.sketchSelection = [] }
            else { model.sketchTool = .select }
            return true
        case VK_DELETE, VK_BACK:
            if !model.sketchInput.isEmpty { model.sketchInput.removeLast() } else { model.sketchDelete() }
            return true
        case VK_RETURN:
            if !model.sketchInput.isEmpty { applyTypedInput() } else { finishShape() }
            return true
        case VK_LEFT, VK_RIGHT, VK_UP, VK_DOWN:
            let step = shiftDown ? 10.0 : 1.0
            let d: Vec2 = [VK_LEFT: Vec2(-step, 0), VK_RIGHT: Vec2(step, 0), VK_DOWN: Vec2(0, -step), VK_UP: Vec2(0, step)][vk]!
            model.sketchMove(by: d, copy: false)
            return true
        default:
            return false
        }
    }

    /// Typed characters: coordinates while drawing, else tool keys.
    private func char(_ c: Character) {
        if model.sketchTool != .select && model.sketchTool != .trim, "0123456789.,-@".contains(c) {
            model.sketchInput.append(c)
            return
        }
        guard model.sketchInput.isEmpty else { beep(); return }
        switch String(c).lowercased() {
        case "v", "s": model.sketchTool = .select
        case "l": model.sketchTool = .line
        case "r": model.sketchTool = .rectangle
        case "c": model.sketchTool = .circle
        case "a": model.sketchTool = .arc
        case "t": model.sketchTool = .trim
        case "f": fit()
        default: break
        }
    }

    private func applyTypedInput() {
        let circleCentre = model.sketchTool == .circle ? points.first : nil
        let last = model.sketchTool == .rectangle ? points.first : points.last
        if let q = model.pointFromTypedInput(model.sketchInput, last: last, cursor: model.sketchCursor, circleCentre: circleCentre) {
            model.sketchInput = ""
            addPoint(q)
        } else {
            beep()
        }
    }

    // MARK: Painting

    private func paint() {
        guard let hwnd else { return }
        paintBuffered(hwnd) { ctx, w, h in self.draw(ctx, w, h) }
    }

    private var isMoving: Bool { if case .move = drag { return true }; return false }

    private func draw(_ ctx: GdiCanvas, _ width: Double, _ height: Double) {
        let dark = Theme.dark
        func c(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> RGBA { RGBA(r, g, b, a) }
        let bg = dark ? c(0.13, 0.14, 0.15) : c(1, 1, 1)
        let gridMinor = dark ? c(1, 1, 1, 0.04) : c(0, 0, 0, 0.04)
        let gridMajor = dark ? c(1, 1, 1, 0.09) : c(0, 0, 0, 0.09)
        let selected = dark ? c(1.0, 0.8, 0.2) : c(0.95, 0.55, 0.0)
        let preview = dark ? c(0.4, 0.8, 1.0) : c(0.0, 0.45, 0.9)
        let gap = c(0.95, 0.2, 0.2)
        let layerColors = dark
            ? [c(0.85, 0.87, 0.9), c(0.75, 0.55, 1.0), c(0.35, 0.85, 0.5), c(1.0, 0.6, 0.3), c(0.4, 0.75, 1.0)]
            : [c(0.15, 0.17, 0.2), c(0.5, 0.2, 0.8), c(0.05, 0.55, 0.2), c(0.85, 0.4, 0.0), c(0.0, 0.45, 0.85)]

        ctx.setFill(bg)
        ctx.fill(Rect(minX: 0, minY: 0, maxX: width, maxY: height))

        // grid: lines at least 12 pt apart, every 5th or 10th one stronger
        let lo = toMM(Vec2(0, 0)), hi = toMM(Vec2(width, height))
        var step = 1.0
        for s in [0.1, 0.2, 0.5, 1, 2, 5, 10, 20, 50, 100, 200, 500, 1000] where s * scale >= 12 { step = s; break }
        let majorEvery = [1, 10, 100, 1000].contains(step) || step == 0.1 ? 10 : 5
        func gridLines(major: Bool) {
            var x = (lo.x / step).rounded(.down) * step
            while x <= hi.x {
                let isMajor = Int((x / step).rounded()) % majorEvery == 0
                if isMajor == major { ctx.line(toView(Vec2(x, lo.y)), toView(Vec2(x, hi.y))) }
                x += step
            }
            var y = (lo.y / step).rounded(.down) * step
            while y <= hi.y {
                let isMajor = Int((y / step).rounded()) % majorEvery == 0
                if isMajor == major { ctx.line(toView(Vec2(lo.x, y)), toView(Vec2(hi.x, y))) }
                y += step
            }
        }
        ctx.setLineWidth(1)
        ctx.setStroke(gridMinor); gridLines(major: false); ctx.strokePath()
        ctx.setStroke(gridMajor); gridLines(major: true); ctx.strokePath()
        // origin
        let o = toView(.zero)
        ctx.setLineWidth(1.5)
        ctx.setStroke(c(0.9, 0.25, 0.25, 0.8))
        ctx.line(o, o + Vec2(30, 0)); ctx.strokePath()
        ctx.setStroke(c(0.25, 0.75, 0.35, 0.8))
        ctx.line(o, o + Vec2(0, 30)); ctx.strokePath()

        // geometry
        let layers = model.sketch.layers
        var moving: Affine?
        if case .move(let base, let current, let copy) = drag, !copy { moving = .translation(current - base) }
        for (i, it) in model.sketch.items.enumerated() {
            let isSel = model.sketchSelection.contains(i)
            if isSel, moving != nil { continue }      // drawn at the new place below
            let li = layers.firstIndex(of: it.layer) ?? 0
            ctx.setStroke(isSel ? selected : layerColors[li % layerColors.count])
            ctx.setLineWidth(isSel ? 2.4 : (i == hover ? 2.4 : 1.3))
            addSegment(ctx, it.seg)
            ctx.strokePath()
        }

        // move / copy preview
        if case .move(let base, let current, _) = drag {
            let m = Affine.translation(current - base)
            ctx.setStroke(preview)
            ctx.setLineWidth(1.6)
            ctx.setDash([5, 4])
            for i in model.sketchSelection where model.sketch.items.indices.contains(i) {
                for s in model.sketch.items[i].seg.transformed(m) { addSegment(ctx, s) }
            }
            ctx.strokePath()
            ctx.setDash([])
        }

        // gaps: ends that don't meet anything
        ctx.setFill(gap)
        for p in model.sketch.openEnds() {
            let v = toView(p)
            ctx.fillEllipse(in: Rect(minX: v.x - 3, minY: v.y - 3, maxX: v.x + 3, maxY: v.y + 3))
        }

        // shape being drawn
        if let cur = model.sketchCursor, !points.isEmpty {
            ctx.setStroke(preview)
            ctx.setLineWidth(1.4)
            switch model.sketchTool {
            case .line: addSegment(ctx, Segment(points[0], cur))
            case .rectangle: Sketch.rectangle(points[0], cur).forEach { addSegment(ctx, $0) }
            case .circle:
                Sketch.circle(center: points[0], radius: points[0].distance(to: cur)).forEach { addSegment(ctx, $0) }
                ctx.strokePath()
                ctx.setDash([3, 3])
                addSegment(ctx, Segment(points[0], cur))
            case .arc:
                if points.count == 2, let a = Sketch.arc(points[0], through: points[1], cur) { addSegment(ctx, a) }
                else { addSegment(ctx, Segment(points[0], points.count == 2 ? points[1] : cur)) }
            default: break
            }
            ctx.strokePath()
            ctx.setDash([])
            ctx.setFill(preview)
            for p in points {
                let v = toView(p)
                ctx.fill(Rect(minX: v.x - 2.5, minY: v.y - 2.5, maxX: v.x + 2.5, maxY: v.y + 2.5))
            }
        }

        // selection window
        if case .window(let a, let b) = drag {
            let crossing = b.x < a.x
            let va = toView(a), vb = toView(b)
            let r = Rect(minX: min(va.x, vb.x), minY: min(va.y, vb.y), maxX: max(va.x, vb.x), maxY: max(va.y, vb.y))
            let col = crossing ? c(0.2, 0.75, 0.35) : c(0.2, 0.5, 1.0)
            ctx.setFill(col.with(alpha: 0.1))
            ctx.fill(r)
            ctx.setStroke(col)
            ctx.setLineWidth(1)
            if crossing { ctx.setDash([4, 3]) }
            ctx.stroke(r)
            ctx.setDash([])
        }

        // snap marker
        if let cur = model.sketchCursor, (model.sketchTool != .select && model.sketchTool != .trim) || isMoving {
            let v = toView(cur)
            ctx.setStroke(c(1.0, 0.75, 0.1))
            ctx.setLineWidth(1.5)
            let r = 6.0
            switch model.sketchSnapKind {
            case .end: ctx.stroke(Rect(minX: v.x - r, minY: v.y - r, maxX: v.x + r, maxY: v.y + r))
            case .mid:
                ctx.move(to: Vec2(v.x, v.y + r)); ctx.line(to: Vec2(v.x - r, v.y - r))
                ctx.line(to: Vec2(v.x + r, v.y - r)); ctx.closePath(); ctx.strokePath()
            case .center: ctx.strokeEllipse(in: Rect(minX: v.x - r, minY: v.y - r, maxX: v.x + r, maxY: v.y + r))
            case .intersection:
                ctx.line(Vec2(v.x - r, v.y - r), Vec2(v.x + r, v.y + r))
                ctx.line(Vec2(v.x - r, v.y + r), Vec2(v.x + r, v.y - r)); ctx.strokePath()
            case .grid:
                ctx.line(Vec2(v.x - 4, v.y), Vec2(v.x + 4, v.y))
                ctx.line(Vec2(v.x, v.y - 4), Vec2(v.x, v.y + 4)); ctx.strokePath()
            case .none: break
            }
        }
    }

    private func addSegment(_ ctx: GdiCanvas, _ s: Segment) {
        ctx.move(to: toView(s.p0))
        if s.isArc, s.arcGeom.radius * scale < 1e6 {
            let g = s.arcGeom
            ctx.arc(center: toView(g.center), radius: g.radius * scale, start: g.startAngle, sweep: g.sweep)
        } else {
            ctx.line(to: toView(s.p1))
        }
    }

    // MARK: Messages

    override func handle(_ msg: UINT, _ w: WPARAM, _ l: LPARAM) -> LRESULT? {
        switch Int32(msg) {
        case WM_PAINT:
            paint()
            return 0
        case WM_ERASEBKGND:
            return 1
        case WM_SIZE:
            if lastFit != model.sketchFitRequest, clientSize(hwnd).w > 10 { lastFit = model.sketchFitRequest; fit() }
            invalidate()
            return 0
        case WM_SHOWWINDOW where w != 0:
            UI.async { if let h = self.hwnd, IsWindowVisible(h) { SetFocus(h) } }
            return nil
        case WM_LBUTTONDOWN:
            mouseDown(toPt(l), clicks: 1)
            return 0
        case WM_LBUTTONDBLCLK:
            mouseDown(toPt(l), clicks: 2)
            return 0
        case WM_LBUTTONUP:
            mouseUp()
            return 0
        case WM_RBUTTONDOWN, WM_MBUTTONDOWN:
            SetFocus(hwnd)
            SetCapture(hwnd)
            drag = .pan(start: toPt(l), startOffset: offset, moved: false)
            return 0
        case WM_RBUTTONUP:
            ReleaseCapture()
            // a right-click without dragging ends the shape being drawn
            if case .pan(_, _, let moved) = drag, !moved { finishShape() }
            drag = .none
            return 0
        case WM_MBUTTONUP:
            ReleaseCapture()
            drag = .none
            return 0
        case WM_MOUSEMOVE:
            if !trackingLeave {
                var tme = TRACKMOUSEEVENT(cbSize: DWORD(MemoryLayout<TRACKMOUSEEVENT>.size), dwFlags: DWORD(TME_LEAVE), hwndTrack: hwnd, dwHoverTime: 0)
                TrackMouseEvent(&tme)
                trackingLeave = true
            }
            if case .none = drag { mouseMoved(toPt(l)) } else { mouseDragged(toPt(l)) }
            return 0
        case WM_MOUSELEAVE:
            trackingLeave = false
            model.sketchCursor = nil
            hover = nil
            invalidate()
            return 0
        case WM_CAPTURECHANGED:
            if case .pan = drag { drag = .none }
            return 0
        case WM_MOUSEWHEEL:
            var sp = POINT(x: LONG(xParam(l)), y: LONG(yParam(l)))
            ScreenToClient(hwnd, &sp)
            let p = Vec2(Double(sp.x) / DPI.scale, sizePt.h - Double(sp.y) / DPI.scale)
            let d = Double(wheelDelta(w)) / 120
            if w & WPARAM(MK_SHIFT) != 0 { offset = offset + Vec2(d * 40, 0); invalidate() } else { zoom(by: pow(1.2, d), at: p) }
            return 0
        case WM_MOUSEHWHEEL:
            offset = offset - Vec2(Double(wheelDelta(w)) / 120 * 40, 0)
            invalidate()
            return 0
        case WM_SETCURSOR:
            if loword(WPARAM(UInt(bitPattern: Int(l)))) == Int(HTCLIENT) { SetCursor(cursor); return 1 }
            return nil
        case WM_GETDLGCODE:
            return LRESULT(DLGC_WANTALLKEYS | DLGC_WANTARROWS | DLGC_WANTCHARS)
        case WM_KEYDOWN:
            return keyDown(Int32(w)) ? 0 : nil
        case WM_CHAR:
            if !ctrlDown, w >= 32, let u = Unicode.Scalar(UInt32(w)) { char(Character(u)) }
            return 0
        case WM_SYSKEYUP where Int32(w) == VK_MENU && swallowAltRelease:
            swallowAltRelease = false
            return 0
        default:
            return nil
        }
    }
}
