import CGtk
import CAMCore
import Foundation

/// `Canvas2D` on Cairo. Callers draw in points with y up; the canvas flips that for Cairo (GTK
/// already works in points, so there is no scaling). Text is drawn upright with Pango.
final class CairoCanvas: Canvas2D {
    let cr: OpaquePointer
    private let height: Double
    private var fill = RGBA(0, 0, 0, 1)
    private var stroke = RGBA(0, 0, 0, 1)
    private var dash: [Double] = []

    init(_ cr: OpaquePointer, height: Double) {
        self.cr = cr
        self.height = height
        cairo_translate(cr, 0, height)
        cairo_scale(cr, 1, -1)
        cairo_set_line_cap(cr, CAIRO_LINE_CAP_ROUND)
        cairo_set_line_join(cr, CAIRO_LINE_JOIN_ROUND)
        cairo_set_line_width(cr, 1)
    }

    private func color(_ c: RGBA) { cairo_set_source_rgba(cr, c.r, c.g, c.b, c.a) }

    func setStroke(_ c: RGBA) { stroke = c }
    func setFill(_ c: RGBA) { fill = c }
    func setLineWidth(_ w: Double) { cairo_set_line_width(cr, w) }
    func setDash(_ lengths: [Double]) {
        dash = lengths
        lengths.withUnsafeBufferPointer { cairo_set_dash(cr, $0.baseAddress, Int32($0.count), 0) }
    }

    func move(to p: Vec2) { cairo_move_to(cr, p.x, p.y) }
    func line(to p: Vec2) {
        if cairo_has_current_point(cr) == 0 { cairo_move_to(cr, p.x, p.y) } else { cairo_line_to(cr, p.x, p.y) }
    }

    func arc(center: Vec2, radius: Double, start: Double, sweep: Double) {
        // cairo_arc joins the current point to the arc's start with a line, as Canvas2D wants
        if sweep >= 0 { cairo_arc(cr, center.x, center.y, radius, start, start + sweep) }
        else { cairo_arc_negative(cr, center.x, center.y, radius, start, start + sweep) }
    }

    func closePath() { cairo_close_path(cr) }
    func strokePath() { color(stroke); cairo_stroke(cr) }
    func fillPath() { color(fill); cairo_fill(cr) }

    func fill(_ r: Rect) { cairo_new_path(cr); cairo_rectangle(cr, r.minX, r.minY, r.width, r.height); color(fill); cairo_fill(cr) }
    func stroke(_ r: Rect) { cairo_new_path(cr); cairo_rectangle(cr, r.minX, r.minY, r.width, r.height); color(stroke); cairo_stroke(cr) }

    private func ellipse(_ r: Rect) {
        cairo_new_path(cr)
        cairo_save(cr)
        cairo_translate(cr, r.center.x, r.center.y)
        cairo_scale(cr, max(r.width / 2, 1e-9), max(r.height / 2, 1e-9))
        cairo_arc(cr, 0, 0, 1, 0, 2 * .pi)
        cairo_restore(cr)
    }
    func fillEllipse(in r: Rect) { ellipse(r); color(fill); cairo_fill(cr) }
    func strokeEllipse(in r: Rect) { ellipse(r); color(stroke); cairo_stroke(cr) }

    // MARK: Text

    private func layout(_ s: String, size: Double) -> OpaquePointer {
        let l = pango_cairo_create_layout(cr)!
        let font = pango_font_description_from_string("Sans")!
        pango_font_description_set_absolute_size(font, size * Double(PANGO_SCALE))
        pango_layout_set_font_description(l, font)
        pango_font_description_free(font)
        pango_layout_set_text(l, s, -1)
        return l
    }

    private func pixelSize(_ l: OpaquePointer) -> (Double, Double) {
        var w: Int32 = 0, h: Int32 = 0
        pango_layout_get_pixel_size(l, &w, &h)
        return (Double(w), Double(h))
    }

    func textSize(_ s: String, size: Double) -> Vec2 {
        let l = layout(s, size: size)
        defer { g_object_unref(rawp(l)) }
        let (w, h) = pixelSize(l)
        return Vec2(w, h)
    }

    func drawText(_ s: String, centeredAt p: Vec2, size: Double, color c: RGBA) {
        cairo_new_path(cr)
        cairo_save(cr)
        cairo_identity_matrix(cr)          // device space, y down: text upright
        let l = layout(s, size: size)
        let (w, h) = pixelSize(l)
        color(c)
        cairo_move_to(cr, p.x - w / 2, (height - p.y) - h / 2)
        pango_cairo_show_layout(cr, l)
        g_object_unref(rawp(l))
        cairo_restore(cr)
    }
}
