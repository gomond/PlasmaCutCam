import WinSDK
import Foundation

// MARK: - Strings

extension String {
    /// NUL-terminated UTF-16 for Win32 calls.
    var wide: [WCHAR] { Array(utf16) + [0] }

    init(wide p: UnsafePointer<WCHAR>) {
        self = String(decodingCString: p, as: UTF16.self)
    }

    init(wide buf: [WCHAR]) {
        let end = buf.firstIndex(of: 0) ?? buf.count
        self = String(decoding: buf[..<end], as: UTF16.self)
    }
}

func withWide<R>(_ s: String, _ body: (UnsafePointer<WCHAR>) -> R) -> R {
    let w = s.wide
    return w.withUnsafeBufferPointer { body($0.baseAddress!) }
}

func getText(_ h: HWND?) -> String {
    guard let h else { return "" }
    let n = GetWindowTextLengthW(h)
    var buf = [WCHAR](repeating: 0, count: Int(n) + 1)
    _ = GetWindowTextW(h, &buf, n + 1)
    return String(wide: buf)
}

func setText(_ h: HWND?, _ s: String) {
    guard let h else { return }
    if getText(h) != s { _ = withWide(s) { SetWindowTextW(h, $0) } }
}

// MARK: - Message helpers

@inline(__always) func loword(_ v: WPARAM) -> Int { Int(v & 0xFFFF) }
@inline(__always) func hiword(_ v: WPARAM) -> Int { Int((v >> 16) & 0xFFFF) }
@inline(__always) func xParam(_ l: LPARAM) -> Int { Int(Int16(truncatingIfNeeded: l & 0xFFFF)) }
@inline(__always) func yParam(_ l: LPARAM) -> Int { Int(Int16(truncatingIfNeeded: (l >> 16) & 0xFFFF)) }
@inline(__always) func wheelDelta(_ w: WPARAM) -> Int { Int(Int16(truncatingIfNeeded: (w >> 16) & 0xFFFF)) }

/// Win32 style constants come in as different integer types; this makes them DWORD.
@inline(__always) func dw<T: BinaryInteger>(_ v: T) -> DWORD { DWORD(truncatingIfNeeded: v) }
@inline(__always) func u32<T: BinaryInteger>(_ v: T) -> UINT { UINT(truncatingIfNeeded: v) }

func isKeyDown(_ vk: Int32) -> Bool { GetKeyState(vk) < 0 }
var shiftDown: Bool { isKeyDown(VK_SHIFT) }
var ctrlDown: Bool { isKeyDown(VK_CONTROL) }
var altDown: Bool { isKeyDown(VK_MENU) }

let hInstance: HINSTANCE = GetModuleHandleW(nil)

/// The folder PlasmaCutCam.exe is in (argv[0] can be relative or a bare name).
let exeFolder: URL = {
    var buf = [WCHAR](repeating: 0, count: 32768)
    let n = GetModuleFileNameW(nil, &buf, DWORD(buf.count))
    let path = n > 0 ? String(decoding: buf[..<Int(n)], as: UTF16.self) : CommandLine.arguments[0]
    return URL(fileURLWithPath: path).deletingLastPathComponent()
}()

func send(_ h: HWND?, _ msg: Int32, _ w: WPARAM = 0, _ l: LPARAM = 0) -> LRESULT {
    SendMessageW(h, u32(msg), w, l)
}
func send(_ h: HWND?, _ msg: UInt32, _ w: WPARAM = 0, _ l: LPARAM = 0) -> LRESULT {
    SendMessageW(h, msg, w, l)
}

func clientSize(_ h: HWND?) -> (w: Int, h: Int) {
    var r = RECT()
    GetClientRect(h, &r)
    return (Int(r.right - r.left), Int(r.bottom - r.top))
}

func move(_ h: HWND?, _ x: Int, _ y: Int, _ w: Int, _ hgt: Int) {
    MoveWindow(h, Int32(x), Int32(y), Int32(max(w, 0)), Int32(max(hgt, 0)), true)
}

