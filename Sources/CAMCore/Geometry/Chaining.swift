import Foundation

/// Joins loose segments (from DXF LINE/ARC entities etc.) into continuous contours.
public enum Chainer {
    /// - Parameters:
    ///   - pieces: open polylines (each one already internally connected)
    ///   - tolerance: maximum gap that is treated as connected
    /// - Returns: chained polylines; closed when the chain returns to its start.
    public static func chain(_ pieces: [Polyline], tolerance: Double) -> [Polyline] {
        let items = pieces.filter { $0.segmentCount > 0 }
        guard !items.isEmpty else { return [] }
        let cell = Swift.max(tolerance * 2, 1e-6)

        struct Key: Hashable { let x: Int; let y: Int }
        func key(_ p: Vec2) -> Key { Key(x: Int((p.x / cell).rounded(.down)), y: Int((p.y / cell).rounded(.down))) }

        // endpoint index: (item, isEnd)
        var grid: [Key: [(Int, Bool)]] = [:]
        for (i, it) in items.enumerated() {
            grid[key(it.startPoint), default: []].append((i, false))
            grid[key(it.endPoint), default: []].append((i, true))
        }
        var used = Array(repeating: false, count: items.count)

        func findNear(_ p: Vec2) -> (Int, Bool)? {
            let k = key(p)
            var best: (Int, Bool)?
            var bestD = tolerance
            for dx in -1...1 {
                for dy in -1...1 {
                    guard let list = grid[Key(x: k.x + dx, y: k.y + dy)] else { continue }
                    for (idx, isEnd) in list where !used[idx] {
                        let q = isEnd ? items[idx].endPoint : items[idx].startPoint
                        let d = q.distance(to: p)
                        if d <= bestD { bestD = d; best = (idx, isEnd) }
                    }
                }
            }
            return best
        }

        var result: [Polyline] = []
        for i in 0..<items.count where !used[i] {
            used[i] = true
            var segs = items[i].segments
            // extend forward
            while let (j, isEnd) = findNear(segs.last!.p1) {
                if segs.first!.p0.distance(to: segs.last!.p1) <= tolerance && segs.count > 1 { break }
                used[j] = true
                var add = isEnd ? items[j].reversed().segments : items[j].segments
                add[0].p0 = segs.last!.p1
                segs.append(contentsOf: add)
            }
            // extend backward
            while segs.first!.p0.distance(to: segs.last!.p1) > tolerance, let (j, isEnd) = findNear(segs.first!.p0) {
                used[j] = true
                var add = isEnd ? items[j].segments : items[j].reversed().segments
                add[add.count - 1].p1 = segs.first!.p0
                segs.insert(contentsOf: add, at: 0)
            }
            let isClosed = segs.first!.p0.distance(to: segs.last!.p1) <= tolerance &&
                (segs.count > 1 || segs[0].isArc)
            if isClosed {
                segs[segs.count - 1].p1 = segs[0].p0
                result.append(Polyline(segments: segs, closed: true))
            } else {
                result.append(Polyline(segments: segs, closed: false))
            }
        }
        return result
    }

    /// Nesting depth of each closed contour (0 = outermost). Open contours get depth -1.
    public static func nestingDepths(_ contours: [Polyline]) -> (depth: [Int], parent: [Int?]) {
        let n = contours.count
        var depth = Array(repeating: 0, count: n)
        var parent = Array(repeating: Int?.none, count: n)
        let flat: [[Vec2]] = contours.map { $0.closed ? $0.discretized(tolerance: 0.02) : [] }
        let boxes = flat.map { PolygonMath.bounds($0) }
        let areas = contours.map { abs($0.signedArea) }
        for i in 0..<n {
            guard contours[i].closed, !flat[i].isEmpty else { depth[i] = -1; continue }
            let probe = contours[i].segmentCount > 0 ? contours[i].segment(0).point(at: 0.5) : flat[i][0]
            var count = 0
            var bestParent: Int?
            for j in 0..<n where j != i && contours[j].closed && !flat[j].isEmpty {
                guard boxes[j].contains(boxes[i]), areas[j] > areas[i] else { continue }
                if PolygonMath.contains(flat[j], probe) {
                    count += 1
                    if bestParent == nil || areas[j] < areas[bestParent!] { bestParent = j }
                }
            }
            depth[i] = count
            parent[i] = bestParent
        }
        return (depth, parent)
    }
}
