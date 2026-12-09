import Foundation

/// 2D vector / point. All geometry inside CAMCore is in millimetres.
public struct Vec2: Codable, Hashable, Sendable, CustomStringConvertible {
    public var x: Double
    public var y: Double

    public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }

    public static let zero = Vec2(0, 0)

    public static func + (a: Vec2, b: Vec2) -> Vec2 { Vec2(a.x + b.x, a.y + b.y) }
    public static func - (a: Vec2, b: Vec2) -> Vec2 { Vec2(a.x - b.x, a.y - b.y) }
    public static func * (a: Vec2, s: Double) -> Vec2 { Vec2(a.x * s, a.y * s) }
    public static func * (s: Double, a: Vec2) -> Vec2 { Vec2(a.x * s, a.y * s) }
    public static func / (a: Vec2, s: Double) -> Vec2 { Vec2(a.x / s, a.y / s) }
    public static prefix func - (a: Vec2) -> Vec2 { Vec2(-a.x, -a.y) }
    public static func += (a: inout Vec2, b: Vec2) { a = a + b }
    public static func -= (a: inout Vec2, b: Vec2) { a = a - b }

    public func dot(_ b: Vec2) -> Double { x * b.x + y * b.y }
    public func cross(_ b: Vec2) -> Double { x * b.y - y * b.x }
    public var lengthSquared: Double { x * x + y * y }
    public var length: Double { hypot(x, y) }
    public var normalized: Vec2 {
        let l = length
        return l > 1e-15 ? self / l : .zero
    }
    /// Rotated +90° (counter-clockwise).
    public var leftPerp: Vec2 { Vec2(-y, x) }
    /// Rotated -90° (clockwise).
    public var rightPerp: Vec2 { Vec2(y, -x) }
    public var angle: Double { atan2(y, x) }

    public func rotated(by a: Double) -> Vec2 {
        let c = cos(a), s = sin(a)
        return Vec2(x * c - y * s, x * s + y * c)
    }
    public func distance(to b: Vec2) -> Double { hypot(x - b.x, y - b.y) }
    public func isClose(to b: Vec2, tol: Double) -> Bool { distance(to: b) <= tol }
    public static func polar(_ r: Double, _ a: Double) -> Vec2 { Vec2(r * cos(a), r * sin(a)) }
    public static func lerp(_ a: Vec2, _ b: Vec2, _ t: Double) -> Vec2 { a + (b - a) * t }

    public var description: String { String(format: "(%.4f, %.4f)", x, y) }
}

/// Axis aligned rectangle.
public struct Rect: Codable, Hashable, Sendable {
    public var minX: Double
    public var minY: Double
    public var maxX: Double
    public var maxY: Double

    public init(minX: Double, minY: Double, maxX: Double, maxY: Double) {
        self.minX = minX; self.minY = minY; self.maxX = maxX; self.maxY = maxY
    }

    public static let empty = Rect(minX: .infinity, minY: .infinity, maxX: -.infinity, maxY: -.infinity)

    public var isEmpty: Bool { minX > maxX || minY > maxY }
    public var width: Double { isEmpty ? 0 : maxX - minX }
    public var height: Double { isEmpty ? 0 : maxY - minY }
    public var center: Vec2 { Vec2((minX + maxX) / 2, (minY + maxY) / 2) }
    public var min: Vec2 { Vec2(minX, minY) }
    public var max: Vec2 { Vec2(maxX, maxY) }
    public var corners: [Vec2] { [Vec2(minX, minY), Vec2(maxX, minY), Vec2(maxX, maxY), Vec2(minX, maxY)] }