func setVisible(_ h: HWND?, _ visible: Bool) {
    guard let h else { return }
    if IsWindowVisible(h) != visible { ShowWindow(h, visible ? SW_SHOWNA : SW_HIDE) }
}

func enable(_ h: HWND?, _ on: Bool) {
    guard let h else { return }
    if IsWindowEnabled(h) != on { EnableWindow(h, on) }
}

func beep() { MessageBeep(UINT(MB_OK)) }

func rgb(_ r: Int, _ g: Int, _ b: Int) -> COLORREF { COLORREF(r) | (COLORREF(g) << 8) | (COLORREF(b) << 16) }

// MARK: - DPI and fonts

/// Scale of the main window's monitor (1 = 96 dpi).
enum DPI {
    static var scale: Double = 1
    static func px(_ v: Double) -> Int { Int((v * scale).rounded()) }
}

enum Fonts {
    static var ui: HFONT?
    static var bold: HFONT?
    static var small: HFONT?
    static var mono: HFONT?
    static var big: HFONT?
    static var lineHeight = 16

    static func make() {
        for f in [ui, bold, small, mono, big] { if let f { DeleteObject(f) } }
        var ncm = NONCLIENTMETRICSW()
        ncm.cbSize = UINT(MemoryLayout<NONCLIENTMETRICSW>.size)
        SystemParametersInfoW(UINT(SPI_GETNONCLIENTMETRICS), ncm.cbSize, &ncm, 0)
        var lf = ncm.lfMessageFont
        let base = 9.0   // points
        lf.lfHeight = -LONG((base * 96 / 72 * DPI.scale).rounded())
        ui = CreateFontIndirectW(&lf)
        var lb = lf; lb.lfWeight = LONG(FW_SEMIBOLD)
        bold = CreateFontIndirectW(&lb)
        var lg = lb; lg.lfHeight = -LONG((10.5 * 96 / 72 * DPI.scale).rounded())
        big = CreateFontIndirectW(&lg)
        var ls = lf; ls.lfHeight = -LONG((8.25 * 96 / 72 * DPI.scale).rounded())
        small = CreateFontIndirectW(&ls)
        var lm = lf
        lm.lfHeight = -LONG((9.0 * 96 / 72 * DPI.scale).rounded())
        lm.lfPitchAndFamily = BYTE(FIXED_PITCH | FF_MODERN)
        withUnsafeMutableBytes(of: &lm.lfFaceName) { raw in
            let p = raw.bindMemory(to: WCHAR.self)
            for i in 0..<p.count { p[i] = 0 }
            for (i, c) in "Consolas".utf16.enumerated() { p[i] = c }
        }
        mono = CreateFontIndirectW(&lm)
        lineHeight = textSize("Ag", font: ui).h
    }

    /// Size of a single line of text in pixels.
    static func textSize(_ s: String, font: HFONT?) -> (w: Int, h: Int) {
        let dc = GetDC(nil)
        defer { ReleaseDC(nil, dc) }
        let old = SelectObject(dc, font)
        defer { SelectObject(dc, old) }
        var sz = SIZE()
        let w = Array(s.utf16)
        GetTextExtentPoint32W(dc, w, Int32(w.count), &sz)
        return (Int(sz.cx), Int(sz.cy))
    }

    /// Height of word-wrapped text at `width` pixels.
    static func wrappedHeight(_ s: String, font: HFONT?, width: Int) -> Int {
        let dc = GetDC(nil)
        defer { ReleaseDC(nil, dc) }
        let old = SelectObject(dc, font)
        defer { SelectObject(dc, old) }
        var r = RECT(left: 0, top: 0, right: LONG(max(width, 10)), bottom: 0)
        var w = Array(s.utf16)
        DrawTextW(dc, &w, Int32(w.count), &r, UINT(DT_CALCRECT | DT_WORDBREAK | DT_NOPREFIX))
        return Int(r.bottom - r.top)
    }
}

