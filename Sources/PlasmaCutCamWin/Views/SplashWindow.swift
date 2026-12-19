import WinSDK
import Foundation
import CGdiPlus
import CAMCore

/// Version and build details. build_windows.ps1 writes build-info.json next to PlasmaCutCam.exe;
/// a development build (swift build / swift run) has none and says so.
enum AppInfo {
    private struct BuildInfo: Decodable {
        var version: String?
        var commit: String?
        var date: String?
    }

    private static let info: BuildInfo? = {
        guard let d = try? Data(contentsOf: exeFolder.appendingPathComponent("build-info.json")) else { return nil }
        return try? JSONDecoder().decode(BuildInfo.self, from: d)
    }()

    static var version: String { info?.version.flatMap { $0.isEmpty ? nil : $0 } ?? "development build" }

    static var versionLine: String { "Version \(version)" }

    static var buildLine: String? {
        let parts = [info?.commit.flatMap { $0.isEmpty ? nil : "commit \($0)" },
                     info?.date.flatMap { $0.isEmpty ? nil : "built \($0)" }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " \u{00B7} ")
    }

    static var systemLine: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        #if arch(arm64)
        let arch = "ARM64"
        #else
        let arch = "x64"
        #endif
        return "Windows \(v.majorVersion).\(v.minorVersion).\(v.patchVersion) \u{00B7} \(arch)"
    }

    /// splash.jpg next to the program, else the repository's Resources folder (development builds).
    static let splashPath: String? = {
        let fm = FileManager.default
        let candidates = [
            exeFolder.appendingPathComponent("splash.jpg"),
            URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/splash.jpg"),
        ]
        return candidates.first { fm.fileExists(atPath: $0.path) }.map { nativePath($0) }
    }()
}

/// Whether the splash shows at startup, kept in %APPDATA%\PlasmaCutCam\splash.json.
struct SplashSettings: Codable {
    var showAtLaunch = true

    static var url: URL { AppFolders.data.appendingPathComponent("splash.json") }

    static func load() -> SplashSettings {
        guard let d = try? Data(contentsOf: url), let s = try? JSONDecoder().decode(SplashSettings.self, from: d) else { return SplashSettings() }
        return s
    }

    func save() {
        try? FileManager.default.createDirectory(at: AppFolders.data, withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(self) { try? d.write(to: Self.url) }
    }
}

/// The splash / About window: the picture with the version, build and what the program does.
/// At startup it closes itself after a few seconds or on a click; from Help > About it stays until closed.
final class SplashWindow: Window {
    private static var current: SplashWindow?

    private let atLaunch: Bool
    private weak var owner: MainWindow?
    private var image: OpaquePointer?
    private var titleFont: HFONT?
    private var subtitleFont: HFONT?
    private var checkbox: HWND?
    private var closeButton: HWND?
    private var alpha = 0
    private var fadingOut = false
    private var closing = false

    private let checkboxID = 1
    private let closeID = 2
    private let autoCloseTimer: UINT_PTR = 1
    private let fadeTimer: UINT_PTR = 2

    private static let summary = "Import a drawing \u{2192} assign operations and tools \u{2192} nest \u{2192} simulate \u{2192} post G-code."
    private static let imports = "DXF, SVG, SolidCraft designs"
    private static var posts: [String] { PostProcessor.builtIns.map(\.name) }

    /// Rows of the lower panel, in pixels from the top of the window.
    private struct Layout {
        var width = 0, imageHeight = 0, pad = 0
        var versionY = 0, buildY = 0, summaryY = 0, summaryH = 0, importsY = 0, postsY = 0
        var separatorY = 0, controlsY = 0, controlsH = 0, height = 0
        var labelW = 0
    }
    private var lay = Layout()

    // MARK: Showing

    /// At startup: shows the splash unless it was turned off or a developer snapshot run is going.
    static func showAtLaunchIfWanted(over owner: MainWindow) {
        let env = ProcessInfo.processInfo.environment
        guard SplashSettings.load().showAtLaunch, env["PCC_SNAPSHOT"] == nil, env["PCC_NOSPLASH"] == nil else { return }
        show(over: owner, atLaunch: true)
    }