    public mutating func include(_ p: Vec2) {
        minX = Swift.min(minX, p.x); minY = Swift.min(minY, p.y)
        maxX = Swift.max(maxX, p.x); maxY = Swift.max(maxY, p.y)
    }
    public func union(_ r: Rect) -> Rect {
        if r.isEmpty { return self }
        if isEmpty { return r }
        return Rect(minX: Swift.min(minX, r.minX), minY: Swift.min(minY, r.minY),
                    maxX: Swift.max(maxX, r.maxX), maxY: Swift.max(maxY, r.maxY))
    }
    public func expanded(by d: Double) -> Rect {
        Rect(minX: minX - d, minY: minY - d, maxX: maxX + d, maxY: maxY + d)
    }
    public func intersects(_ r: Rect) -> Bool {
        !(r.minX > maxX || r.maxX < minX || r.minY > maxY || r.maxY < minY)
    }
    public func contains(_ p: Vec2) -> Bool {
        p.x >= minX && p.x <= maxX && p.y >= minY && p.y <= maxY
    }
    public func contains(_ r: Rect) -> Bool {
        r.minX >= minX && r.maxX <= maxX && r.minY >= minY && r.maxY <= maxY
    }
    /// Distance from a point to the rectangle (0 if inside).
    public func distance(to p: Vec2) -> Double {
        let dx = Swift.max(minX - p.x, 0, p.x - maxX)
        let dy = Swift.max(minY - p.y, 0, p.y - maxY)
        return hypot(dx, dy)
    }
}

/// 2D affine transform: x' = a*x + c*y + tx, y' = b*x + d*y + ty
public struct Affine: Codable, Hashable, Sendable {
    public var a: Double, b: Double, c: Double, d: Double, tx: Double, ty: Double

    public init(a: Double, b: Double, c: Double, d: Double, tx: Double, ty: Double) {
        self.a = a; self.b = b; self.c = c; self.d = d; self.tx = tx; self.ty = ty
    }

    public static let identity = Affine(a: 1, b: 0, c: 0, d: 1, tx: 0, ty: 0)
    public static func translation(_ v: Vec2) -> Affine { Affine(a: 1, b: 0, c: 0, d: 1, tx: v.x, ty: v.y) }
    public static func rotation(_ angle: Double) -> Affine {
        let co = cos(angle), si = sin(angle)
        return Affine(a: co, b: si, c: -si, d: co, tx: 0, ty: 0)
    }
    public static func scale(_ sx: Double, _ sy: Double) -> Affine { Affine(a: sx, b: 0, c: 0, d: sy, tx: 0, ty: 0) }

    public func apply(_ p: Vec2) -> Vec2 { Vec2(a * p.x + c * p.y + tx, b * p.x + d * p.y + ty) }
    public func applyVector(_ v: Vec2) -> Vec2 { Vec2(a * v.x + c * v.y, b * v.x + d * v.y) }

    /// Returns the transform that applies `self` first and then `other`.
    public func then(_ o: Affine) -> Affine {
        Affine(a: o.a * a + o.c * b,
               b: o.b * a + o.d * b,
               c: o.a * c + o.c * d,
               d: o.b * c + o.d * d,
               tx: o.a * tx + o.c * ty + o.tx,
               ty: o.b * tx + o.d * ty + o.ty)
    }

    public var determinant: Double { a * d - b * c }

    /// The inverse transform (identity if the transform is degenerate).
    public var inverted: Affine {
        let det = determinant
        guard abs(det) > 1e-300 else { return .identity }
        let ia = d / det, ib = -b / det, ic = -c / det, id = a / det
        return Affine(a: ia, b: ib, c: ic, d: id, tx: -(ia * tx + ic * ty), ty: -(ib * tx + id * ty))
    }

    /// True when the transform maps circles to circles (rotation, uniform scale, mirror, translation).
    public var isSimilarity: Bool {
        let s1 = hypot(a, b), s2 = hypot(c, d)
        let ortho = abs(a * c + b * d)
        return abs(s1 - s2) <= 1e-9 * Swift.max(s1, s2) && ortho <= 1e-9 * s1 * s2
    }
    public var maxScale: Double { Swift.max(hypot(a, b), hypot(c, d)) }
}

@inline(__always) func clamp01(_ t: Double) -> Double { Swift.min(1, Swift.max(0, t)) }

public let twoPi = 2 * Double.pi
