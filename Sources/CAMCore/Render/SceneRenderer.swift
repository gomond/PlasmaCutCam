import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Draws sheet, parts and toolpaths on a `Canvas2D`. Shared by the Mac and Windows canvases and the CLI preview.
public struct SceneRenderer {
    public struct Options {
        public var showParts = true
        public var showToolpaths = true
        public var showRapids = true
        public var showDirection = true
        public var showLeads = true
        /// Dimensions over the parts (see DimensionOverlay): view only, never saved or cut.
        public var showDimensions = false
        public var dark = true
        public var selected: Set<UUID> = []
        /// Lead-in editing: leads always shown, bigger pierce points.
        public var editLeads = false
        /// Simulation: number of fully finished cuts, length done in the current cut, torch position.
        public var simCutIndex: Int? = nil
        public var simCutDone: Double = 0
        public var simTorch: Vec2? = nil
        public var simTorchOn = false
        public init() {}
    }

    public struct Palette {
        var background, sheet, sheetEdge, grid, part, partSelected, cut, hole, mark, lead, rapid, pierce, done, torch, punch: RGBA
        var dimension: RGBA
        static func make(dark: Bool) -> Palette {
            func c(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> RGBA { RGBA(r, g, b, a) }
            if dark {
                return Palette(background: c(0.11, 0.12, 0.13), sheet: c(0.20, 0.22, 0.24), sheetEdge: c(0.45, 0.48, 0.5),
                               grid: c(1, 1, 1, 0.05), part: c(0.75, 0.78, 0.8), partSelected: c(1.0, 0.8, 0.2),
                               cut: c(0.25, 0.85, 0.45), hole: c(0.35, 0.75, 1.0), mark: c(0.75, 0.55, 1.0),
                               lead: c(1.0, 0.6, 0.2), rapid: c(1.0, 0.3, 0.3, 0.7), pierce: c(1.0, 0.3, 0.3),
                               done: c(1.0, 0.95, 0.4), torch: c(1, 1, 1), punch: c(1.0, 0.4, 0.8),
                               dimension: c(0.4, 0.85, 0.95))
            }
            return Palette(background: c(0.93, 0.94, 0.95), sheet: c(1, 1, 1), sheetEdge: c(0.5, 0.5, 0.55),
                           grid: c(0, 0, 0, 0.05), part: c(0.35, 0.37, 0.4), partSelected: c(0.9, 0.55, 0.0),
                           cut: c(0.05, 0.6, 0.2), hole: c(0.0, 0.45, 0.85), mark: c(0.5, 0.2, 0.8),
                           lead: c(0.95, 0.45, 0.0), rapid: c(0.85, 0.1, 0.1, 0.6), pierce: c(0.85, 0.1, 0.1),
                           done: c(0.9, 0.5, 0.0), torch: c(0, 0, 0), punch: c(0.85, 0.1, 0.6),
                           dimension: c(0.0, 0.45, 0.55))
        }
    }

    public var project: Project
    public var toolpath: Toolpath
    /// Maps millimetres to device coordinates (y-up device space).
    public var view: Affine
    public var options: Options

    public init(project: Project, toolpath: Toolpath, view: Affine, options: Options) {
        self.project = project; self.toolpath = toolpath; self.view = view; self.options = options
    }

    var scale: Double { view.maxScale }

    #if canImport(CoreGraphics)
    public func draw(in ctx: CGContext, size: CGSize) {
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        draw(on: CGCanvas(ctx), width: Double(size.width), height: Double(size.height))
    }
    #endif

    /// Draws the whole scene; `width` × `height` is the device area to clear (y up).
    public func draw(on ctx: some Canvas2D, width: Double, height: Double) {
        let pal = Palette.make(dark: options.dark)
        ctx.setFill(pal.background)
        ctx.fill(Rect(minX: 0, minY: 0, maxX: width, maxY: height))

        // sheet
        let s0 = view.apply(.zero), s1 = view.apply(Vec2(project.sheet.width, project.sheet.height))
        let sheetRect = Rect(minX: Swift.min(s0.x, s1.x), minY: Swift.min(s0.y, s1.y), maxX: Swift.max(s0.x, s1.x), maxY: Swift.max(s0.y, s1.y))
        ctx.setFill(pal.sheet)
        ctx.fill(sheetRect)
        drawGrid(ctx, pal)
        ctx.setStroke(pal.sheetEdge)
        ctx.setLineWidth(1)
        ctx.stroke(sheetRect)
        // origin marker
        ctx.setStroke(pal.pierce)
        ctx.setLineWidth(1.5)
        ctx.move(to: Vec2(s0.x, s0.y)); ctx.line(to: Vec2(s0.x + 30, s0.y))
        ctx.move(to: Vec2(s0.x, s0.y)); ctx.line(to: Vec2(s0.x, s0.y + 30))
        ctx.strokePath()

        if options.showParts {
            for p in project.placements {
                guard let d = project.drawing(p.drawingID) else { continue }
                let m = p.transform(for: d.bounds)
                let sel = options.selected.contains(p.id)
                ctx.setStroke(sel ? pal.partSelected : pal.part)
                ctx.setLineWidth(sel ? 1.6 : 0.8)
                for c in d.contours {
                    addPath(ctx, c.polyline.transformed(m))
                }
                ctx.strokePath()
                if sel {
                    let bb = p.placedBounds(for: d.bounds)
                    let a = view.apply(bb.min), b = view.apply(bb.max)
                    ctx.setDash([4, 4])
                    ctx.setLineWidth(1)
                    ctx.stroke(Rect(minX: Swift.min(a.x, b.x), minY: Swift.min(a.y, b.y), maxX: Swift.max(a.x, b.x), maxY: Swift.max(a.y, b.y)).expanded(by: 4))
                    ctx.setDash([])
                }
            }
        }

        if options.showToolpaths { drawToolpaths(ctx, pal) }
        if options.showDimensions { drawDimensions(ctx, pal) }
    }

