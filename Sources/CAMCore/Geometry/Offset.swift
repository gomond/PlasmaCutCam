import Foundation

/// Arc-preserving offset of closed line/arc polylines.
///
/// Algorithm (same idea as the "cavalier contours" approach):
///  1. offset every segment, join gaps with arcs (convex corners) or straight connectors (concave corners)
///  2. split the raw offset at all of its self-intersections
///  3. keep only the pieces that are at least |d| away from the original contour
///  4. stitch the surviving pieces back into closed loops
public enum Offsetter {
    static let pointTol = 1e-6

    /// Offsets a closed polyline. Positive distance = to the left of travel direction
    /// (inside for counter-clockwise contours). Returns zero or more closed loops.
    public static func offset(_ input: Polyline, by d: Double) -> [Polyline] {
        guard input.closed else { return [input] }
        if abs(d) < 1e-9 { return [input] }
        let pl = input.cleaned(eps: 1e-7)
        let segs = pl.segments
        guard segs.count >= 2 || (segs.count == 1 && segs[0].isArc) else { return [] }
        let n = segs.count
        let origArea = pl.signedArea
        if abs(origArea) < 1e-12 { return [] }

        // 1. raw offset segments
        var offs: [Segment] = []
        offs.reserveCapacity(n)
        for s in segs {
            if let o = s.offset(d) {
                offs.append(o)
            } else {
                let a = s.p0 + s.tangent(at: 0).leftPerp * d
                let b = s.p1 + s.tangent(at: 1).leftPerp * d
                offs.append(Segment(a, b, 0))
            }
        }

        var raw: [Segment] = []
        raw.reserveCapacity(n * 2)
        for i in 0..<n {
            let A = offs[i], B = offs[(i + 1) % n]
            raw.append(A)
            if A.p1.distance(to: B.p0) > pointTol {
                let V = segs[i].p1
                let t1 = segs[i].tangent(at: 1), t2 = segs[(i + 1) % n].tangent(at: 0)
                let cr = t1.cross(t2)
                let parallel = abs(cr) < 1e-9
                let convex = parallel ? t1.dot(t2) < 0 : cr * d < 0
                if convex {
                    let a = A.p1 - V, b = B.p0 - V
                    var sweep = atan2(a.cross(b), a.dot(b))
                    if parallel { sweep = d > 0 ? -.pi : .pi }
                    raw.append(Segment(A.p1, B.p0, tan(sweep / 4)))
                } else {
                    raw.append(Segment(A.p1, B.p0, 0))
                }
            }
        }
        raw = raw.filter { $0.chordLength > 1e-10 }
        let m = raw.count
        guard m >= 2 else { return [] }

        // 2. self intersections
        let boxes = raw.map { $0.bounds.expanded(by: 1e-6) }
        var positions: [Double] = []
        for i in 0..<m {
            for j in (i + 1)..<m {
                guard boxes[i].intersects(boxes[j]) else { continue }
                for (ti, tj) in Segment.intersections(raw[i], raw[j]) {
                    let p = raw[i].point(at: ti)
                    if j == i + 1 && p.distance(to: raw[i].p1) < pointTol { continue }
                    if i == 0 && j == m - 1 && p.distance(to: raw[i].p0) < pointTol { continue }
                    positions.append(globalPos(i, ti, m))
                    positions.append(globalPos(j, tj, m))
                }
            }
        }

        let absD = abs(d)
        let tol = absD * 1e-4 + 1e-6
        let origBoxes = segs.map { $0.bounds }
        func farEnough(_ p: Vec2) -> Bool {
            let limit = absD - tol
            for (k, s) in segs.enumerated() {
                if origBoxes[k].distance(to: p) >= limit { continue }
                if s.distance(to: p) < limit { return false }
            }
            return true
        }

        func finalize(_ loops: [Polyline]) -> [Polyline] {
            loops.compactMap { loop in
                let c = loop.cleaned(eps: 1e-7)
                let a = c.signedArea
                guard a * origArea > 0, abs(a) > 1e-9 else { return nil }
                return c
            }
        }

        if positions.isEmpty {
            // Whole raw loop is valid or invalid.
            for s in raw where !farEnough(s.point(at: 0.5)) { return [] }
            return finalize([Polyline(segments: raw, closed: true)])
        }

        // 3. split into slices between consecutive intersection positions
        positions.sort()
        var uniq: [Double] = []
        for p in positions {
            if let last = uniq.last {
                let pa = pointAt(raw, last, m), pb = pointAt(raw, p, m)
                if pa.distance(to: pb) < pointTol && abs(p - last) < 0.5 { continue }
            }
            uniq.append(p)
        }
        if uniq.count > 1 {
            let pa = pointAt(raw, uniq.first!, m), pb = pointAt(raw, uniq.last!, m)
            if pa.distance(to: pb) < pointTol && (uniq.first! + Double(m) - uniq.last!) < 0.5 { uniq.removeLast() }
        }

        var slices: [[Segment]] = []
        for k in 0..<uniq.count {
            let from = uniq[k]
            var to = k + 1 < uniq.count ? uniq[k + 1] : uniq[0] + Double(m)
            if uniq.count == 1 { to = from + Double(m) }
            let pieces = extract(raw, from: from, to: to, m: m)
            if pieces.isEmpty { continue }
            var ok = true
            for piece in pieces {
                if !farEnough(piece.point(at: 0.5)) { ok = false; break }
                if piece.length > absD && (!farEnough(piece.point(at: 0.25)) || !farEnough(piece.point(at: 0.75))) {
                    ok = false; break
                }
            }
            if ok { slices.append(pieces) }
        }

        // 4. stitch
        let joinTol = 1e-4
        var used = Array(repeating: false, count: slices.count)
        var loops: [Polyline] = []
        for s in 0..<slices.count where !used[s] {
            used[s] = true
            var chain = slices[s]
            let start = chain[0].p0
            var guardCount = 0
            while chain.last!.p1.distance(to: start) > joinTol && guardCount <= slices.count {
                guardCount += 1
                let end = chain.last!.p1
                var best = -1
                var bestD = joinTol
                for k in 0..<slices.count where !used[k] {
                    let dd = slices[k][0].p0.distance(to: end)
                    if dd < bestD { bestD = dd; best = k }
                }
                if best < 0 { break }
                used[best] = true
                var next = slices[best]
                next[0].p0 = end
                chain.append(contentsOf: next)
            }
            if chain.last!.p1.distance(to: start) <= joinTol {
                chain[chain.count - 1].p1 = start
                loops.append(Polyline(segments: chain, closed: true))
            }
        }
        return finalize(loops)
    }

