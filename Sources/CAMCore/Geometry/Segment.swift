import Foundation

/// Circle parameters of an arc segment.
public struct ArcGeom: Sendable {
    public var center: Vec2
    public var radius: Double
    public var startAngle: Double
    /// Signed sweep in radians, positive = counter-clockwise.
    public var sweep: Double

    /// Angular distance from the start angle, measured in the direction of the sweep, in [0, 2π).
    public func angleParam(_ a: Double) -> Double {
        var d = sweep >= 0 ? a - startAngle : startAngle - a
        d = d.truncatingRemainder(dividingBy: twoPi)
        if d < 0 { d += twoPi }
        return d
    }

    public func containsAngle(_ a: Double, tol: Double = 1e-9) -> Bool {
        let d = angleParam(a)
        return d <= abs(sweep) + tol || d >= twoPi - tol
    }

    /// Parameter (0...1) for an angle; angles outside the arc snap to the nearer end.
    public func param(ofAngle a: Double) -> Double {
        let d = angleParam(a)
        let s = abs(sweep)
        if d <= s { return s > 0 ? d / s : 0 }
        return (d - s) < (twoPi - d) ? 1 : 0
    }

    public func point(atAngle a: Double) -> Vec2 { center + Vec2.polar(radius, a) }
}

/// A line or circular arc, stored in "bulge" form (like DXF LWPOLYLINE).
/// bulge = tan(sweep/4); 0 = straight line; positive = counter-clockwise arc.
public struct Segment: Hashable, Codable, Sendable {
    public var p0: Vec2
    public var p1: Vec2
    public var bulge: Double

    public init(_ p0: Vec2, _ p1: Vec2, _ bulge: Double = 0) {
        self.p0 = p0; self.p1 = p1; self.bulge = bulge
    }

    public static func line(_ a: Vec2, _ b: Vec2) -> Segment { Segment(a, b, 0) }

    public static func arc(center c: Vec2, radius r: Double, startAngle a0: Double, sweep: Double) -> Segment {
        let p0 = c + Vec2.polar(r, a0)
        let p1 = c + Vec2.polar(r, a0 + sweep)
        return Segment(p0, p1, tan(sweep / 4))
    }

    /// Arc from p0 to p1 around a known center with a given signed sweep.
    public static func arc(from p0: Vec2, to p1: Vec2, center: Vec2, sweep: Double) -> Segment {
        _ = center
        return Segment(p0, p1, tan(sweep / 4))
    }

    public var chordLength: Double { p0.distance(to: p1) }

    public var isArc: Bool { abs(bulge) * chordLength * 0.5 > 1e-8 }

    public var arcGeom: ArcGeom {
        let chord = p1 - p0
        let b = bulge
        let center = (p0 + p1) * 0.5 + chord.leftPerp * ((1 - b * b) / (4 * b))
        let r = center.distance(to: p0)
        return ArcGeom(center: center, radius: r, startAngle: (p0 - center).angle, sweep: 4 * atan(b))
    }

    public var length: Double {
        if !isArc { return chordLength }
        let g = arcGeom
        return g.radius * abs(g.sweep)
    }

    public var reversed: Segment { Segment(p1, p0, -bulge) }

    public func point(at t: Double) -> Vec2 {
        if t <= 0 { return p0 }
        if t >= 1 { return p1 }
        if !isArc { return p0 + (p1 - p0) * t }
        let g = arcGeom
        return g.center + Vec2.polar(g.radius, g.startAngle + g.sweep * t)
    }

    /// Unit tangent in the direction of travel.
    public func tangent(at t: Double) -> Vec2 {
        if !isArc { return (p1 - p0).normalized }
        let g = arcGeom
        let a = g.startAngle + g.sweep * t
        let radial = Vec2(cos(a), sin(a))
        return g.sweep > 0 ? radial.leftPerp : radial.rightPerp
    }

    public var bounds: Rect {
        var r = Rect.empty
        r.include(p0); r.include(p1)
        if isArc {
            let g = arcGeom
            for k in 0..<4 {
                let ang = Double(k) * .pi / 2
                if g.containsAngle(ang, tol: 0) { r.include(g.point(atAngle: ang)) }
            }
        }
        return r
    }