    func drawToolpaths(_ ctx: some Canvas2D, _ pal: Palette) {
        var pos = Vec2.zero
        let simIndex = options.simCutIndex
        for (k, cut) in toolpath.cuts.enumerated() {
            if options.showRapids {
                ctx.setStroke(pal.rapid)
                ctx.setLineWidth(0.8)
                ctx.setDash([3, 4])
                let a = view.apply(pos), b = view.apply(cut.pierce)
                ctx.move(to: Vec2(a.x, a.y)); ctx.line(to: Vec2(b.x, b.y))
                ctx.strokePath()
                ctx.setDash([])
            }
            pos = cut.end

            if cut.kind == .punch {
                let p = view.apply(cut.pierce)
                ctx.setStroke(pal.punch)
                ctx.setLineWidth(1.2)
                ctx.strokeEllipse(in: Rect(minX: p.x - 4, minY: p.y - 4, maxX: p.x + 4, maxY: p.y + 4))
                ctx.move(to: Vec2(p.x - 6, p.y)); ctx.line(to: Vec2(p.x + 6, p.y))
                ctx.move(to: Vec2(p.x, p.y - 6)); ctx.line(to: Vec2(p.x, p.y + 6))
                ctx.strokePath()
                continue
            }

            let segs = cut.path.segments
            let mainColor = cut.kind == .mark ? pal.mark : (cut.isHole ? pal.hole : pal.cut)
            for (i, s) in segs.enumerated() {
                let isLead = i < cut.leadInSegments || i >= segs.count - cut.leadOutSegments
                if isLead && !(options.showLeads || options.editLeads) { continue }
                ctx.setStroke(isLead ? pal.lead : mainColor)
                ctx.setLineWidth(isLead ? 1.0 : 1.3)
                addSegment(ctx, s, move: true)
                ctx.strokePath()
            }
            // pierce point
            let pp = view.apply(cut.pierce)
            let pr: Double = options.editLeads ? 4 : 2.5
            ctx.setFill(pal.pierce)
            ctx.fillEllipse(in: Rect(minX: pp.x - pr, minY: pp.y - pr, maxX: pp.x + pr, maxY: pp.y + pr))
            if cut.leadEdited {
                // moved by the user: ring (red when the moved lead-in is on the part side or crosses it)
                ctx.setStroke(cut.leadProblem ? pal.pierce : pal.lead)
                ctx.setLineWidth(cut.leadProblem ? 2 : 1.2)
                ctx.strokeEllipse(in: Rect(minX: pp.x - pr - 3, minY: pp.y - pr - 3, maxX: pp.x + pr + 3, maxY: pp.y + pr + 3))
            }

            // direction arrow at middle of main contour
            if options.showDirection, segs.count > cut.leadInSegments {
                let mainLen = cut.path.length
                let pt = cut.path.point(atDistance: mainLen * 0.4)
                let loc = cut.path.location(atDistance: mainLen * 0.4)
                let tan = cut.path.segment(loc.index).tangent(at: loc.t)
                drawArrow(ctx, at: pt, dir: tan, color: mainColor)
            }

            // simulation overlay
            if let si = simIndex {
                if k < si {
                    ctx.setStroke(pal.done)
                    ctx.setLineWidth(2.2)
                    addPath(ctx, cut.path)
                    ctx.strokePath()
                } else if k == si && options.simCutDone > 0 {
                    ctx.setStroke(pal.done)
                    ctx.setLineWidth(2.2)
                    addPath(ctx, cut.path.prefix(length: options.simCutDone))
                    ctx.strokePath()
                }
            }
        }
        if let simIndex, simIndex >= 0 {
            for cut in toolpath.cuts.prefix(simIndex) where cut.kind == .punch {
                let p = view.apply(cut.pierce)
                ctx.setFill(pal.done)
                ctx.fillEllipse(in: Rect(minX: p.x - 3, minY: p.y - 3, maxX: p.x + 3, maxY: p.y + 3))
            }
        }
        if let t = options.simTorch {
            let p = view.apply(t)
            ctx.setStroke(options.simTorchOn ? pal.done : pal.torch)
            ctx.setLineWidth(1.5)
            ctx.strokeEllipse(in: Rect(minX: p.x - 7, minY: p.y - 7, maxX: p.x + 7, maxY: p.y + 7))
            ctx.move(to: Vec2(p.x - 11, p.y)); ctx.line(to: Vec2(p.x + 11, p.y))
            ctx.move(to: Vec2(p.x, p.y - 11)); ctx.line(to: Vec2(p.x, p.y + 11))
            ctx.strokePath()
            if options.simTorchOn {
                ctx.setFill(pal.done)
                ctx.fillEllipse(in: Rect(minX: p.x - 3, minY: p.y - 3, maxX: p.x + 3, maxY: p.y + 3))
            }
        }
    }