    private static func globalPos(_ i: Int, _ t: Double, _ m: Int) -> Double {
        if t >= 1 - 1e-12 { return Double((i + 1) % m) }
        return Double(i) + Swift.max(0, t)
    }

    private static func pointAt(_ raw: [Segment], _ pos: Double, _ m: Int) -> Vec2 {
        let p = pos.truncatingRemainder(dividingBy: Double(m))
        let i = Swift.min(m - 1, Int(p.rounded(.down)))
        return raw[i].point(at: p - Double(i))
    }

    /// Segments between two global positions (to > from, may wrap past m).
    private static func extract(_ raw: [Segment], from: Double, to: Double, m: Int) -> [Segment] {
        var out: [Segment] = []
        var pos = from
        var guardCount = 0
        while pos < to - 1e-12 && guardCount <= m + 1 {
            guardCount += 1
            let base = pos.rounded(.down)
            let i = Int(base) % m
            let t0 = pos - base
            let segEnd = base + 1
            let t1 = Swift.min(to, segEnd) - base
            if t1 - t0 > 1e-12 {
                let piece = (t0 <= 1e-12 && t1 >= 1 - 1e-12) ? raw[i] : raw[i].sub(t0, t1)
                if piece.chordLength > 1e-10 || piece.isArc { out.append(piece) }
            }
            pos = segEnd
        }
        // snap joints
        if out.count > 1 { for k in 1..<out.count { out[k].p0 = out[k - 1].p1 } }
        return out
    }
}
