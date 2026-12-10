import Foundation

/// sRGB colour with alpha, 0…1.
public struct RGBA: Hashable, Sendable {
    public var r, g, b, a: Double
    public init(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) { self.r = r; self.g = g; self.b = b; self.a = a }
    public func with(alpha: Double) -> RGBA { RGBA(r, g, b, alpha) }
}

/// The few drawing calls the scene and editor renderers need. Coordinates are device units with y up
/// (CoreGraphics on the Mac; the Windows GDI+ canvas flips its world transform to match).
/// Implementations keep a current path like CoreGraphics: `move`/`line`/`arc` add to it and
/// `strokePath`/`fillPath` draw and clear it.
public protocol Canvas2D {
    func setStroke(_ c: RGBA)
    func setFill(_ c: RGBA)
    func setLineWidth(_ w: Double)
    /// Dash pattern in device units; empty = solid.
    func setDash(_ lengths: [Double])
    func move(to p: Vec2)
    func line(to p: Vec2)
    /// Adds an arc (radians, positive sweep = counter-clockwise), joined to the current point by a line.
    func arc(center: Vec2, radius: Double, start: Double, sweep: Double)
    func closePath()
    func strokePath()
    func fillPath()
    func fill(_ r: Rect)
    func stroke(_ r: Rect)
    func fillEllipse(in r: Rect)
    func strokeEllipse(in r: Rect)
}

public extension Canvas2D {
    func line(_ a: Vec2, _ b: Vec2) { move(to: a); line(to: b) }
}

#if canImport(CoreGraphics)
import CoreGraphics

/// `Canvas2D` on a CoreGraphics context (the Mac app and `pcc --png`).
public struct CGCanvas: Canvas2D {
    public let ctx: CGContext
    public init(_ ctx: CGContext) { self.ctx = ctx }

    private func cg(_ c: RGBA) -> CGColor { CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a) }
    private func pt(_ p: Vec2) -> CGPoint { CGPoint(x: p.x, y: p.y) }
    private func rect(_ r: Rect) -> CGRect { CGRect(x: r.minX, y: r.minY, width: r.width, height: r.height) }

    public func setStroke(_ c: RGBA) { ctx.setStrokeColor(cg(c)) }
    public func setFill(_ c: RGBA) { ctx.setFillColor(cg(c)) }
    public func setLineWidth(_ w: Double) { ctx.setLineWidth(CGFloat(w)) }
    public func setDash(_ lengths: [Double]) { ctx.setLineDash(phase: 0, lengths: lengths.map { CGFloat($0) }) }
    public func move(to p: Vec2) { ctx.move(to: pt(p)) }
    public func line(to p: Vec2) { ctx.addLine(to: pt(p)) }
    public func arc(center: Vec2, radius: Double, start: Double, sweep: Double) {
        ctx.addArc(center: pt(center), radius: CGFloat(radius), startAngle: CGFloat(start),
                   endAngle: CGFloat(start + sweep), clockwise: sweep < 0)
    }
    public func closePath() { ctx.closePath() }
    public func strokePath() { ctx.strokePath() }
    public func fillPath() { ctx.fillPath() }
    public func fill(_ r: Rect) { ctx.fill(rect(r)) }
    public func stroke(_ r: Rect) { ctx.stroke(rect(r)) }
    public func fillEllipse(in r: Rect) { ctx.fillEllipse(in: rect(r)) }
    public func strokeEllipse(in r: Rect) { ctx.strokeEllipse(in: rect(r)) }
}
#endif