    static func show(over owner: MainWindow, atLaunch: Bool = false) {
        current?.close(fade: false)
        let s = SplashWindow(owner: owner, atLaunch: atLaunch)
        current = s
        s.open()
    }

    /// Keys while the splash (or one of its buttons) has the keyboard. Esc or Enter closes it.
    /// Ctrl shortcuts and F1 are swallowed so they don't reach the main window's menus behind it.
    /// Other keys (Space on the checkbox, Tab, Alt+F4) go on to the splash as usual.
    static func handleKey(_ msg: MSG) -> Bool {
        guard let s = current, let h = s.hwnd,
              msg.message == UINT(WM_KEYDOWN) || msg.message == UINT(WM_SYSKEYDOWN) else { return false }
        guard msg.hwnd == h || (msg.hwnd != nil && GetParent(msg.hwnd) == h) else { return false }
        let vk = Int32(msg.wParam)
        if msg.message == UINT(WM_KEYDOWN) && (vk == VK_ESCAPE || vk == VK_RETURN) {
            s.close(fade: false)
            return true
        }
        return ctrlDown || vk == VK_F1
    }

    private init(owner: MainWindow, atLaunch: Bool) {
        self.owner = owner
        self.atLaunch = atLaunch
        super.init()
        if let path = AppInfo.splashPath {
            var img: OpaquePointer?
            if withWide(path, { GdipCreateBitmapFromFile($0, &img) }) == 0 { image = img }
        }
        makeFonts()
        computeLayout()
    }

    private func open() {
        // CS_DROPSHADOW: a soft shadow round the borderless window
        Window.register("PlasmaCutCamSplash", style: UINT(0x0002_0000), background: COLOR_WINDOW)
        var x = 0, y = 0
        var r = RECT()
        if let oh = owner?.hwnd, GetWindowRect(oh, &r) {
            x = Int(r.left) + (Int(r.right - r.left) - lay.width) / 2
            y = Int(r.top) + (Int(r.bottom - r.top) - lay.height) / 2
        } else {
            x = (Int(GetSystemMetrics(SM_CXSCREEN)) - lay.width) / 2
            y = (Int(GetSystemMetrics(SM_CYSCREEN)) - lay.height) / 2
        }
        create(className: "PlasmaCutCamSplash", title: "About PlasmaCutCam",
               style: dw(WS_POPUP) | dw(WS_CLIPCHILDREN), exStyle: dw(WS_EX_LAYERED),
               x: x, y: y, w: lay.width, h: lay.height, parent: owner?.hwnd)
        guard let hwnd else { return }

        checkbox = makeControl("BUTTON", "Show this window at startup", style: dw(BS_AUTOCHECKBOX) | dw(WS_TABSTOP), parent: hwnd, id: checkboxID)
        _ = send(checkbox, BM_SETCHECK, WPARAM(SplashSettings.load().showAtLaunch ? BST_CHECKED : BST_UNCHECKED))
        let boxW = Fonts.textSize("Show this window at startup", font: Fonts.ui).w + DPI.px(24)
        move(checkbox, lay.pad, lay.controlsY, boxW, lay.controlsH)
        if !atLaunch {
            closeButton = makeControl("BUTTON", "Close", style: dw(BS_DEFPUSHBUTTON) | dw(WS_TABSTOP), parent: hwnd, id: closeID)
            let bw = DPI.px(88)
            move(closeButton, lay.width - lay.pad - bw, lay.controlsY, bw, lay.controlsH)
        }

        SetLayeredWindowAttributes(hwnd, 0, 0, dw(LWA_ALPHA))
        ShowWindow(hwnd, SW_SHOW)
        UpdateWindow(hwnd)
        SetForegroundWindow(hwnd)
        SetFocus(closeButton ?? hwnd)
        SetTimer(hwnd, fadeTimer, 15, nil)
        if atLaunch { SetTimer(hwnd, autoCloseTimer, 4500, nil) }
    }

