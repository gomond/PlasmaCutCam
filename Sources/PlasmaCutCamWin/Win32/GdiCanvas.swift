import WinSDK
import CGdiPlus
import CAMCore

enum GdiPlus {
    private static var token: UInt = 0

    static func start() {
        var input = PccGdiplusStartupInput(GdiplusVersion: 1, DebugEventCallback: nil, SuppressBackgroundThread: 0, SuppressExternalCodecs: 0)
        GdiplusStartup(&token, &input, nil)
    }

    static func stop() { GdiplusShutdown(token) }

    static func argb(_ c: RGBA) -> UInt32 {
        func b(_ v: Double) -> UInt32 { UInt32(max(0, min(255, (v * 255).rounded()))) }
        return (b(c.a) << 24) | (b(c.r) << 16) | (b(c.g) << 8) | b(c.b)
    }

    /// Saves a GDI bitmap as PNG.
    static func savePNG(_ bmp: HBITMAP, to path: String) -> Bool {
        var img: OpaquePointer?
        guard GdipCreateBitmapFromHBITMAP(UnsafeMutableRawPointer(bmp), nil, &img) == 0, let img else { return false }
        defer { GdipDisposeImage(img) }
        var clsid = PccPngEncoder()
        return withWide(path) { GdipSaveImageToFile(img, $0, &clsid, nil) } == 0
    }
}

/// `Canvas2D` on GDI+. Callers draw in points with y up; the canvas maps that to device pixels
/// (y down, scaled for the monitor's DPI).
final class GdiCanvas: Canvas2D {
    let g: OpaquePointer
    private let pen: OpaquePointer
    private let brush: OpaquePointer
    private let path: OpaquePointer
    private var penWidth = 1.0
    private var dash: [Double] = []
    private var current: Vec2?
    private var figureStart: Vec2?
    private let heightPx: Int
    private let scale: Double
    /// Fonts for text, by size in points, made on first use.
    private var family: OpaquePointer?
    private var fonts: [Double: OpaquePointer] = [:]

    /// `hdc` is `heightPx` pixels high; `scale` = pixels per point.
    init(hdc: HDC, heightPx: Int, scale: Double) {
        var gr: OpaquePointer?
        GdipCreateFromHDC(UnsafeMutableRawPointer(hdc), &gr)
        g = gr!
        self.heightPx = heightPx
        self.scale = scale
        GdipSetSmoothingMode(g, 4)          // anti-alias
        GdipSetPixelOffsetMode(g, 4)        // half-pixel offset: crisper lines
        // world (points, y up) → device (pixels, y down): flip, then scale
        GdipTranslateWorldTransform(g, 0, Float(heightPx), 0)
        GdipScaleWorldTransform(g, Float(scale), Float(-scale), 0)
        var p: OpaquePointer?, b: OpaquePointer?, pa: OpaquePointer?
        GdipCreatePen1(0xFF000000, 1, 0, &p)
        GdipCreateSolidFill(0xFF000000, &b)
        GdipCreatePath(0, &pa)
        pen = p!; brush = b!; path = pa!
        GdipSetPenLineCap197819(pen, 2, 2, 2)   // round caps
        GdipSetPenLineJoin(pen, 2)              // round joins
    }

    deinit {
        for f in fonts.values { GdipDeleteFont(f) }
        if let family { GdipDeleteFontFamily(family) }
        GdipDeletePath(path)
        GdipDeleteBrush(brush)
        GdipDeletePen(pen)
        GdipDeleteGraphics(g)
    }

    func setStroke(_ c: RGBA) { GdipSetPenColor(pen, GdiPlus.argb(c)) }
    func setFill(_ c: RGBA) { GdipSetSolidFillColor(brush, GdiPlus.argb(c)) }

    func setLineWidth(_ w: Double) {
        penWidth = w
        GdipSetPenWidth(pen, Float(w))
        applyDash()
    }

    func setDash(_ lengths: [Double]) {
        dash = lengths
        applyDash()
    }

    private func applyDash() {
        if dash.isEmpty {
            GdipSetPenDashStyle(pen, 0)
        } else {
            // GDI+ dash lengths are multiples of the pen width
            let w = max(penWidth, 0.1)
            let d = dash.map { Float(max($0 / w, 0.1)) }
            GdipSetPenDashArray(pen, d, Int32(d.count))
        }
    }

    func move(to p: Vec2) {
        GdipStartPathFigure(path)
        current = p
        figureStart = p
    }

    func line(to p: Vec2) {
        let a = current ?? p
        GdipAddPathLine(path, Float(a.x), Float(a.y), Float(p.x), Float(p.y))
        current = p
    }

    func arc(center: Vec2, radius: Double, start: Double, sweep: Double) {
        let s = center + Vec2(cos(start), sin(start)) * radius
        if let c = current, c.distance(to: s) > 1e-6 { line(to: s) }
        if figureStart == nil { figureStart = s }
        let deg = 180 / Double.pi
        GdipAddPathArc(path, Float(center.x - radius), Float(center.y - radius), Float(2 * radius), Float(2 * radius),
                       Float(start * deg), Float(sweep * deg))
        current = center + Vec2(cos(start + sweep), sin(start + sweep)) * radius
    }

    func closePath() {
        GdipClosePathFigure(path)
        current = figureStart
    }

    func strokePath() {
        GdipDrawPath(g, pen, path)
        GdipResetPath(path)
        current = nil; figureStart = nil
    }

