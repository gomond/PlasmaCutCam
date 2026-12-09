import Foundation

public struct Vertex: Codable, Hashable, Sendable {
    public var p: Vec2
    /// Bulge of the segment that starts at this vertex.
    public var bulge: Double
    public init(_ p: Vec2, _ bulge: Double = 0) { self.p = p; self.bulge = bulge }
}

/// A chain of line/arc segments, open or closed.
public struct Polyline: Codable, Hashable, Sendable {
    public var vertices: [Vertex]
    public var closed: Bool

    public init(vertices: [Vertex], closed: Bool) {
        self.vertices = vertices
        self.closed = closed
    }

    public init(points: [Vec2], closed: Bool) {
        self.vertices = points.map { Vertex($0, 0) }
        self.closed = closed
    }

    /// Builds a polyline from connected segments. For closed polylines the last segment
    /// is expected to end at the first segment's start.
    public init(segments: [Segment], closed: Bool) {
        var v = segments.map { Vertex($0.p0, $0.bulge) }
        if !closed, let last = segments.last { v.append(Vertex(last.p1, 0)) }
        self.vertices = v
        self.closed = closed
    }

    public var segmentCount: Int {
        closed ? (vertices.count >= 2 ? vertices.count : 0) : Swift.max(0, vertices.count - 1)
    }

    public func segment(_ i: Int) -> Segment {
        let a = vertices[i]
        let b = vertices[(i + 1) % vertices.count]
        return Segment(a.p, b.p, a.bulge)
    }

    public var segments: [Segment] { (0..<segmentCount).map(segment) }

    public var startPoint: Vec2 { vertices.first?.p ?? .zero }
    public var endPoint: Vec2 {
        if closed { return startPoint }
        return vertices.last?.p ?? .zero
    }

    public var length: Double { segments.reduce(0) { $0 + $1.length } }

    public var signedArea: Double {
        guard closed, vertices.count >= 2 else { return 0 }
        var a = 0.0
        for s in segments {
            a += s.p0.cross(s.p1) * 0.5
            if s.isArc {
                let g = s.arcGeom
                a += 0.5 * g.radius * g.radius * (g.sweep - sin(g.sweep))
            }
        }
        return a
    }

    public var isCCW: Bool { signedArea > 0 }

    public var bounds: Rect {
        var r = Rect.empty
        for s in segments { r = r.union(s.bounds) }
        if segmentCount == 0, let v = vertices.first { r.include(v.p) }
        return r
    }

    public func reversed() -> Polyline {
        if segmentCount == 0 { return self }
        return Polyline(segments: segments.reversed().map { $0.reversed }, closed: closed)
    }

    public func transformed(_ m: Affine) -> Polyline {
        if segmentCount == 0 { return Polyline(points: vertices.map { m.apply($0.p) }, closed: closed) }
        var segs: [Segment] = []
        for s in segments { segs.append(contentsOf: s.transformed(m)) }
        return Polyline(segments: segs, closed: closed)
    }

    /// Flattened points (closed polylines do not repeat the first point).
    public func discretized(tolerance: Double = 0.01) -> [Vec2] {
        var pts: [Vec2] = []
        for s in segments {
            let d = s.discretize(tolerance: tolerance)
            if pts.isEmpty { pts.append(contentsOf: d) } else { pts.append(contentsOf: d.dropFirst()) }
        }
        if pts.isEmpty, let v = vertices.first { pts.append(v.p) }
        if closed, pts.count > 1, pts.first! == pts.last! { pts.removeLast() }
        return pts
    }

    public func distance(to p: Vec2) -> Double {
        var best = Double.infinity
        for s in segments { best = Swift.min(best, s.distance(to: p)) }
        return best
    }

    /// Closest location on the polyline: (segment index, parameter, point).
    public func closestLocation(to p: Vec2) -> (index: Int, t: Double, point: Vec2) {
        var best = (0, 0.0, startPoint)
        var bestD = Double.infinity
        for (i, s) in segments.enumerated() {
            let t = s.closestParam(to: p)
            let q = s.point(at: t)
            let d = q.distance(to: p)
            if d < bestD { bestD = d; best = (i, t, q) }
        }
        return best
    }