func setFont(_ h: HWND?, _ f: HFONT?) {
    _ = send(h, WM_SETFONT, WPARAM(UInt(bitPattern: f.map { Int(bitPattern: $0) } ?? 0)), 1)
}

// MARK: - Window classes with Swift handlers

/// A window whose messages go to a Swift object.
class Window {
    var hwnd: HWND?

    /// Return nil to let Windows handle the message.
    func handle(_ msg: UINT, _ w: WPARAM, _ l: LPARAM) -> LRESULT? { nil }

    static var registered = Set<String>()

    static func register(_ name: String, style: UINT = 0, cursor: Int = Cursors.arrowID, background: Int32 = -1) {
        guard !registered.contains(name) else { return }
        registered.insert(name)
        withWide(name) { cls in
            var wc = WNDCLASSEXW()
            wc.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
            wc.style = style
            wc.lpfnWndProc = swiftWndProc
            wc.hInstance = hInstance
            wc.hCursor = Cursors.load(cursor)
            if background >= 0 { wc.hbrBackground = GetSysColorBrush(background) }
            wc.lpszClassName = cls
            wc.hIcon = AppIcon.large
            wc.hIconSm = AppIcon.small
            RegisterClassExW(&wc)
        }
    }

    /// Creates the window; `self` receives its messages from WM_NCCREATE on.
    @discardableResult
    func create(className: String, title: String = "", style: DWORD, exStyle: DWORD = 0,
                x: Int = 0, y: Int = 0, w: Int = 10, h: Int = 10, parent: HWND? = nil) -> HWND? {
        let me = Unmanaged.passUnretained(self).toOpaque()
        hwnd = withWide(className) { cls in
            withWide(title) { t in
                CreateWindowExW(exStyle, cls, t, style, Int32(x), Int32(y), Int32(w), Int32(h), parent, nil, hInstance, me)
            }
        }
        return hwnd
    }

    func invalidate() { if let hwnd { InvalidateRect(hwnd, nil, false) } }
}

private let swiftWndProc: WNDPROC = { hwnd, msg, w, l in
    if msg == UINT(WM_NCCREATE), let cs = UnsafePointer<CREATESTRUCTW>(bitPattern: Int(l)), let p = cs.pointee.lpCreateParams {
        SetWindowLongPtrW(hwnd, GWLP_USERDATA, LONG_PTR(Int(bitPattern: p)))
        Unmanaged<Window>.fromOpaque(p).takeUnretainedValue().hwnd = hwnd
    }
    let raw = GetWindowLongPtrW(hwnd, GWLP_USERDATA)
    if raw != 0, let p = UnsafeRawPointer(bitPattern: Int(raw)) {
        let win = Unmanaged<Window>.fromOpaque(p).takeUnretainedValue()
        if let r = win.handle(msg, w, l) { return r }
    }
    return DefWindowProcW(hwnd, msg, w, l)
}

/// Creates a standard control (BUTTON, EDIT, STATIC, COMBOBOX …).
func makeControl(_ cls: String, _ text: String = "", style: DWORD, exStyle: DWORD = 0, parent: HWND?, id: Int = 0) -> HWND? {
    let h = withWide(cls) { c in
        withWide(text) { t in
            CreateWindowExW(exStyle, c, t, style | dw(WS_CHILD) | dw(WS_VISIBLE), 0, 0, 10, 10, parent,
                            HMENU(bitPattern: id), hInstance, nil)
        }
    }
    setFont(h, Fonts.ui)
    return h
}

// MARK: - Cursors

/// System cursors (the IDC_ macros are casts that Swift doesn't import).
enum Cursors {
    static let arrowID = 32512
    static func load(_ id: Int) -> HCURSOR? { LoadCursorW(nil, UnsafePointer<WCHAR>(bitPattern: id)) }
    static let arrow = load(32512)
    static let cross = load(32515)
    static let sizeAll = load(32646)
    static let hand = load(32649)
    static let sizeWE = load(32644)
}

// MARK: - App icon

