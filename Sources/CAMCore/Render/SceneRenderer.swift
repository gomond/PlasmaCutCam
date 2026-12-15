import Foundation
import CoreGraphics

/// Draws sheet, parts and toolpaths into a CGContext. Shared by the app canvas and the CLI preview.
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
        var background, sheet, sheetEdge, grid, part, partSelected, cut, hole, mark, lead, rapid, pierce, done, torch, punch: CGColor
        var dimension: CGColor
        static func make(dark: Bool) -> Palette {
            func c(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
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

    public func draw(in ctx: CGContext, size: CGSize) {
        let pal = Palette.make(dark: options.dark)
        ctx.setFillColor(pal.background)
        ctx.fill(CGRect(origin: .zero, size: size))
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)

        // sheet
        let s0 = view.apply(.zero), s1 = view.apply(Vec2(project.sheet.width, project.sheet.height))
        let sheetRect = CGRect(x: s0.x, y: s0.y, width: s1.x - s0.x, height: s1.y - s0.y).standardized
        ctx.setFillColor(pal.sheet)
        ctx.fill(sheetRect)
        drawGrid(ctx, pal)
        ctx.setStrokeColor(pal.sheetEdge)
        ctx.setLineWidth(1)
        ctx.stroke(sheetRect)
        // origin marker
        ctx.setStrokeColor(pal.pierce)
        ctx.setLineWidth(1.5)
        ctx.move(to: CGPoint(x: s0.x, y: s0.y)); ctx.addLine(to: CGPoint(x: s0.x + 30, y: s0.y))
        ctx.move(to: CGPoint(x: s0.x, y: s0.y)); ctx.addLine(to: CGPoint(x: s0.x, y: s0.y + 30))
        ctx.strokePath()

        if options.showParts {
            for p in project.placements {
                guard let d = project.drawing(p.drawingID) else { continue }
                let m = p.transform(for: d.bounds)
                let sel = options.selected.contains(p.id)
                ctx.setStrokeColor(sel ? pal.partSelected : pal.part)
                ctx.setLineWidth(sel ? 1.6 : 0.8)
                for c in d.contours {
                    addPath(ctx, c.polyline.transformed(m))
                }
                ctx.strokePath()
                if sel {
                    let bb = p.placedBounds(for: d.bounds)
                    let a = view.apply(bb.min), b = view.apply(bb.max)
                    ctx.setLineDash(phase: 0, lengths: [4, 4])
                    ctx.setLineWidth(1)
                    ctx.stroke(CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y).standardized.insetBy(dx: -4, dy: -4))
                    ctx.setLineDash(phase: 0, lengths: [])
                }
            }
        }

        if options.showToolpaths { drawToolpaths(ctx, pal) }
        if options.showDimensions { drawDimensions(ctx, pal) }
    }

    func drawToolpaths(_ ctx: CGContext, _ pal: Palette) {
        var pos = Vec2.zero
        let simIndex = options.simCutIndex
        for (k, cut) in toolpath.cuts.enumerated() {
            if options.showRapids {
                ctx.setStrokeColor(pal.rapid)
                ctx.setLineWidth(0.8)
                ctx.setLineDash(phase: 0, lengths: [3, 4])
                let a = view.apply(pos), b = view.apply(cut.pierce)
                ctx.move(to: CGPoint(x: a.x, y: a.y)); ctx.addLine(to: CGPoint(x: b.x, y: b.y))
                ctx.strokePath()
                ctx.setLineDash(phase: 0, lengths: [])
            }
            pos = cut.end

            if cut.kind == .punch {
                let p = view.apply(cut.pierce)
                ctx.setStrokeColor(pal.punch)
                ctx.setLineWidth(1.2)
                ctx.strokeEllipse(in: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8))
                ctx.move(to: CGPoint(x: p.x - 6, y: p.y)); ctx.addLine(to: CGPoint(x: p.x + 6, y: p.y))
                ctx.move(to: CGPoint(x: p.x, y: p.y - 6)); ctx.addLine(to: CGPoint(x: p.x, y: p.y + 6))
                ctx.strokePath()
                continue
            }

            let segs = cut.path.segments
            let mainColor = cut.kind == .mark ? pal.mark : (cut.isHole ? pal.hole : pal.cut)
            for (i, s) in segs.enumerated() {
                let isLead = i < cut.leadInSegments || i >= segs.count - cut.leadOutSegments
                if isLead && !(options.showLeads || options.editLeads) { continue }
                ctx.setStrokeColor(isLead ? pal.lead : mainColor)
                ctx.setLineWidth(isLead ? 1.0 : 1.3)
                addSegment(ctx, s, move: true)
                ctx.strokePath()
            }
            // pierce point
            let pp = view.apply(cut.pierce)
            let pr: Double = options.editLeads ? 4 : 2.5
            ctx.setFillColor(pal.pierce)
            ctx.fillEllipse(in: CGRect(x: pp.x - pr, y: pp.y - pr, width: 2 * pr, height: 2 * pr))
            if cut.leadEdited {
                // moved by the user: ring (red when the moved lead-in is on the part side or crosses it)
                ctx.setStrokeColor(cut.leadProblem ? pal.pierce : pal.lead)
                ctx.setLineWidth(cut.leadProblem ? 2 : 1.2)
                ctx.strokeEllipse(in: CGRect(x: pp.x - pr - 3, y: pp.y - pr - 3, width: 2 * pr + 6, height: 2 * pr + 6))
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
                    ctx.setStrokeColor(pal.done)
                    ctx.setLineWidth(2.2)
                    addPath(ctx, cut.path)
                    ctx.strokePath()
                } else if k == si && options.simCutDone > 0 {
                    ctx.setStrokeColor(pal.done)
                    ctx.setLineWidth(2.2)
                    addPath(ctx, cut.path.prefix(length: options.simCutDone))
                    ctx.strokePath()
                }
            }
        }
        if let simIndex, simIndex >= 0 {
            for cut in toolpath.cuts.prefix(simIndex) where cut.kind == .punch {
                let p = view.apply(cut.pierce)
                ctx.setFillColor(pal.done)
                ctx.fillEllipse(in: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6))
            }
        }
        if let t = options.simTorch {
            let p = view.apply(t)
            ctx.setStrokeColor(options.simTorchOn ? pal.done : pal.torch)
            ctx.setLineWidth(1.5)
            ctx.strokeEllipse(in: CGRect(x: p.x - 7, y: p.y - 7, width: 14, height: 14))
            ctx.move(to: CGPoint(x: p.x - 11, y: p.y)); ctx.addLine(to: CGPoint(x: p.x + 11, y: p.y))
            ctx.move(to: CGPoint(x: p.x, y: p.y - 11)); ctx.addLine(to: CGPoint(x: p.x, y: p.y + 11))
            ctx.strokePath()
            if options.simTorchOn {
                ctx.setFillColor(pal.done)
                ctx.fillEllipse(in: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6))
            }
        }
    }

    func drawGrid(_ ctx: CGContext, _ pal: Palette) {
        // grid every 10/50/100 mm depending on zoom
        let steps: [Double] = [1, 5, 10, 50, 100, 500]
        guard let step = steps.first(where: { $0 * scale >= 14 }) else { return }
        ctx.setStrokeColor(pal.grid)
        ctx.setLineWidth(1)
        var x = 0.0
        while x <= project.sheet.width + 1e-9 {
            let a = view.apply(Vec2(x, 0)), b = view.apply(Vec2(x, project.sheet.height))
            ctx.move(to: CGPoint(x: a.x, y: a.y)); ctx.addLine(to: CGPoint(x: b.x, y: b.y))
            x += step
        }
        var y = 0.0
        while y <= project.sheet.height + 1e-9 {
            let a = view.apply(Vec2(0, y)), b = view.apply(Vec2(project.sheet.width, y))
            ctx.move(to: CGPoint(x: a.x, y: a.y)); ctx.addLine(to: CGPoint(x: b.x, y: b.y))
            y += step
        }
        ctx.strokePath()
    }

    func drawArrow(_ ctx: CGContext, at p: Vec2, dir: Vec2, color: CGColor) {
        let c = view.apply(p)
        let d = view.applyVector(dir).normalized
        let size = 7.0
        let tip = c + d * size * 0.6
        let l = c - d * size * 0.6 + d.leftPerp * size * 0.5
        let r = c - d * size * 0.6 + d.rightPerp * size * 0.5
        ctx.setFillColor(color)
        ctx.move(to: CGPoint(x: tip.x, y: tip.y))
        ctx.addLine(to: CGPoint(x: l.x, y: l.y))
        ctx.addLine(to: CGPoint(x: r.x, y: r.y))
        ctx.closePath()
        ctx.fillPath()
    }

    func addPath(_ ctx: CGContext, _ pl: Polyline) {
        let segs = pl.segments
        guard let first = segs.first else { return }
        let a = view.apply(first.p0)
        ctx.move(to: CGPoint(x: a.x, y: a.y))
        for s in segs { addSegment(ctx, s, move: false) }
        if pl.closed { ctx.closePath() }
    }

    func addSegment(_ ctx: CGContext, _ s: Segment, move: Bool) {
        if move {
            let a = view.apply(s.p0)
            ctx.move(to: CGPoint(x: a.x, y: a.y))
        }
        if s.isArc {
            let g = s.arcGeom
            let r = g.radius * scale
            if r * abs(g.sweep) < 2 || r > 1e6 {
                let b = view.apply(s.p1)
                ctx.addLine(to: CGPoint(x: b.x, y: b.y))
                return
            }
            // view is a similarity (possibly with y flip) – approximate by flattening for robustness
            let pts = s.discretize(tolerance: Swift.max(0.25 / scale, 1e-4))
            for p in pts.dropFirst() {
                let q = view.apply(p)
                ctx.addLine(to: CGPoint(x: q.x, y: q.y))
            }
        } else {
            let b = view.apply(s.p1)
            ctx.addLine(to: CGPoint(x: b.x, y: b.y))
        }
    }

    /// View transform that fits a rectangle (mm) into a pixel size with a margin.
    public static func fit(_ r: Rect, in size: CGSize, margin: Double = 20) -> Affine {
        let w = Swift.max(r.width, 1), h = Swift.max(r.height, 1)
        let s = Swift.min((Double(size.width) - 2 * margin) / w, (Double(size.height) - 2 * margin) / h)
        let ox = (Double(size.width) - w * s) / 2 - r.minX * s
        let oy = (Double(size.height) - h * s) / 2 - r.minY * s
        return Affine(a: s, b: 0, c: 0, d: s, tx: ox, ty: oy)
    }
}