    private func close(fade: Bool) {
        guard let hwnd, !closing else { return }
        if fade {
            fadingOut = true
            KillTimer(hwnd, autoCloseTimer)
            SetTimer(hwnd, fadeTimer, 15, nil)
            return
        }
        closing = true
        KillTimer(hwnd, autoCloseTimer)
        KillTimer(hwnd, fadeTimer)
        DestroyWindow(hwnd)
        if let image { GdipDisposeImage(image) }
        image = nil
        for f in [titleFont, subtitleFont] { if let f { DeleteObject(f) } }
        titleFont = nil; subtitleFont = nil
        if let oh = owner?.hwnd { SetForegroundWindow(oh) }
        // Let go of this object after its window's last messages have been handled.
        let me = self
        UI.async { if SplashWindow.current === me { SplashWindow.current = nil } }
    }

    // MARK: Fonts and layout

    private func makeFonts() {
        var ncm = NONCLIENTMETRICSW()
        ncm.cbSize = UINT(MemoryLayout<NONCLIENTMETRICSW>.size)
        SystemParametersInfoW(UINT(SPI_GETNONCLIENTMETRICS), ncm.cbSize, &ncm, 0)
        var lt = ncm.lfMessageFont
        lt.lfHeight = -LONG((26 * 96 / 72 * DPI.scale).rounded())
        lt.lfWeight = LONG(FW_HEAVY)
        titleFont = CreateFontIndirectW(&lt)
        var ls = ncm.lfMessageFont
        ls.lfHeight = -LONG((11.5 * 96 / 72 * DPI.scale).rounded())
        ls.lfWeight = LONG(FW_SEMIBOLD)
        subtitleFont = CreateFontIndirectW(&ls)
    }

    private func computeLayout() {
        var l = Layout()
        l.width = DPI.px(720)
        l.imageHeight = l.width * 9 / 16
        l.pad = DPI.px(18)
        let cw = l.width - 2 * l.pad
        let small = Fonts.textSize("Ag", font: Fonts.small).h
        l.labelW = max(Fonts.textSize("Imports", font: Fonts.small).w, Fonts.textSize("Posts", font: Fonts.small).w) + DPI.px(12)
        var y = l.imageHeight + l.pad
        l.versionY = y
        y += Fonts.textSize("Ag", font: Fonts.big).h + DPI.px(4)
        l.buildY = y
        if AppInfo.buildLine != nil { y += small + DPI.px(6) }
        l.summaryY = y
        l.summaryH = Fonts.wrappedHeight(Self.summary, font: Fonts.ui, width: cw)
        y += l.summaryH + DPI.px(10)
        l.importsY = y
        y += small + DPI.px(4)
        l.postsY = y
        y += small * max(Self.posts.count, 1) + DPI.px(12)
        l.separatorY = y
        y += 1 + DPI.px(12)
        l.controlsY = y
        l.controlsH = DPI.px(26)
        y += l.controlsH + l.pad
        l.height = y
        lay = l
    }

    // MARK: Painting

    private func paint() {
        guard let hwnd else { return }
        var ps = PAINTSTRUCT()
        let dc = BeginPaint(hwnd, &ps)
        defer { EndPaint(hwnd, &ps) }
        let (w, h) = clientSize(hwnd)
        guard w > 0, h > 0, let dc else { return }
        let mem = CreateCompatibleDC(dc)
        let bmp = CreateCompatibleBitmap(dc, Int32(w), Int32(h))
        let old = SelectObject(mem, bmp)

        var all = RECT(left: 0, top: 0, right: LONG(w), bottom: LONG(h))
        FillRect(mem, &all, GetSysColorBrush(COLOR_WINDOW))
        drawPicture(mem!)
        drawText(mem)

        BitBlt(dc, 0, 0, Int32(w), Int32(h), mem, 0, 0, DWORD(SRCCOPY))
        SelectObject(mem, old)
        DeleteObject(bmp)
        DeleteDC(mem)
    }

