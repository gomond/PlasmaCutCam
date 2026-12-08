import Foundation

/// Rectangular (bounding-box) nesting.
public enum Nester {
    public struct Result {
        public var placements: [Placement]
        public var unplaced: Int
        /// Fraction of the usable sheet area covered by part material (0...1).
        public var utilization: Double = 0
        public var cancelled = false
    }

    /// Lays out `quantity` copies of every drawing using the method chosen in the nest settings.
    /// `progress` receives 0...1 and returns false to cancel.
    public static func nest(_ project: Project, progress: ((Double) -> Bool)? = nil) -> Result {
        switch project.nest.method {
        case .trueShape: return TrueShapeNester.nest(project, progress: progress)
        case .rectangular: return nestRectangular(project)
        }
    }

    /// Material area of a drawing (outer areas minus holes).
    public static func materialArea(_ d: Drawing) -> Double {
        let closed = d.contours.map { $0.polyline }
        let (depth, _) = Chainer.nestingDepths(closed)
        var a = 0.0
        for (i, pl) in closed.enumerated() where pl.closed && depth[i] >= 0 {
            a += depth[i] % 2 == 0 ? abs(pl.signedArea) : -abs(pl.signedArea)
        }
        return Swift.max(0, a)
    }

    /// Bounding-box skyline packer.
    public static func nestRectangular(_ project: Project) -> Result {
        let sp = project.nest.spacing
        let margin = project.nest.margin
        let sw = project.sheet.width - 2 * margin
        let sh = project.sheet.height - 2 * margin

        struct Item { let drawing: Drawing; let w: Double; let h: Double }
        var items: [Item] = []
        for d in project.drawings {
            for _ in 0..<Swift.max(0, d.quantity) { items.append(Item(drawing: d, w: d.bounds.width, h: d.bounds.height)) }
        }
        items.sort { Swift.max($0.w, $0.h) * Swift.min($0.w, $0.h) > Swift.max($1.w, $1.h) * Swift.min($1.w, $1.h) }

        // skyline: list of (x, width, y)
        var sky: [(x: Double, w: Double, y: Double)] = [(0, sw, 0)]
        var placements: [Placement] = []
        var unplaced = 0

        func fit(_ w: Double, _ h: Double) -> (idx: Int, x: Double, y: Double)? {
            var best: (Int, Double, Double)?
            var bestScore = Double.infinity
            for i in sky.indices {
                let x = sky[i].x
                if x + w > sw + 1e-9 { break }
                var y = 0.0
                var covered = 0.0
                var j = i
                while covered < w - 1e-9 && j < sky.count {
                    y = Swift.max(y, sky[j].y)
                    covered += sky[j].w
                    j += 1
                }
                if covered < w - 1e-9 { continue }
                if y + h > sh + 1e-9 { continue }
                let score = (y + h) * 1e6 + x
                if score < bestScore { bestScore = score; best = (i, x, y) }
            }
            return best
        }

        func place(_ x: Double, _ y: Double, _ w: Double, _ h: Double) {
            let top = y + h + sp
            let right = x + w + sp
            var newSky: [(x: Double, w: Double, y: Double)] = []
            for s in sky {
                let sEnd = s.x + s.w
                if sEnd <= x || s.x >= right { newSky.append(s); continue }
                if s.x < x { newSky.append((s.x, x - s.x, s.y)) }
                if sEnd > right { newSky.append((right, sEnd - right, s.y)) }
            }
            newSky.append((x, Swift.min(right, sw) - x, top))
            newSky.sort { $0.x < $1.x }
            // merge equal heights
            var merged: [(x: Double, w: Double, y: Double)] = []
            for s in newSky where s.w > 1e-9 {
                if let last = merged.last, abs(last.y - s.y) < 1e-9, abs(last.x + last.w - s.x) < 1e-9 {
                    merged[merged.count - 1].w += s.w
                } else { merged.append(s) }
            }
            sky = merged
        }

        for it in items {
            var options: [(w: Double, h: Double, rot: Double)] = [(it.w, it.h, 0)]
            if project.nest.allows90 && abs(it.w - it.h) > 1e-6 { options.append((it.h, it.w, 90)) }
            var chosen: (x: Double, y: Double, w: Double, h: Double, rot: Double)?
            var bestTop = Double.infinity
            for o in options {
                if let f = fit(o.w, o.h) {
                    let top = f.y + o.h
                    if top < bestTop - 1e-9 { bestTop = top; chosen = (f.x, f.y, o.w, o.h, o.rot) }
                }
            }
            guard let c = chosen else { unplaced += 1; continue }
            place(c.x, c.y, c.w, c.h)
            placements.append(Placement(drawingID: it.drawing.id, position: Vec2(margin + c.x, margin + c.y), rotation: c.rot))
        }
        var used = 0.0
        for p in placements { if let d = project.drawing(p.drawingID) { used += materialArea(d) } }
        let usable = Swift.max(1, (project.sheet.width - 2 * margin) * (project.sheet.height - 2 * margin))
        return Result(placements: placements, unplaced: unplaced, utilization: used / usable)
    }

    /// A simple free spot for a newly imported part (to the right of / above existing parts).
    public static func firstFreeSpot(for bounds: Rect, in project: Project) -> Vec2 {
        let margin = project.nest.margin
        let sp = project.nest.spacing
        var occupied: [Rect] = []
        for p in project.placements {
            if let d = project.drawing(p.drawingID) { occupied.append(p.placedBounds(for: d.bounds)) }
        }
        let w = bounds.width, h = bounds.height
        let step = Swift.max(5, Swift.min(w, h) / 2)
        var y = margin
        while y + h <= project.sheet.height - margin + 1e-9 {
            var x = margin
            while x + w <= project.sheet.width - margin + 1e-9 {
                let r = Rect(minX: x, minY: y, maxX: x + w, maxY: y + h).expanded(by: sp - 1e-6)
                if let hit = occupied.first(where: { $0.intersects(r) }) {
                    x = Swift.max(x + step, hit.maxX + sp)
                    continue
                }
                return Vec2(x, y)
            }
            y += step
        }
        // no room: put it beside the sheet
        let maxX = occupied.map { $0.maxX }.max() ?? project.sheet.width
        return Vec2(Swift.max(maxX, project.sheet.width) + sp * 4, margin)
    }
}