    public func closestParam(to p: Vec2) -> Double {
        if !isArc {
            let d = p1 - p0
            let l2 = d.lengthSquared
            if l2 < 1e-24 { return 0 }
            return clamp01((p - p0).dot(d) / l2)
        }
        let g = arcGeom
        let v = p - g.center
        if v.lengthSquared < 1e-24 { return 0 }
        let d = g.angleParam(v.angle)
        if d <= abs(g.sweep) { return d / abs(g.sweep) }
        return p.distance(to: p0) <= p.distance(to: p1) ? 0 : 1
    }

    public func distance(to p: Vec2) -> Double { point(at: closestParam(to: p)).distance(to: p) }

    /// Sub-segment between parameters t0 and t1 (t0 < t1).
    public func sub(_ t0: Double, _ t1: Double) -> Segment {
        let a = point(at: t0), b = point(at: t1)
        if !isArc { return Segment(a, b, 0) }
        let sw = arcGeom.sweep * (t1 - t0)
        return Segment(a, b, tan(sw / 4))
    }

    /// Offset to the left of travel direction by d (negative = right). Returns nil when an arc collapses.
    public func offset(_ d: Double) -> Segment? {
        if !isArc {
            let n = (p1 - p0).normalized.leftPerp * d
            return Segment(p0 + n, p1 + n, 0)
        }
        let g = arcGeom
        let nr = g.sweep > 0 ? g.radius - d : g.radius + d
        if nr <= 1e-7 { return nil }
        let a = g.center + (p0 - g.center).normalized * nr
        let b = g.center + (p1 - g.center).normalized * nr
        return Segment(a, b, bulge)
    }

    /// Points along the segment including both ends; arcs are flattened to the chord tolerance.
    public func discretize(tolerance tol: Double) -> [Vec2] {
        if !isArc { return [p0, p1] }
        let g = arcGeom
        let step: Double = g.radius <= tol ? .pi / 2 : 2 * acos(Swift.max(-1, 1 - tol / g.radius))
        let n = Swift.min(20000, Swift.max(1, Int(ceil(abs(g.sweep) / Swift.max(step, 1e-4)))))
        var pts = [p0]
        pts.reserveCapacity(n + 1)
        if n > 1 {
            for k in 1..<n {
                pts.append(g.point(atAngle: g.startAngle + g.sweep * Double(k) / Double(n)))
            }
        }
        pts.append(p1)
        return pts
    }

    public func transformed(_ m: Affine) -> [Segment] {
        let a = m.apply(p0), b = m.apply(p1)
        if !isArc { return [Segment(a, b, 0)] }
        if m.isSimilarity { return [Segment(a, b, m.determinant < 0 ? -bulge : bulge)] }
        let pts = discretize(tolerance: 0.005 / Swift.max(m.maxScale, 1e-9)).map(m.apply)
        return zip(pts, pts.dropFirst()).map { Segment($0, $1, 0) }
    }

    // MARK: - Intersections

    /// Intersection parameters (tOnSelf, tOnOther).
    public static func intersections(_ s: Segment, _ u: Segment) -> [(Double, Double)] {
        switch (s.isArc, u.isArc) {
        case (false, false): return lineLine(s, u)
        case (false, true): return lineArc(s, u)
        case (true, false): return lineArc(u, s).map { ($0.1, $0.0) }
        case (true, true): return arcArc(s, u)
        }
    }

