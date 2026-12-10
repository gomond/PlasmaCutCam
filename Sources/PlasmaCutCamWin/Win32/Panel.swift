import WinSDK
import Foundation

/// A plain child window that hosts controls and routes their notifications to closures
/// (toolbar, simulation bar, status bars, G-code panel, banners).
final class Panel: Window {
    private var actions: [Int: (UINT) -> Void] = [:]
    private var nextID = 100
    var colors: [HWND: COLORREF] = [:]
    var onLayout: ((Int, Int) -> Void)?
    var onScroll: ((HWND, Int32) -> Void)?
    let background: Int32
    private var tooltip: HWND?

    static let className = "PCCPanel"
    static let classNameWindow = "PCCPanelWindow"

    init(parent: HWND?, background: Int32 = COLOR_BTNFACE) {
        self.background = background
        super.init()
        let cls = background == COLOR_WINDOW ? Self.classNameWindow : Self.className
        Window.register(cls, background: background)
        create(className: cls, style: dw(WS_CHILD) | dw(WS_VISIBLE) | dw(WS_CLIPCHILDREN), exStyle: dw(WS_EX_CONTROLPARENT), parent: parent)
    }

    private func newID() -> Int { nextID += 1; return nextID }

    @discardableResult
    func button(_ title: String, toggle: Bool = false, flat: Bool = false, tip: String? = nil, _ action: @escaping () -> Void) -> HWND? {
        let id = newID()
        var style = toggle ? dw(BS_AUTOCHECKBOX) | dw(BS_PUSHLIKE) : dw(BS_PUSHBUTTON)
        if flat { style |= dw(BS_FLAT) }
        let h = makeControl("BUTTON", title, style: style | dw(WS_TABSTOP), parent: hwnd, id: id)
        actions[id] = { code in if code == UINT(BN_CLICKED) { action() } }
        if let tip { addTip(h, tip) }
        return h
    }

    @discardableResult
    func label(_ text: String = "", right: Bool = false, font: HFONT? = Fonts.ui) -> HWND? {
        let h = makeControl("STATIC", text, style: (right ? dw(SS_RIGHT) : dw(SS_LEFT)) | dw(SS_NOPREFIX) | dw(SS_ENDELLIPSIS) | dw(SS_CENTERIMAGE), parent: hwnd)
        setFont(h, font)
        return h
    }

    @discardableResult
    func combo(_ options: [String], _ onSelect: @escaping (Int) -> Void) -> HWND? {
        let id = newID()
        let h = makeControl("COMBOBOX", style: dw(CBS_DROPDOWNLIST) | dw(WS_TABSTOP) | dw(WS_VSCROLL), parent: hwnd, id: id)
        for o in options { _ = withWide(o) { send(h, CB_ADDSTRING, 0, LPARAM(Int(bitPattern: $0))) } }
        actions[id] = { code in
            if code == UINT(CBN_SELCHANGE) { let i = Int(send(h, CB_GETCURSEL)); if i >= 0 { onSelect(i) } }
        }
        return h
    }

    func control(_ cls: String, style: DWORD, exStyle: DWORD = 0) -> HWND? {
        makeControl(cls, style: style, exStyle: exStyle, parent: hwnd, id: newID())
    }

    private func addTip(_ h: HWND?, _ text: String) {
        if tooltip == nil {
            tooltip = withWide(TOOLTIPS_CLASSW_String) { cls in
                CreateWindowExW(0, cls, nil, dw(WS_POPUP) | dw(TTS_ALWAYSTIP) | dw(TTS_NOPREFIX), 0, 0, 0, 0, hwnd, nil, hInstance, nil)
            }
            _ = send(tooltip, TTM_SETMAXTIPWIDTH, 0, LPARAM(DPI.px(360)))
        }
        guard let h else { return }
        var ti = TTTOOLINFOW()
        ti.cbSize = UINT(MemoryLayout<TTTOOLINFOW>.size)
        ti.uFlags = UINT(TTF_IDISHWND | TTF_SUBCLASS)
        ti.hwnd = hwnd
        ti.uId = UINT_PTR(UInt(bitPattern: Int(bitPattern: h)))
        var w = text.wide
        w.withUnsafeMutableBufferPointer { p in
            ti.lpszText = p.baseAddress
            _ = send(tooltip, TTM_ADDTOOLW, 0, withUnsafeMutablePointer(to: &ti) { LPARAM(Int(bitPattern: $0)) })
        }
    }

    /// Re-applies fonts after a DPI change.
    func refreshFonts() {
        var child = GetWindow(hwnd, UINT(GW_CHILD))
        while let c = child {
            if SendMessageW(c, UINT(WM_GETFONT), 0, 0) != LRESULT(Int(bitPattern: Fonts.bold.map { UnsafeRawPointer($0) })) {
                setFont(c, Fonts.ui)
            }
            child = GetWindow(c, UINT(GW_HWNDNEXT))
        }
    }

    override func handle(_ msg: UINT, _ w: WPARAM, _ l: LPARAM) -> LRESULT? {
        switch Int32(msg) {
        case WM_COMMAND:
            actions[loword(w)]?(UINT(hiword(w)))
            return 0
        case WM_HSCROLL:
            if let h = HWND(bitPattern: Int(l)) { onScroll?(h, Int32(loword(w))) }
            return 0
        case WM_SIZE:
            let (cw, ch) = clientSize(hwnd)
            onLayout?(cw, ch)
            return 0
        case WM_CTLCOLORSTATIC, WM_CTLCOLORBTN:
            let dc = HDC(bitPattern: UInt(w))
            SetBkMode(dc, TRANSPARENT)
            if let c = HWND(bitPattern: Int(l)), let col = colors[c] { SetTextColor(dc, col) }
            else { SetTextColor(dc, GetSysColor(background == COLOR_WINDOW ? COLOR_WINDOWTEXT : COLOR_BTNTEXT)) }
            return LRESULT(Int(bitPattern: GetSysColorBrush(background)))
        default:
            return nil
        }
    }
}

/// Button text with a symbol in front ("▶ Play").
func titled(_ symbol: String, _ text: String) -> String { symbol.isEmpty ? text : "\(symbol)  \(text)" }