    /// Arc length from the start of the polyline to a location (segment index, parameter).
    public func distance(alongTo index: Int, t: Double) -> Double {
        guard segmentCount > 0 else { return 0 }
        var d = 0.0
        for i in 0..<Swift.min(index, segmentCount) { d += segment(i).length }
        return d + segment(Swift.min(index, segmentCount - 1)).length * clamp01(t)
    }

    /// Point and tangent at arc-length distance from start.
    public func location(atDistance dist: Double) -> (index: Int, t: Double) {
        var remaining = dist
        let segs = segments
        for (i, s) in segs.enumerated() {
            let l = s.length
            if remaining <= l || i == segs.count - 1 {
                return (i, l > 0 ? clamp01(remaining / l) : 0)
            }
            remaining -= l
        }
        return (0, 0)
    }

    public func point(atDistance dist: Double) -> Vec2 {
        let loc = location(atDistance: dist)
        guard segmentCount > 0 else { return startPoint }
        return segment(loc.index).point(at: loc.t)
    }

    /// Open polyline covering the first `len` units of travel.
    public func prefix(length len: Double) -> Polyline {
        var out: [Segment] = []
        var remaining = len
        for s in segments {
            if remaining <= 1e-12 { break }
            let l = s.length
            if l <= remaining {
                out.append(s); remaining -= l
            } else {
                out.append(s.sub(0, remaining / l)); remaining = 0
            }
        }
        if out.isEmpty { return Polyline(points: [startPoint], closed: false) }
        return Polyline(segments: out, closed: false)
    }

    /// Returns the closed polyline re-started at the given location.
    public func restarted(at index: Int, t: Double) -> Polyline {
        guard closed, segmentCount > 0 else { return self }
        let segs = segments
        let n = segs.count
        var out: [Segment] = []
        let s = segs[index]
        if t < 1 - 1e-9 { out.append(t > 1e-9 ? s.sub(t, 1) : s) }
        for k in 1..<n { out.append(segs[(index + k) % n]) }
        if t > 1e-9 { out.append(t < 1 - 1e-9 ? s.sub(0, t) : s) }
        return Polyline(segments: out, closed: true)
    }

    /// Removes zero-length segments and snaps endpoints together.
    public func cleaned(eps: Double = 1e-7) -> Polyline {
        let segs = segments.filter { $0.chordLength > eps }
        guard !segs.isEmpty else { return Polyline(vertices: Array(vertices.prefix(1)), closed: closed) }
        var fixed = segs
        for i in 1..<fixed.count { fixed[i].p0 = fixed[i - 1].p1 }
        if closed { fixed[fixed.count - 1].p1 = fixed[0].p0 }
        return Polyline(segments: fixed, closed: closed)
    }

    /// Point in polygon test (closed polylines). Uses a flattened copy.
    public func contains(_ p: Vec2) -> Bool {
        PolygonMath.contains(discretized(tolerance: 0.01), p)
    }

    public var isCircle: Bool {
        guard closed, segmentCount >= 2 else { return false }
        let segs = segments
        guard segs.allSatisfy({ $0.isArc }) else { return false }
        let g0 = segs[0].arcGeom
        return segs.allSatisfy {
            let g = $0.arcGeom
            return g.center.distance(to: g0.center) < 1e-4 && abs(g.radius - g0.radius) < 1e-4
        }
    }
}

public enum PolygonMath {
    /// Even-odd point in polygon test.
    public static func contains(_ poly: [Vec2], _ p: Vec2) -> Bool {
        var inside = false
        var j = poly.count - 1
        for i in 0..<poly.count {
            let a = poly[i], b = poly[j]
            if (a.y > p.y) != (b.y > p.y) {
                let x = (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x
                if p.x < x { inside.toggle() }
            }
            j = i
        }
        return inside
    }

    public static func bounds(_ pts: [Vec2]) -> Rect {
        var r = Rect.empty
        for p in pts { r.include(p) }
        return r
    }
}