    func drawGrid(_ ctx: some Canvas2D, _ pal: Palette) {
        // grid every 10/50/100 mm depending on zoom
        let steps: [Double] = [1, 5, 10, 50, 100, 500]
        guard let step = steps.first(where: { $0 * scale >= 14 }) else { return }
        ctx.setStroke(pal.grid)
        ctx.setLineWidth(1)
        var x = 0.0
        while x <= project.sheet.width + 1e-9 {
            let a = view.apply(Vec2(x, 0)), b = view.apply(Vec2(x, project.sheet.height))
            ctx.move(to: Vec2(a.x, a.y)); ctx.line(to: Vec2(b.x, b.y))
            x += step
        }
        var y = 0.0
        while y <= project.sheet.height + 1e-9 {
            let a = view.apply(Vec2(0, y)), b = view.apply(Vec2(project.sheet.width, y))
            ctx.move(to: Vec2(a.x, a.y)); ctx.line(to: Vec2(b.x, b.y))
            y += step
        }
        ctx.strokePath()
    }

    func drawArrow(_ ctx: some Canvas2D, at p: Vec2, dir: Vec2, color: RGBA) {
        let c = view.apply(p)
        let d = view.applyVector(dir).normalized
        let size = 7.0
        let tip = c + d * size * 0.6
        let l = c - d * size * 0.6 + d.leftPerp * size * 0.5
        let r = c - d * size * 0.6 + d.rightPerp * size * 0.5
        ctx.setFill(color)
        ctx.move(to: Vec2(tip.x, tip.y))
        ctx.line(to: Vec2(l.x, l.y))
        ctx.line(to: Vec2(r.x, r.y))
        ctx.closePath()
        ctx.fillPath()
    }

    func addPath(_ ctx: some Canvas2D, _ pl: Polyline) {
        let segs = pl.segments
        guard let first = segs.first else { return }
        let a = view.apply(first.p0)
        ctx.move(to: Vec2(a.x, a.y))
        for s in segs { addSegment(ctx, s, move: false) }
        if pl.closed { ctx.closePath() }
    }

    func addSegment(_ ctx: some Canvas2D, _ s: Segment, move: Bool) {
        if move {
            let a = view.apply(s.p0)
            ctx.move(to: Vec2(a.x, a.y))
        }
        if s.isArc {
            let g = s.arcGeom
            let r = g.radius * scale
            if r * abs(g.sweep) < 2 || r > 1e6 {
                let b = view.apply(s.p1)
                ctx.line(to: Vec2(b.x, b.y))
                return
            }
            // view is a similarity (possibly with y flip) – approximate by flattening for robustness
            let pts = s.discretize(tolerance: Swift.max(0.25 / scale, 1e-4))
            for p in pts.dropFirst() {
                let q = view.apply(p)
                ctx.line(to: Vec2(q.x, q.y))
            }
        } else {
            let b = view.apply(s.p1)
            ctx.line(to: Vec2(b.x, b.y))
        }
    }

    /// View transform that fits a rectangle (mm) into a pixel size with a margin.
    public static func fit(_ r: Rect, width: Double, height: Double, margin: Double = 20) -> Affine {
        let w = Swift.max(r.width, 1), h = Swift.max(r.height, 1)
        let s = Swift.min((width - 2 * margin) / w, (height - 2 * margin) / h)
        let ox = (width - w * s) / 2 - r.minX * s
        let oy = (height - h * s) / 2 - r.minY * s
        return Affine(a: s, b: 0, c: 0, d: s, tx: ox, ty: oy)
    }

    #if canImport(CoreGraphics)
    public static func fit(_ r: Rect, in size: CGSize, margin: Double = 20) -> Affine {
        fit(r, width: Double(size.width), height: Double(size.height), margin: margin)
    }
    #endif
}