enum AppIcon {
    static var large: HICON? = LoadImageW(hInstance, UnsafePointer<WCHAR>(bitPattern: 1), UINT(IMAGE_ICON),
                                          GetSystemMetrics(SM_CXICON), GetSystemMetrics(SM_CYICON), 0).map { HICON(OpaquePointer($0)) }
    static var small: HICON? = LoadImageW(hInstance, UnsafePointer<WCHAR>(bitPattern: 1), UINT(IMAGE_ICON),
                                          GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON), 0).map { HICON(OpaquePointer($0)) }
}

// MARK: - UI thread queue and timers

/// Runs closures on the UI thread (posted to the main window's message queue). Background work
/// (toolpaths, nesting) reports back through this instead of the main dispatch queue, which a Win32
/// message loop does not drain.
enum UI {
    /// A timer from `after`, for `cancel`.
    typealias TimerID = UINT_PTR
    static let postMessage = UINT(WM_APP + 1)
    static var target: HWND?
    private static let lock = NSLock()
    private static var queue: [() -> Void] = []

    /// The UI thread (set at startup, before any background work).
    static let threadID = GetCurrentThreadId()
    private static var posted = false

    static func async(_ f: @escaping () -> Void) {
        lock.lock()
        queue.append(f)
        let needPost = !posted
        posted = true
        lock.unlock()
        guard needPost else { return }
        // to the main window once it exists, else to the UI thread's queue (the message loop drains both)
        if let target, PostMessageW(target, postMessage, 0, 0) { return }
        PostThreadMessageW(threadID, postMessage, 0, 0)
    }

    /// Called by the message loop / main window for `postMessage`.
    static func drain() {
        lock.lock()
        let items = queue
        queue.removeAll()
        posted = false
        lock.unlock()
        for f in items { f() }
    }

    // timers on the main window
    private static var timers: [UINT_PTR: (repeats: Bool, f: () -> Void)] = [:]
    private static var nextTimer: UINT_PTR = 100

    @discardableResult
    static func after(_ seconds: Double, repeats: Bool = false, _ f: @escaping () -> Void) -> UINT_PTR {
        nextTimer += 1
        let id = nextTimer
        timers[id] = (repeats, f)
        SetTimer(target, id, timerMilliseconds(seconds), nil)
        return id
    }

    /// Seconds → a whole number of milliseconds for SetTimer, rounded and kept
    /// within 1 ms … USER_TIMER_MAXIMUM (0x7FFFFFFF) so NaN or huge values can't trap.
    static func timerMilliseconds(_ seconds: Double) -> UINT {
        let maxMs = Double(0x7FFF_FFFF)
        guard seconds.isFinite else { return seconds > 0 ? UINT(maxMs) : 1 }
        let ms = (seconds * 1000).rounded()
        return UINT(min(max(ms, 1), maxMs))
    }

    static func cancel(_ id: UINT_PTR?) {
        guard let id else { return }
        KillTimer(target, id)
        timers[id] = nil
    }

    static func fire(_ id: UINT_PTR) {
        guard let t = timers[id] else { KillTimer(target, id); return }
        if !t.repeats { KillTimer(target, id); timers[id] = nil }
        t.f()
    }
}

/// Re-runs `body` whenever an observable property it read changes (like a SwiftUI view body).
final class Tracker {
    private let body: () -> Void
    private var scheduled = false
    private(set) var stopped = false

    init(_ body: @escaping () -> Void) {
        self.body = body
        run()
    }

    private func run() {
        guard !stopped else { return }
        withObservationTracking { body() } onChange: { [weak self] in
            guard let self, !self.scheduled else { return }
            self.scheduled = true
            UI.async { self.scheduled = false; self.run() }
        }
    }

    func stop() { stopped = true }
}

import Observation

/// WinSDK also has a `UUID` (the C GUID struct); in this module UUID means Foundation's.
typealias UUID = Foundation.UUID

/// Native Windows path (backslashes) for display and the shell.
func nativePath(_ url: URL) -> String {
    url.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } ?? url.path }
        .replacingOccurrences(of: "/", with: "\\")
}