    func fillPath() {
        GdipFillPath(g, brush, path)
        GdipResetPath(path)
        current = nil; figureStart = nil
    }

    func fill(_ r: Rect) { GdipFillRectangle(g, brush, Float(r.minX), Float(r.minY), Float(r.width), Float(r.height)) }
    func stroke(_ r: Rect) { GdipDrawRectangle(g, pen, Float(r.minX), Float(r.minY), Float(r.width), Float(r.height)) }
    func fillEllipse(in r: Rect) { GdipFillEllipse(g, brush, Float(r.minX), Float(r.minY), Float(r.width), Float(r.height)) }
    func strokeEllipse(in r: Rect) { GdipDrawEllipse(g, pen, Float(r.minX), Float(r.minY), Float(r.width), Float(r.height)) }

    // Text is drawn in device pixels with the world transform reset: under the y-up transform it would be upside down.

    private func font(_ size: Double) -> OpaquePointer? {
        if let f = fonts[size] { return f }
        if family == nil {
            var fam: OpaquePointer?
            if withWide("Segoe UI", { GdipCreateFontFamilyFromName($0, nil, &fam) }) != 0 {
                _ = withWide("Arial", { GdipCreateFontFamilyFromName($0, nil, &fam) })
            }
            family = fam
        }
        guard let family else { return nil }
        var f: OpaquePointer?
        GdipCreateFont(family, Float(size * scale), 0, 2, &f)   // regular, UnitPixel
        if let f { fonts[size] = f }
        return f
    }

    /// Text size in pixels.
    private func measure(_ s: String, _ font: OpaquePointer) -> (w: Double, h: Double) {
        var fmt: OpaquePointer?
        GdipStringFormatGetGenericTypographic(&fmt)
        var layout = PccRectF(X: 0, Y: 0, Width: 100_000, Height: 100_000)
        var box = PccRectF(X: 0, Y: 0, Width: 0, Height: 0)
        let w = s.wide
        _ = w.withUnsafeBufferPointer {
            GdipMeasureString(g, $0.baseAddress, Int32(s.utf16.count), font, &layout, fmt, &box, nil, nil)
        }
        return (Double(box.Width), Double(box.Height))
    }

    func textSize(_ s: String, size: Double) -> Vec2 {
        guard let f = font(size) else { return Vec2(Double(s.count) * size * 0.55, size * 1.2) }
        let m = measure(s, f)
        return Vec2(m.w / scale, m.h / scale)
    }

    func drawText(_ s: String, centeredAt p: Vec2, size: Double, color: RGBA) {
        guard let f = font(size) else { return }
        let m = measure(s, f)
        // point (y up) to device pixel (y down)
        let cx = p.x * scale, cy = Double(heightPx) - p.y * scale
        var state: UInt32 = 0
        GdipSaveGraphics(g, &state)
        GdipResetWorldTransform(g)
        GdipSetTextRenderingHint(g, 4)   // anti-aliased
        var fmt: OpaquePointer?
        GdipStringFormatGetGenericTypographic(&fmt)
        var r = PccRectF(X: Float(cx - m.w / 2), Y: Float(cy - m.h / 2), Width: Float(m.w + 1), Height: Float(m.h + 1))
        var tb: OpaquePointer?
        GdipCreateSolidFill(GdiPlus.argb(color), &tb)
        let w = s.wide
        _ = w.withUnsafeBufferPointer { GdipDrawString(g, $0.baseAddress, Int32(s.utf16.count), f, &r, fmt, tb) }
        if let tb { GdipDeleteBrush(tb) }
        GdipRestoreGraphics(g, state)
    }
}

/// Paints a window through an off-screen bitmap (no flicker). `draw` gets a canvas in points,
/// y up, and the size in points.
func paintBuffered(_ hwnd: HWND, _ draw: (GdiCanvas, Double, Double) -> Void) {
    var ps = PAINTSTRUCT()
    let dc = BeginPaint(hwnd, &ps)
    defer { EndPaint(hwnd, &ps) }
    let (w, h) = clientSize(hwnd)
    guard w > 0, h > 0, let dc else { return }
    let mem = CreateCompatibleDC(dc)
    let bmp = CreateCompatibleBitmap(dc, Int32(w), Int32(h))
    let old = SelectObject(mem, bmp)
    do {
        let canvas = GdiCanvas(hdc: mem!, heightPx: h, scale: DPI.scale)
        draw(canvas, Double(w) / DPI.scale, Double(h) / DPI.scale)
    }
    BitBlt(dc, 0, 0, Int32(w), Int32(h), mem, 0, 0, DWORD(SRCCOPY))
    SelectObject(mem, old)
    DeleteObject(bmp)
    DeleteDC(mem)
}

/// Captures a window (with its child controls) to a PNG file.
@discardableResult
func snapshotWindow(_ hwnd: HWND?, to path: String) -> Bool {
    guard let hwnd else { return false }
    var r = RECT()
    GetWindowRect(hwnd, &r)
    let w = Int32(r.right - r.left), h = Int32(r.bottom - r.top)
    let screen = GetDC(nil)
    let mem = CreateCompatibleDC(screen)
    let bmp = CreateCompatibleBitmap(screen, w, h)!
    let old = SelectObject(mem, bmp)
    PrintWindow(hwnd, mem, UINT(PW_RENDERFULLCONTENT))
    SelectObject(mem, old)
    let ok = GdiPlus.savePNG(bmp, to: path)
    DeleteObject(bmp)
    DeleteDC(mem)
    ReleaseDC(nil, screen)
    return ok
}
