import Foundation
import CoreGraphics
import CoreText

/// Dimensions drawn over the parts to check sizes: each part's overall width and height (along the part's own
/// axes, so a rotated part still shows its true size), the diameter of every round hole and the size of other
/// cut-outs. Only drawn, never stored in the job or sent to the post processor.
extension SceneRenderer {

    /// One part's dimensions, in millimetres and drawing coordinates (before placing on the sheet).
    public struct PartDimensions: Equatable, Sendable {
        public struct Hole: Equatable, Sendable {
            public var center: Vec2
            /// Diameter for a round hole; nil for any other shape.
            public var diameter: Double?
            public var size: Vec2
        }
        public var width: Double
        public var height: Double
        public var holes: [Hole]
    }

    /// The dimensions shown for a drawing: overall size, and every closed contour inside the outline.
    public static func dimensions(of d: Drawing) -> PartDimensions {
        let closed = d.contours.map(\.polyline).filter { $0.closed && $0.segmentCount > 0 }
        // The outline is the contour with the largest bounding box; the other closed contours are cut-outs.
        let outerIndex = closed.indices.max { closed[$0].bounds.width * closed[$0].bounds.height
                                            < closed[$1].bounds.width * closed[$1].bounds.height }
        var holes: [PartDimensions.Hole] = []
        for (i, pl) in closed.enumerated() where i != outerIndex {
            let b = pl.bounds
            if pl.isCircle, let g = pl.segments.first?.arcGeom {
                holes.append(.init(center: g.center, diameter: 2 * g.radius, size: Vec2(b.width, b.height)))
            } else {
                holes.append(.init(center: b.center, diameter: nil, size: Vec2(b.width, b.height)))
            }
        }
        return PartDimensions(width: d.bounds.width, height: d.bounds.height, holes: holes)
    }

    /// A length in the job's units: up to 2 decimals in mm, 3 in inches, without trailing zeros.
    public static func formatDimension(_ mm: Double, units: Units) -> String {
        let v = mm / units.factor
        var s = String(format: units == .mm ? "%.2f" : "%.3f", v)
        while s.contains(".") && (s.hasSuffix("0") || s.hasSuffix(".")) { s.removeLast() }
        return s == "-0" ? "0" : s
    }

    func drawDimensions(_ ctx: CGContext, _ pal: Palette) {
        let color = pal.dimension
        // With parts selected only those are dimensioned, so a full sheet stays readable.
        let placements = options.selected.isEmpty ? project.placements
                                                  : project.placements.filter { options.selected.contains($0.id) }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setLineDash(phase: 0, lengths: [])
        ctx.textMatrix = .identity
        let units = project.units
        for p in placements {
            guard let d = project.drawing(p.drawingID), d.bounds.width > 0 || d.bounds.height > 0 else { continue }
            let m = p.transform(for: d.bounds)
            let dims = Self.dimensions(of: d)
            let off = 22 / scale           // dimension line distance from the part, in mm (22 px on screen)
            let gap = 3 / scale            // gap between the part and an extension line
            let w = dims.width, h = dims.height

            // Overall width, below the part; overall height, to its right (in the part's own frame).
            linearDimension(ctx, from: Vec2(0, 0), to: Vec2(w, 0), side: Vec2(0, -1), offset: off, gap: gap,
                            m: m, text: Self.formatDimension(w, units: units), color: color, pal: pal)
            linearDimension(ctx, from: Vec2(w, 0), to: Vec2(w, h), side: Vec2(1, 0), offset: off, gap: gap,
                            m: m, text: Self.formatDimension(h, units: units), color: color, pal: pal)

            // Holes: a diameter on a leader for round ones, width × height inside the others.
            for hole in dims.holes {
                let c = view.apply(m.apply(hole.center))
                if let dia = hole.diameter {
                    let r = dia / 2 * scale
                    let dir = Vec2(1, 1).normalized
                    let a = c + dir * r, b = c + dir * (r + 14)
                    ctx.setStrokeColor(color)
                    ctx.setLineWidth(0.8)
                    ctx.move(to: CGPoint(x: a.x, y: a.y)); ctx.addLine(to: CGPoint(x: b.x, y: b.y))
                    ctx.addLine(to: CGPoint(x: b.x + 6, y: b.y))
                    ctx.strokePath()
                    drawLabel(ctx, "\u{2300}" + Self.formatDimension(dia, units: units), at: b + Vec2(8, 0),
                              anchor: .left, color: color, pal: pal)
                } else {
                    let text = Self.formatDimension(hole.size.x, units: units) + " \u{00D7} " + Self.formatDimension(hole.size.y, units: units)
                    drawLabel(ctx, text, at: c, anchor: .center, color: color, pal: pal)
                }
            }
        }
    }

    /// A dimension between two points of a part: extension lines, a line with arrowheads `offset` away on `side`,
    /// and the value in the middle. Points and side are in drawing coordinates; `m` places them on the sheet.
    func linearDimension(_ ctx: CGContext, from a: Vec2, to b: Vec2, side: Vec2, offset: Double, gap: Double,
                         m: Affine, text: String, color: CGColor, pal: Palette) {
        let da = view.apply(m.apply(a + side * offset)), db = view.apply(m.apply(b + side * offset))
        let ga = view.apply(m.apply(a + side * gap)), gb = view.apply(m.apply(b + side * gap))
        let ea = view.apply(m.apply(a + side * (offset + gap))), eb = view.apply(m.apply(b + side * (offset + gap)))
        ctx.setStrokeColor(color)
        ctx.setLineWidth(0.8)
        ctx.move(to: CGPoint(x: ga.x, y: ga.y)); ctx.addLine(to: CGPoint(x: ea.x, y: ea.y))
        ctx.move(to: CGPoint(x: gb.x, y: gb.y)); ctx.addLine(to: CGPoint(x: eb.x, y: eb.y))
        ctx.move(to: CGPoint(x: da.x, y: da.y)); ctx.addLine(to: CGPoint(x: db.x, y: db.y))
        ctx.strokePath()
        let dir = db - da
        guard dir.length > 1e-6 else { return }
        let u = dir.normalized
        for (tip, d) in [(da, u), (db, u * -1)] {
            let l = tip + d * 7 + d.leftPerp * 2.5, r = tip + d * 7 + d.rightPerp * 2.5
            ctx.setFillColor(color)
            ctx.move(to: CGPoint(x: tip.x, y: tip.y))
            ctx.addLine(to: CGPoint(x: l.x, y: l.y)); ctx.addLine(to: CGPoint(x: r.x, y: r.y))
            ctx.closePath(); ctx.fillPath()
        }
        drawLabel(ctx, text, at: (da + db) * 0.5, anchor: .center, color: color, pal: pal)
    }

    enum LabelAnchor { case center, left }

    /// Upright text on a small plate of the sheet's colour, so it reads over lines and the grid.
    func drawLabel(_ ctx: CGContext, _ s: String, at p: Vec2, anchor: LabelAnchor, color: CGColor, pal: Palette) {
        let font = CTFontCreateWithName("Helvetica" as CFString, 11, nil)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: attrs))
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let width = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
        let x = anchor == .center ? p.x - width / 2 : p.x
        let y = p.y - (ascent - descent) / 2
        ctx.setFillColor(pal.sheet)
        ctx.fill(CGRect(x: x - 2, y: y - descent - 1, width: width + 4, height: ascent + descent + 2))
        ctx.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(line, ctx)
    }
}
