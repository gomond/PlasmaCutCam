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

    /// Drops segments that repeat an earlier segment (in either direction) or an edge in `existing`.
    /// CAD exports often contain the same line twice; left in, the chainer can follow the copy back
    /// instead of closing the loop.
    public static func removingDuplicates(_ segs: [Segment], existing: [Segment] = [], tolerance: Double) -> [Segment] {
        let cell = Swift.max(tolerance * 4, 1e-6)
        struct Key: Hashable { let x: Int; let y: Int }
        func key(_ p: Vec2) -> Key { Key(x: Int((p.x / cell).rounded(.down)), y: Int((p.y / cell).rounded(.down))) }
        var grid: [Key: [Segment]] = [:]
        func same(_ a: Segment, _ b: Segment) -> Bool {
            guard a.point(at: 0.5).distance(to: b.point(at: 0.5)) <= tolerance else { return false }
            return (a.p0.distance(to: b.p0) <= tolerance && a.p1.distance(to: b.p1) <= tolerance) ||
                   (a.p0.distance(to: b.p1) <= tolerance && a.p1.distance(to: b.p0) <= tolerance)
        }
        func seen(_ s: Segment) -> Bool {
            let k = key(s.point(at: 0.5))
            for dx in -1...1 {
                for dy in -1...1 where grid[Key(x: k.x + dx, y: k.y + dy)]?.contains(where: { same(s, $0) }) == true {
                    return true
                }
            }
            return false
        }
        func add(_ s: Segment) { grid[key(s.point(at: 0.5)), default: []].append(s) }
        existing.forEach(add)
        var out: [Segment] = []
        for s in segs where s.chordLength > 1e-9 && !seen(s) {
            out.append(s)
            add(s)
        }
        return out
    }

    /// Joins open pieces into contours after removing duplicated segments.
    /// `closed` are the closed contours on the same layer (pieces lying on them are duplicates too).
    public static func chainCleaned(_ open: [Polyline], closed: [Polyline] = [], tolerance: Double) -> [Polyline] {
        let segs = removingDuplicates(open.flatMap { $0.segments }, existing: closed.flatMap { $0.segments },
                                      tolerance: tolerance)
        return chain(segs.map { Polyline(segments: [$0], closed: false) }, tolerance: tolerance).map { $0.cleaned() }
    }

    /// True when two closed contours are the same shape in the same place.
    public static func sameClosed(_ a: Polyline, _ b: Polyline, tolerance: Double) -> Bool {
        let ba = a.bounds, bb = b.bounds
        guard abs(ba.minX - bb.minX) <= tolerance, abs(ba.minY - bb.minY) <= tolerance,
              abs(ba.maxX - bb.maxX) <= tolerance, abs(ba.maxY - bb.maxY) <= tolerance,
              abs(a.length - b.length) <= tolerance else { return false }
        return abs(abs(a.signedArea) - abs(b.signedArea)) <= tolerance * Swift.max(a.length, 1)
    }

    /// Re-joins the open contours of a drawing (per layer) with duplicates removed. Returns nil when
    /// that closes nothing. `indexMap` maps old contour indices of closed contours to new ones.
    public static func repairOpen(_ contours: [Contour], tolerance: Double) -> (contours: [Contour], indexMap: [Int: Int])? {
        let open = contours.filter { !$0.polyline.closed }
        guard !open.isEmpty else { return nil }
        var out: [Contour] = []
        var map: [Int: Int] = [:]
        for (i, c) in contours.enumerated() where c.polyline.closed { map[i] = out.count; out.append(c) }
        var layers: [String] = []
        for c in open where !layers.contains(c.layer) { layers.append(c.layer) }
        var rebuilt: [Contour] = []
        for layer in layers {
            let closedHere = out.filter { $0.layer == layer }.map { $0.polyline }
            let pieces = open.filter { $0.layer == layer }.map { $0.polyline }
            for pl in chainCleaned(pieces, closed: closedHere, tolerance: tolerance) where pl.segmentCount > 0 {
                rebuilt.append(Contour(polyline: pl, layer: layer))
            }
        }
        guard rebuilt.contains(where: { $0.polyline.closed }) else { return nil }
        return (out + rebuilt, map)
    }
}