    /// The picture, cropped to fill the top of the window, darkened towards its foot for the title.
    private func drawPicture(_ dc: HDC) {
        var gr: OpaquePointer?
        guard GdipCreateFromHDC(UnsafeMutableRawPointer(dc), &gr) == 0, let g = gr else { return }
        defer { GdipDeleteGraphics(g) }
        let W = lay.width, H = lay.imageHeight
        var brush: OpaquePointer?
        GdipCreateSolidFill(0xFF00_0000, &brush)
        defer { if let brush { GdipDeleteBrush(brush) } }
        if let image {
            GdipSetInterpolationMode(g, 7)   // high-quality bicubic
            var iw: UInt32 = 0, ih: UInt32 = 0
            GdipGetImageWidth(image, &iw)
            GdipGetImageHeight(image, &ih)
            // crop the source to the window's 16:9 shape
            var sx = 0, sy = 0, sw = Int(iw), sh = Int(ih)
            if sw > 0, sh > 0 {
                if sw * H > sh * W { let nw = sh * W / H; sx = (sw - nw) / 2; sw = nw }
                else { let nh = sw * H / W; sy = (sh - nh) / 2; sh = nh }
                GdipDrawImageRectRectI(g, image, 0, 0, Int32(W), Int32(H), Int32(sx), Int32(sy), Int32(sw), Int32(sh), 2, nil, nil, nil)
            }
        } else if let brush {
            GdipFillRectangle(g, brush, 0, 0, Float(W), Float(H))
        }
        // gradient: clear at the middle, 75% black at the bottom
        guard let brush else { return }
        let steps = 32
        let top = Double(H) / 2
        let band = (Double(H) - top) / Double(steps)
        for i in 0..<steps {
            let a = UInt32((0.75 * 255 * Double(i + 1) / Double(steps)).rounded())
            GdipSetSolidFillColor(brush, a << 24)
            GdipFillRectangle(g, brush, 0, Float(top + band * Double(i)), Float(W), Float(band + 1))
        }
    }

    private func drawText(_ dc: HDC?) {
        SetBkMode(dc, TRANSPARENT)
        let pad = lay.pad, W = lay.width
        let white = rgb(255, 255, 255), shadow = rgb(0, 0, 0)
        let text = GetSysColor(COLOR_WINDOWTEXT), grey = GetSysColor(COLOR_GRAYTEXT)

        // title over the picture
        let subH = Fonts.textSize("Ag", font: subtitleFont).h
        let titleH = Fonts.textSize("Ag", font: titleFont).h
        let subY = lay.imageHeight - pad - subH
        let titleY = subY - titleH + DPI.px(2)
        for (dx, col) in [(DPI.px(1), shadow), (0, white)] {
            put(dc, "PlasmaCutCam", titleFont, col, pad + dx, titleY + dx, W - 2 * pad, titleH)
            put(dc, "CAM for CNC plasma tables", subtitleFont, col, pad + dx, subY + dx, W - 2 * pad, subH)
        }

        // details
        let cw = W - 2 * pad
        let small = Fonts.textSize("Ag", font: Fonts.small).h
        let bigH = Fonts.textSize("Ag", font: Fonts.big).h
        put(dc, AppInfo.versionLine, Fonts.big, text, pad, lay.versionY, cw, bigH)
        put(dc, AppInfo.systemLine, Fonts.small, grey, pad, lay.versionY + bigH - small, cw, small, flags: DT_RIGHT)
        if let b = AppInfo.buildLine { put(dc, b, Fonts.mono, grey, pad, lay.buildY, cw, small + DPI.px(2)) }
        put(dc, Self.summary, Fonts.ui, text, pad, lay.summaryY, cw, lay.summaryH, flags: DT_WORDBREAK)

        let valueX = pad + lay.labelW, valueW = cw - lay.labelW
        put(dc, "Imports", Fonts.small, grey, pad, lay.importsY, lay.labelW, small)
        put(dc, Self.imports, Fonts.small, text, valueX, lay.importsY, valueW, small)
        put(dc, "Posts", Fonts.small, grey, pad, lay.postsY, lay.labelW, small)
        for (i, p) in Self.posts.enumerated() {
            put(dc, p, Fonts.small, text, valueX, lay.postsY + i * small, valueW, small)
        }

        var sep = RECT(left: LONG(pad), top: LONG(lay.separatorY), right: LONG(W - pad), bottom: LONG(lay.separatorY + 1))
        FillRect(dc, &sep, GetSysColorBrush(COLOR_3DLIGHT))

        if atLaunch {
            put(dc, "Click anywhere to continue", Fonts.small, grey, pad, lay.controlsY, cw, lay.controlsH,
                flags: DT_RIGHT | DT_VCENTER | DT_SINGLELINE)
        }
    }