    static func lineLine(_ s: Segment, _ u: Segment) -> [(Double, Double)] {
        let a0 = s.p0, r = s.p1 - s.p0
        let b0 = u.p0, q = u.p1 - u.p0
        let rl = r.length, ql = q.length
        if rl < 1e-12 || ql < 1e-12 { return [] }
        let denom = r.cross(q)
        let qp = b0 - a0
        if abs(denom) <= 1e-12 * rl * ql {
            // Parallel: only collinear overlaps matter.
            if abs(qp.cross(r)) / rl > 1e-7 { return [] }
            let rr = r.dot(r)
            let tb0 = qp.dot(r) / rr, tb1 = (u.p1 - a0).dot(r) / rr
            let lo = Swift.max(0, Swift.min(tb0, tb1)), hi = Swift.min(1, Swift.max(tb0, tb1))
            if hi < lo - 1e-9 { return [] }
            var res: [(Double, Double)] = []
            for t in (hi - lo > 1e-9 ? [lo, hi] : [lo]) {
                let p = a0 + r * t
                res.append((t, clamp01((p - b0).dot(q) / q.dot(q))))
            }
            return res
        }
        let t = qp.cross(q) / denom
        let v = qp.cross(r) / denom
        let tolT = 1e-7 / rl, tolV = 1e-7 / ql
        if t < -tolT || t > 1 + tolT || v < -tolV || v > 1 + tolV { return [] }
        return [(clamp01(t), clamp01(v))]
    }

    static func lineArc(_ l: Segment, _ arc: Segment) -> [(Double, Double)] {
        let g = arc.arcGeom
        let d = l.p1 - l.p0
        let f = l.p0 - g.center
        let A = d.dot(d)
        if A < 1e-24 { return [] }
        let B = 2 * f.dot(d)
        let C = f.dot(f) - g.radius * g.radius
        var disc = B * B - 4 * A * C
        let ll = A.squareRoot()
        if disc < 0 {
            let distLine = abs(f.cross(d)) / ll
            if distLine - g.radius > 1e-7 { return [] }
            disc = 0
        }
        let sq = disc.squareRoot()
        var ts = [(-B - sq) / (2 * A)]
        if sq / ll > 1e-9 { ts.append((-B + sq) / (2 * A)) }
        let tolT = 1e-7 / ll
        let angTol = 1e-7 / Swift.max(g.radius, 1e-9)
        var res: [(Double, Double)] = []
        for t in ts where t >= -tolT && t <= 1 + tolT {
            let tc = clamp01(t)
            let p = l.p0 + d * tc
            let ang = (p - g.center).angle
            if g.containsAngle(ang, tol: angTol) {
                res.append((tc, g.param(ofAngle: ang)))
            }
        }
        return res
    }

    static func arcArc(_ a: Segment, _ b: Segment) -> [(Double, Double)] {
        let g1 = a.arcGeom, g2 = b.arcGeom
        let dv = g2.center - g1.center
        let dist = dv.length
        let tol1 = 1e-7 / Swift.max(g1.radius, 1e-9), tol2 = 1e-7 / Swift.max(g2.radius, 1e-9)
        if dist < 1e-9 {
            if abs(g1.radius - g2.radius) > 1e-7 { return [] }
            var res: [(Double, Double)] = []
            for (pt, tb) in [(b.p0, 0.0), (b.p1, 1.0)] {
                let ang = (pt - g1.center).angle
                if g1.containsAngle(ang, tol: tol1) { res.append((g1.param(ofAngle: ang), tb)) }
            }
            for (pt, ta) in [(a.p0, 0.0), (a.p1, 1.0)] {
                let ang = (pt - g2.center).angle
                if g2.containsAngle(ang, tol: tol2) { res.append((ta, g2.param(ofAngle: ang))) }
            }
            return res
        }
        if dist > g1.radius + g2.radius + 1e-7 || dist < abs(g1.radius - g2.radius) - 1e-7 { return [] }
        let aLen = (g1.radius * g1.radius - g2.radius * g2.radius + dist * dist) / (2 * dist)
        let h = Swift.max(0, g1.radius * g1.radius - aLen * aLen).squareRoot()
        let pm = g1.center + dv * (aLen / dist)
        let perp = dv.leftPerp / dist
        let pts = h < 1e-9 ? [pm] : [pm + perp * h, pm - perp * h]
        var res: [(Double, Double)] = []
        for p in pts {
            let a1 = (p - g1.center).angle, a2 = (p - g2.center).angle
            if g1.containsAngle(a1, tol: tol1) && g2.containsAngle(a2, tol: tol2) {
                res.append((g1.param(ofAngle: a1), g2.param(ofAngle: a2)))
            }
        }
        return res
    }
}