    private func put(_ dc: HDC?, _ s: String, _ font: HFONT?, _ color: COLORREF,
                     _ x: Int, _ y: Int, _ w: Int, _ h: Int, flags: Int32 = 0) {
        let old = SelectObject(dc, font)
        defer { SelectObject(dc, old) }
        SetTextColor(dc, color)
        var r = RECT(left: LONG(x), top: LONG(y), right: LONG(x + w), bottom: LONG(y + h))
        var chars = Array(s.utf16)
        DrawTextW(dc, &chars, Int32(chars.count), &r, UINT(flags | DT_NOPREFIX | DT_END_ELLIPSIS))
    }

    // MARK: Messages

    override func handle(_ msg: UINT, _ w: WPARAM, _ l: LPARAM) -> LRESULT? {
        switch Int32(msg) {
        case WM_PAINT:
            paint()
            return 0
        case WM_ERASEBKGND:
            return 1
        case WM_TIMER:
            if UINT_PTR(w) == autoCloseTimer {
                close(fade: true)
            } else if UINT_PTR(w) == fadeTimer, let hwnd {
                alpha = fadingOut ? alpha - 30 : alpha + 40
                if fadingOut && alpha <= 0 { close(fade: false); return 0 }
                if !fadingOut && alpha >= 255 { alpha = 255; KillTimer(hwnd, fadeTimer) }
                SetLayeredWindowAttributes(hwnd, 0, BYTE(max(0, min(255, alpha))), dw(LWA_ALPHA))
            }
            return 0
        case WM_CLOSE:
            // Alt+F4: close the same way as the button, so the picture and fonts are freed
            close(fade: false)
            return 0
        case WM_LBUTTONDOWN:
            if atLaunch { close(fade: false); return 0 }
            return nil
        case WM_NCHITTEST:
            // the About window can be dragged by any part that isn't a button
            guard !atLaunch, let hwnd else { return nil }
            let hit = DefWindowProcW(hwnd, msg, w, l)
            return hit == LRESULT(HTCLIENT) ? LRESULT(HTCAPTION) : hit
        case WM_KEYDOWN:
            let vk = Int32(w)
            if vk == VK_ESCAPE || vk == VK_RETURN { close(fade: false); return 0 }
            return nil
        case WM_COMMAND:
            let id = loword(w)
            if id == checkboxID {
                SplashSettings(showAtLaunch: send(checkbox, BM_GETCHECK) == BST_CHECKED).save()
                // changing the setting at startup: stay open until clicked
                if let hwnd { KillTimer(hwnd, autoCloseTimer) }
            } else if id == closeID || id == Int(IDCANCEL) {
                close(fade: false)
            }
            return 0
        case WM_CTLCOLORSTATIC, WM_CTLCOLORBTN:
            let dc = HDC(bitPattern: UInt(w))
            SetBkMode(dc, TRANSPARENT)
            SetBkColor(dc, GetSysColor(COLOR_WINDOW))
            SetTextColor(dc, GetSysColor(COLOR_WINDOWTEXT))
            return LRESULT(Int(bitPattern: GetSysColorBrush(COLOR_WINDOW)))
        default:
            return nil
        }
    }
}
