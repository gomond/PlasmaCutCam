import WinSDK
import Foundation

// A small declarative form layer for the sidebars. A panel is a function returning `[FormRow]`; the
// host creates the Win32 controls, updates them in place when the rows are rebuilt, and lays them
// out top to bottom in a scrolling panel. Rows are rebuilt (through `Tracker`) whenever the model
// properties the panel read change.

struct FormButton {
    var title: String
    var enabled = true
    /// Shown pushed in (tool palette, toggles).
    var checked: Bool? = nil
    var tip: String? = nil
    var action: () -> Void

    init(_ title: String, enabled: Bool = true, checked: Bool? = nil, tip: String? = nil, action: @escaping () -> Void) {
        self.title = title; self.enabled = enabled; self.checked = checked; self.tip = tip; self.action = action
    }
}

struct FormListItem {
    var title: String
    var subtitle: String = ""
    var checked: Bool? = nil
}

enum NoteStyle { case caption, normal, warning, success }

enum FormRowKind {
    case header(String)
    case note(String, NoteStyle)
    case value(String, String, warn: Bool)
    case number(String, value: Double, digits: Int, suffix: String, enabled: Bool, set: (Double) -> Void, button: FormButton?)
    case text(String, value: String, multiline: Bool, placeholder: String, set: (String) -> Void, button: FormButton?)
    case picker(String, options: [String], selected: Int?, set: (Int) -> Void)
    case toggle(String, Bool, enabled: Bool, set: (Bool) -> Void)
    case buttons([FormButton], columns: Int, alignRight: Bool)
    case list([FormListItem], selected: Int?, select: (Int) -> Void, check: ((Int, Bool) -> Void)?)
    case gap
}

struct FormRow {
    var key: String
    var kind: FormRowKind
    var indent = 0

    static func header(_ t: String) -> FormRow { FormRow(key: "h:" + t, kind: .header(t)) }
    static func note(_ t: String, _ s: NoteStyle = .caption, key: String? = nil) -> FormRow { FormRow(key: key ?? "n:" + t.prefix(40), kind: .note(t, s)) }
    static func value(_ label: String, _ v: String, warn: Bool = false) -> FormRow { FormRow(key: "v:" + label, kind: .value(label, v, warn: warn)) }
    static func number(_ label: String, _ v: Double, digits: Int = 2, suffix: String = "", enabled: Bool = true, key: String? = nil,
                       button: FormButton? = nil, set: @escaping (Double) -> Void) -> FormRow {
        FormRow(key: key ?? "num:" + label, kind: .number(label, value: v, digits: digits, suffix: suffix, enabled: enabled, set: set, button: button))
    }
    static func text(_ label: String, _ v: String, multiline: Bool = false, placeholder: String = "", key: String? = nil,
                     button: FormButton? = nil, set: @escaping (String) -> Void) -> FormRow {
        FormRow(key: key ?? "txt:" + label, kind: .text(label, value: v, multiline: multiline, placeholder: placeholder, set: set, button: button))
    }
    static func picker(_ label: String, _ options: [String], _ sel: Int?, key: String? = nil, set: @escaping (Int) -> Void) -> FormRow {
        FormRow(key: key ?? "pick:" + label, kind: .picker(label, options: options, selected: sel, set: set))
    }
    static func toggle(_ label: String, _ on: Bool, enabled: Bool = true, key: String? = nil, set: @escaping (Bool) -> Void) -> FormRow {
        FormRow(key: key ?? "tog:" + label, kind: .toggle(label, on, enabled: enabled, set: set))
    }
    static func buttons(_ b: [FormButton], columns: Int = 0, right: Bool = false, key: String) -> FormRow {
        FormRow(key: "btn:" + key, kind: .buttons(b, columns: columns, alignRight: right))
    }
    static func list(_ items: [FormListItem], selected: Int?, key: String, select: @escaping (Int) -> Void, check: ((Int, Bool) -> Void)? = nil) -> FormRow {
        FormRow(key: "list:" + key, kind: .list(items, selected: selected, select: select, check: check))
    }
    static var gap: FormRow { FormRow(key: "gap:\(UUID())", kind: .gap) }

    func indented(_ n: Int = 1) -> FormRow { var r = self; r.indent = n; return r }

    /// Rows with the same key and shape keep their controls.
    var shape: String {
        switch kind {
        case .header: return "h"
        case .note: return "n"
        case .value: return "v"
        case .number(_, _, _, _, _, _, let b): return "num\(b?.title ?? "-")"
        case .text(_, _, let m, _, _, let b): return "txt\(m)\(b?.title ?? "-")"
        case .picker: return "pick"
        case .toggle: return "tog"
        case .buttons(let b, let c, let r): return "btn\(b.count)/\(c)/\(r)"
        case .list(_, _, _, let c): return "list\(c != nil)"
        case .gap: return "gap"
        }
    }
}

/// Scrolling panel that shows a list of `FormRow`s.
final class FormHost: Window {
    private final class Slot {
        var row: FormRow
        var controls: [HWND] = []
        /// control id → index in `controls` (buttons)
        var label: HWND?
        var editor: HWND?
        var suffix: HWND?
        var height = 0
        init(row: FormRow) { self.row = row }
    }

    private var slots: [Slot] = []
    private var actions: [Int: (UINT) -> Void] = [:]
    private var nextID = 1000
    private var scrollY = 0
    private var contentHeight = 0
    private var suppress = false
    private var noteColors: [HWND: COLORREF] = [:]
    private var headerHandles = Set<HWND>()
    private var listHandlers: [HWND: (Int?, Int, Bool) -> Void] = [:]   // (selected, item, checked)
    /// Edit control → commit closure, for Enter and focus loss.
    private var commits: [HWND: () -> Void] = [:]
    private var reverts: [HWND: () -> Void] = [:]
    private var justCommitted: HWND?
    private var tooltip: HWND?

    static let className = "PCCForm"

    init(parent: HWND?) {
        super.init()
        Window.register(Self.className, background: COLOR_WINDOW)
        create(className: Self.className, style: dw(WS_CHILD) | dw(WS_VISIBLE) | dw(WS_VSCROLL) | dw(WS_CLIPCHILDREN),
               exStyle: dw(WS_EX_CONTROLPARENT), parent: parent)
        tooltip = withWide(TOOLTIPS_CLASSW_String) { cls in
            CreateWindowExW(0, cls, nil, dw(WS_POPUP) | dw(TTS_ALWAYSTIP) | dw(TTS_NOPREFIX), 0, 0, 0, 0, hwnd, nil, hInstance, nil)
        }
        _ = send(tooltip, TTM_SETMAXTIPWIDTH, 0, LPARAM(DPI.px(360)))
    }

    // MARK: Rows

    /// Replaces the rows; controls of rows with the same key and shape are reused.
    func setRows(_ rows: [FormRow]) {
        suppress = true
        defer { suppress = false }
        var old = Dictionary(slots.map { ($0.row.key, $0) }, uniquingKeysWith: { a, _ in a })
        var newSlots: [Slot] = []
        var seen = Set<String>()
        for var r in rows {
            if seen.contains(r.key) { r.key += "#\(newSlots.count)" }
            seen.insert(r.key)
            if let s = old[r.key], s.row.shape == r.shape {
                old[r.key] = nil
                s.row = r
                update(s)
                newSlots.append(s)
            } else {
                let s = Slot(row: r)
                build(s)
                newSlots.append(s)
            }
        }
        for s in old.values { destroy(s) }
        slots = newSlots
        layout()
    }

    /// Drops every control (after a DPI change, so they are made again with the new fonts).
    func reset() {
        for s in slots { destroy(s) }
        slots = []
        scrollY = 0
    }

    private func newID() -> Int { nextID += 1; return nextID }

    private func addTip(_ h: HWND?, _ text: String?) {
        guard let h, let text, let tooltip else { return }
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

    private func label(_ s: Slot, _ text: String, font: HFONT? = Fonts.ui) -> HWND? {
        let h = makeControl("STATIC", text, style: dw(SS_LEFT) | dw(SS_NOPREFIX) | dw(SS_ENDELLIPSIS), parent: hwnd)
        setFont(h, font)
        return h
    }

    private func button(_ s: Slot, _ b: FormButton) -> HWND? {
        let id = newID()
        let style = b.checked != nil ? dw(BS_AUTOCHECKBOX) | dw(BS_PUSHLIKE) : dw(BS_PUSHBUTTON)
        let h = makeControl("BUTTON", b.title, style: style | dw(WS_TABSTOP), parent: hwnd, id: id)
        actions[id] = { [weak self, weak s] code in
            guard let self, let s, code == UINT(BN_CLICKED) else { return }
            self.runButton(slot: s, id: id)
        }
        addTip(h, b.tip)
        return h
    }

    private func buttonsOf(_ row: FormRow) -> [FormButton] {
        switch row.kind {
        case .buttons(let b, _, _): return b
        case .number(_, _, _, _, _, _, let b): return b.map { [$0] } ?? []
        case .text(_, _, _, _, _, let b): return b.map { [$0] } ?? []
        default: return []
        }
    }

    private func runButton(slot s: Slot, id: Int) {
        // finish any typing first (a number field takes its value when it loses focus)
        commitFocused()
        let bs = buttonsOf(s.row)
        let ctls = s.controls.filter { GetDlgCtrlID($0) != 0 && classOf($0) == "Button" }
        guard let i = ctls.firstIndex(where: { GetDlgCtrlID($0) == Int32(id) }), i < bs.count else { return }
        bs[i].action()
    }

    private func classOf(_ h: HWND) -> String {
        var buf = [WCHAR](repeating: 0, count: 64)
        GetClassNameW(h, &buf, 64)
        return String(wide: buf)
    }

    private func edit(_ s: Slot, multiline: Bool) -> HWND? {
        var style = dw(WS_TABSTOP) | dw(ES_AUTOHSCROLL)
        if multiline { style = dw(WS_TABSTOP) | dw(ES_MULTILINE) | dw(ES_AUTOVSCROLL) | dw(ES_WANTRETURN) | dw(WS_VSCROLL) }
        let h = makeControl("EDIT", "", style: style, exStyle: dw(WS_EX_CLIENTEDGE), parent: hwnd, id: newID())
        if let h { subclassEdit(h, multiline: multiline) }
        return h
    }

    private func build(_ s: Slot) {
        let r = s.row
        switch r.kind {
        case .header(let t):
            s.label = label(s, t, font: Fonts.bold)
            if let l = s.label { headerHandles.insert(l) }
        case .note(let t, let style):
            let h = makeControl("STATIC", t, style: dw(SS_LEFT) | dw(SS_NOPREFIX), parent: hwnd)
            setFont(h, style == .caption ? Fonts.small : Fonts.ui)
            s.label = h
            if let h { noteColors[h] = noteColor(style) }
        case .value(let l, _, _):
            s.label = label(s, l)
            s.editor = makeControl("STATIC", "", style: dw(SS_RIGHT) | dw(SS_NOPREFIX) | dw(SS_ENDELLIPSIS), parent: hwnd)
        case .number(let l, _, _, let suf, _, _, let b):
            s.label = label(s, l)
            s.editor = edit(s, multiline: false)
            _ = send(s.editor, EM_SETMARGINS, WPARAM(EC_LEFTMARGIN | EC_RIGHTMARGIN), LPARAM(DPI.px(3) | (DPI.px(3) << 16)))
            SetWindowLongW(s.editor, GWL_STYLE, GetWindowLongW(s.editor, GWL_STYLE) | LONG(ES_RIGHT))
            s.suffix = label(s, suf)
            if let b, let h = button(s, b) { s.controls.append(h) }
        case .text(let l, _, let m, let ph, _, let b):
            if !l.isEmpty { s.label = label(s, l) }
            s.editor = edit(s, multiline: m)
            if !ph.isEmpty { _ = withWide(ph) { send(s.editor, EM_SETCUEBANNER, 1, LPARAM(Int(bitPattern: $0))) } }
            if let b, let h = button(s, b) { s.controls.append(h) }
        case .picker(let l, _, _, _):
            s.label = label(s, l)
            let id = newID()
            s.editor = makeControl("COMBOBOX", style: dw(CBS_DROPDOWNLIST) | dw(WS_TABSTOP) | dw(WS_VSCROLL), parent: hwnd, id: id)
            if let e = s.editor { subclassWheelForwarding(e) }
            actions[id] = { [weak self, weak s] code in
                guard let self, let s, !self.suppress, code == UINT(CBN_SELCHANGE),
                      case .picker(_, _, _, let set) = s.row.kind else { return }
                let i = Int(send(s.editor, CB_GETCURSEL))
                if i >= 0 { set(i) }
            }
        case .toggle(let l, _, _, _):
            let id = newID()
            s.editor = makeControl("BUTTON", l, style: dw(BS_AUTOCHECKBOX) | dw(WS_TABSTOP), parent: hwnd, id: id)
            actions[id] = { [weak self, weak s] code in
                guard let self, let s, !self.suppress, code == UINT(BN_CLICKED), case .toggle(_, _, _, let set) = s.row.kind else { return }
                set(send(s.editor, BM_GETCHECK) == BST_CHECKED)
            }
        case .buttons(let bs, _, _):
            for b in bs { if let h = button(s, b) { s.controls.append(h) } }
        case .list(_, _, _, let check):
            var style = dw(LVS_REPORT) | dw(LVS_NOCOLUMNHEADER) | dw(LVS_SINGLESEL) | dw(LVS_SHOWSELALWAYS) | dw(WS_TABSTOP)
            style |= 0
            let h = makeControl("SysListView32", style: style, exStyle: dw(WS_EX_CLIENTEDGE), parent: hwnd, id: newID())
            var ex = dw(LVS_EX_FULLROWSELECT) | dw(LVS_EX_DOUBLEBUFFER)
            if check != nil { ex |= dw(LVS_EX_CHECKBOXES) }
            _ = send(h, LVM_SETEXTENDEDLISTVIEWSTYLE, WPARAM(ex), LPARAM(ex))
            _ = withWide("") { t in
                var col = LVCOLUMNW()
                col.mask = UINT(LVCF_WIDTH)
                col.cx = 200
                col.pszText = UnsafeMutablePointer(mutating: t)
                return send(h, LVM_INSERTCOLUMNW, 0, withUnsafeMutablePointer(to: &col) { LPARAM(Int(bitPattern: $0)) })
            }
            s.editor = h
            if let h {
                subclassWheelForwarding(h)
                listHandlers[h] = { [weak self, weak s] sel, item, checked in
                    guard let self, let s, !self.suppress, case .list(_, _, let select, let check) = s.row.kind else { return }
                    if let sel { select(sel) } else { check?(item, checked) }
                }
            }
        case .gap:
            break
        }
        for h in [s.label, s.editor, s.suffix].compactMap({ $0 }) { s.controls.insert(h, at: 0) }
        update(s)
    }

    private func noteColor(_ s: NoteStyle) -> COLORREF {
        switch s {
        case .caption: return GetSysColor(COLOR_GRAYTEXT)
        case .normal: return GetSysColor(COLOR_WINDOWTEXT)
        case .warning: return rgb(196, 98, 0)
        case .success: return rgb(16, 124, 16)
        }
    }

    private func setEditText(_ h: HWND?, _ v: String) {
        guard let h else { return }
        if GetFocus() == h && justCommitted != h { return }   // don't overwrite typing
        setText(h, v)
    }

    private func update(_ s: Slot) {
        let r = s.row
        switch r.kind {
        case .header(let t):
            setText(s.label, t)
        case .note(let t, let style):
            setText(s.label, t)
            if let l = s.label { noteColors[l] = noteColor(style); InvalidateRect(l, nil, true) }
        case .value(let l, let v, let warn):
            setText(s.label, l)
            setText(s.editor, v)
            if let e = s.editor {
                if warn { noteColors[e] = noteColor(.warning) } else { noteColors[e] = nil }
                InvalidateRect(e, nil, true)
            }
        case .number(let l, let v, let digits, let suf, let enabled, let set, let b):
            setText(s.label, l)
            setText(s.suffix, suf)
            setEditText(s.editor, Self.format(v, digits))
            enable(s.editor, enabled)
            if let e = s.editor {
                commits[e] = { [weak self, weak s] in
                    guard let s, let self else { return }
                    let t = getText(s.editor).replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)
                    if let d = Self.parse(t), d.isFinite {
                        if Self.format(d, digits) != Self.format(v, digits) { set(d) }
                        self.justCommitted = e
                        setText(e, Self.format(d, digits))
                    } else {
                        beep()
                        setText(e, Self.format(v, digits))
                    }
                }
                reverts[e] = { setText(e, Self.format(v, digits)) }
            }
            if let b { updateButtons(s, [b]) }
        case .text(let l, let v, _, _, let set, let b):
            setText(s.label, l)
            setEditText(s.editor, v)
            if let e = s.editor {
                commits[e] = { [weak self] in
                    let t = getText(e).replacingOccurrences(of: "\r\n", with: "\n")
                    if t != v { set(t) }
                    self?.justCommitted = e
                }
                reverts[e] = { setText(e, v.replacingOccurrences(of: "\n", with: "\r\n")) }
            }
            if let b { updateButtons(s, [b]) }
        case .picker(let l, let options, let sel, _):
            setText(s.label, l)
            guard let e = s.editor else { break }
            let count = Int(send(e, CB_GETCOUNT))
            var same = count == options.count
            if same {
                for (i, o) in options.enumerated() {
                    var buf = [WCHAR](repeating: 0, count: Int(send(e, CB_GETLBTEXTLEN, WPARAM(i))) + 1)
                    _ = buf.withUnsafeMutableBufferPointer { send(e, CB_GETLBTEXT, WPARAM(i), LPARAM(Int(bitPattern: $0.baseAddress))) }
                    if String(wide: buf) != o { same = false; break }
                }
            }
            if !same {
                _ = send(e, CB_RESETCONTENT)
                for o in options { _ = withWide(o) { send(e, CB_ADDSTRING, 0, LPARAM(Int(bitPattern: $0))) } }
                // let the drop-down list be wider than the box, so long names (post processors) show whole
                let widest = options.map { Fonts.textSize($0, font: Fonts.ui).w }.max() ?? 0
                _ = send(e, CB_SETDROPPEDWIDTH, WPARAM(widest + DPI.px(16)))
            }
            let want = sel.map { WPARAM($0) } ?? WPARAM(bitPattern: -1)
            if send(e, CB_GETCURSEL) != LRESULT(Int(bitPattern: UInt(want))) { _ = send(e, CB_SETCURSEL, want) }
        case .toggle(let l, let on, let enabled, _):
            setText(s.editor, l)
            _ = send(s.editor, BM_SETCHECK, WPARAM(on ? BST_CHECKED : BST_UNCHECKED))
            enable(s.editor, enabled)
        case .buttons(let bs, _, _):
            updateButtons(s, bs)
        case .list(let items, let sel, _, let check):
            guard let h = s.editor else { break }
            let count = Int(send(h, LVM_GETITEMCOUNT))
            if count != items.count {
                _ = send(h, LVM_DELETEALLITEMS)
                for i in items.indices {
                    var it = LVITEMW()
                    it.mask = UINT(LVIF_TEXT)
                    it.iItem = Int32(i)
                    _ = withWide("") { t in
                        it.pszText = UnsafeMutablePointer(mutating: t)
                        return send(h, LVM_INSERTITEMW, 0, withUnsafeMutablePointer(to: &it) { LPARAM(Int(bitPattern: $0)) })
                    }
                }
            }
            for (i, item) in items.enumerated() {
                let text = item.subtitle.isEmpty ? item.title : "\(item.title)   \u{2014}  \(item.subtitle)"
                var it = LVITEMW()
                it.mask = UINT(LVIF_TEXT)
                it.iItem = Int32(i)
                _ = withWide(text) { t in
                    it.pszText = UnsafeMutablePointer(mutating: t)
                    return send(h, LVM_SETITEMTEXTW, WPARAM(i), withUnsafeMutablePointer(to: &it) { LPARAM(Int(bitPattern: $0)) })
                }
                var st = LVITEMW()
                st.stateMask = UINT(LVIS_SELECTED | LVIS_FOCUSED) | (check != nil ? UINT(LVIS_STATEIMAGEMASK) : 0)
                st.state = (i == sel ? UINT(LVIS_SELECTED | LVIS_FOCUSED) : 0)
                if check != nil { st.state |= UINT((item.checked == true ? 2 : 1) << 12) }
                _ = send(h, LVM_SETITEMSTATE, WPARAM(i), withUnsafeMutablePointer(to: &st) { LPARAM(Int(bitPattern: $0)) })
            }
        case .gap:
            break
        }
    }

    private func updateButtons(_ s: Slot, _ bs: [FormButton]) {
        let hs = s.controls.filter { classOf($0) == "Button" && $0 != s.editor }
        for (h, b) in zip(hs, bs) {
            setText(h, b.title)
            enable(h, b.enabled)
            if let c = b.checked { _ = send(h, BM_SETCHECK, WPARAM(c ? BST_CHECKED : BST_UNCHECKED)) }
        }
    }

    private func destroy(_ s: Slot) {
        for h in s.controls {
            commits[h] = nil; reverts[h] = nil; noteColors[h] = nil; listHandlers[h] = nil
            headerHandles.remove(h)
            actions[Int(GetDlgCtrlID(h))] = nil
            DestroyWindow(h)
        }
        s.controls = []
    }

    static func format(_ v: Double, _ digits: Int) -> String {
        var s = String(format: "%.\(digits)f", v)
        if s.contains(".") {
            while s.hasSuffix("0") { s.removeLast() }
            if s.hasSuffix(".") { s.removeLast() }
        }
        if s == "-0" { s = "0" }
        return s
    }

    static func parse(_ t: String) -> Double? { Double(t) }

    // MARK: Layout

    private var rowH: Int { max(DPI.px(24), Fonts.lineHeight + DPI.px(10)) }

    func layout() {
        guard let hwnd else { return }
        let (w, h) = clientSize(hwnd)
        let pad = DPI.px(12)
        let gapY = DPI.px(4)
        var y = pad - scrollY
        let inner = w - 2 * pad
        let suffixW = DPI.px(64)
        let editW = DPI.px(78)
        let btnPad = DPI.px(18)
        var defer_ = BeginDeferWindowPos(Int32(slots.count * 3))
        func place(_ h: HWND?, _ x: Int, _ yy: Int, _ ww: Int, _ hh: Int) {
            guard let h else { return }
            if let d = defer_ {
                defer_ = DeferWindowPos(d, h, nil, Int32(x), Int32(yy), Int32(max(ww, 0)), Int32(max(hh, 0)), UINT(SWP_NOZORDER | SWP_NOACTIVATE))
            } else {
                move(h, x, yy, ww, hh)
            }
        }
        let ctlH = rowH - DPI.px(2)
        let textOff = (ctlH - Fonts.lineHeight) / 2
        for (k, s) in slots.enumerated() {
            let x0 = pad + s.row.indent * DPI.px(18)
            let width = inner - s.row.indent * DPI.px(18)
            switch s.row.kind {
            case .header:
                if k > 0 { y += DPI.px(12) }
                place(s.label, x0, y, width, Fonts.lineHeight + DPI.px(4))
                s.height = Fonts.lineHeight + DPI.px(6)
            case .note(let t, let style):
                let hh = Fonts.wrappedHeight(t, font: style == .caption ? Fonts.small : Fonts.ui, width: width)
                place(s.label, x0, y, width, hh + DPI.px(2))
                s.height = hh + DPI.px(2)
            case .value:
                let lw = width * 45 / 100
                place(s.label, x0, y + textOff, lw, Fonts.lineHeight + 2)
                place(s.editor, x0 + lw, y + textOff, width - lw, Fonts.lineHeight + 2)
                s.height = rowH
            case .number(_, _, _, _, _, _, let b):
                var right = x0 + width
                if let bh = s.controls.first(where: { classOf($0) == "Button" }), let b {
                    let bw = Fonts.textSize(b.title, font: Fonts.ui).w + btnPad
                    place(bh, right - bw, y, bw, ctlH)
                    right -= bw + DPI.px(6)
                }
                let sw = s.row.indent >= 0 ? suffixW : 0
                place(s.suffix, right - sw + DPI.px(4), y + textOff, sw - DPI.px(4), Fonts.lineHeight + 2)
                place(s.editor, right - sw - editW, y, editW, ctlH)
                place(s.label, x0, y + textOff, right - sw - editW - x0 - DPI.px(6), Fonts.lineHeight + 2)
                s.height = rowH
            case .text(let l, _, let m, _, _, let b):
                var right = x0 + width
                if let bh = s.controls.first(where: { classOf($0) == "Button" }), let b {
                    let bw = Fonts.textSize(b.title, font: Fonts.ui).w + btnPad
                    place(bh, right - bw, y, bw, ctlH)
                    right -= bw + DPI.px(6)
                }
                let lw = l.isEmpty ? 0 : width * 35 / 100
                place(s.label, x0, y + textOff, lw, Fonts.lineHeight + 2)
                let eh = m ? ctlH * 3 : ctlH
                place(s.editor, x0 + lw, y, right - x0 - lw, eh)
                s.height = eh + DPI.px(2)
            case .picker:
                let lw = width * 40 / 100
                place(s.label, x0, y + textOff, lw, Fonts.lineHeight + 2)
                place(s.editor, x0 + lw, y, width - lw, DPI.px(300))
                s.height = rowH
            case .toggle:
                place(s.editor, x0, y, width, ctlH)
                s.height = rowH
            case .buttons(let bs, let columns, let right):
                let hs = s.controls
                if columns > 0 {
                    let cw = (width - (columns - 1) * DPI.px(6)) / columns
                    let bh = ctlH + DPI.px(6)
                    for (i, h) in hs.enumerated() {
                        place(h, x0 + (i % columns) * (cw + DPI.px(6)), y + (i / columns) * (bh + DPI.px(6)), cw, bh)
                    }
                    let rows = (hs.count + columns - 1) / columns
                    s.height = rows * (bh + DPI.px(6))
                } else {
                    var widths = bs.map { Fonts.textSize($0.title, font: Fonts.ui).w + btnPad }
                    let total = widths.reduce(0, +) + DPI.px(6) * max(0, widths.count - 1)
                    if total > width {   // shrink to fit
                        let f = Double(width - DPI.px(6) * max(0, widths.count - 1)) / Double(max(total, 1))
                        widths = widths.map { Int(Double($0) * f) }
                    }
                    var x = right ? x0 + width - min(total, width) : x0
                    for (h, bw) in zip(hs, widths) {
                        place(h, x, y, bw, ctlH)
                        x += bw + DPI.px(6)
                    }
                    s.height = rowH
                }
            case .list(let items, _, _, _):
                let itemH = max(DPI.px(22), Fonts.lineHeight + DPI.px(6))
                let hh = max(1, items.count) * itemH + DPI.px(6)
                place(s.editor, x0, y, width, hh)
                if let e = s.editor {
                    _ = send(e, LVM_SETCOLUMNWIDTH, 0, LPARAM(width - DPI.px(8)))
                }
                s.height = hh + DPI.px(2)
            case .gap:
                s.height = DPI.px(6)
            }
            y += s.height + gapY
        }
        if let d = defer_ { EndDeferWindowPos(d) }
        contentHeight = y + scrollY + pad
        // scroll bar
        var si = SCROLLINFO()
        si.cbSize = UINT(MemoryLayout<SCROLLINFO>.size)
        si.fMask = UINT(SIF_RANGE | SIF_PAGE | SIF_POS)
        si.nMin = 0
        si.nMax = Int32(contentHeight)
        si.nPage = UINT(h)
        si.nPos = Int32(scrollY)
        SetScrollInfo(hwnd, SB_VERT, &si, true)
        let maxScroll = max(0, contentHeight - h)
        if scrollY > maxScroll { scrollY = maxScroll; layout() }
    }

    private func scroll(to v: Int) {
        let (_, h) = clientSize(hwnd)
        let nv = max(0, min(v, contentHeight - h))
        guard nv != scrollY else { return }
        scrollY = nv
        layout()
        InvalidateRect(hwnd, nil, true)
    }

    // MARK: Editing

    /// Commits the edit control that has the keyboard (before a button runs or a menu command).
    func commitFocused() {
        if let f = GetFocus(), let c = commits[f] { c() }
    }

    private func subclassEdit(_ h: HWND, multiline: Bool) {
        let me = Unmanaged.passUnretained(self).toOpaque()
        SetWindowSubclass(h, editSubclassProc, multiline ? 2 : 1, DWORD_PTR(UInt(bitPattern: Int(bitPattern: me))))
    }

    private func subclassWheelForwarding(_ h: HWND) {
        SetWindowSubclass(h, wheelSubclassProc, 3, 0)
    }

    fileprivate func editKey(_ h: HWND, _ vk: Int32, multiline: Bool) -> Bool {
        if vk == VK_RETURN && !(multiline && !ctrlDown) {
            commits[h]?()
            SendMessageW(h, UINT(EM_SETSEL), 0, -1)
            return true
        }
        if vk == VK_ESCAPE {
            reverts[h]?()
            return true
        }
        return false
    }

    fileprivate func editLostFocus(_ h: HWND) {
        commits[h]?()
        if justCommitted == h { justCommitted = nil }
    }

    // MARK: Messages

    override func handle(_ msg: UINT, _ w: WPARAM, _ l: LPARAM) -> LRESULT? {
        switch Int32(msg) {
        case WM_COMMAND:
            let id = loword(w), code = UINT(hiword(w))
            if code == UINT(EN_KILLFOCUS), let h = HWND(bitPattern: Int(l)) { editLostFocus(h); return 0 }
            if code == UINT(EN_SETFOCUS), let h = HWND(bitPattern: Int(l)) {
                if justCommitted != h { justCommitted = nil }
                ensureVisible(h)
            }
            actions[id]?(code)
            return 0
        case WM_NOTIFY:
            guard let nm = UnsafePointer<NMHDR>(bitPattern: Int(l)) else { return 0 }
            let from = nm.pointee.hwndFrom
            if nm.pointee.code == u32(LVN_ITEMCHANGED), let from, let handler = listHandlers[from], !suppress {
                let lv = UnsafeRawPointer(nm).assumingMemoryBound(to: NMLISTVIEW.self).pointee
                let selNow = lv.uNewState & UINT(LVIS_SELECTED) != 0, selBefore = lv.uOldState & UINT(LVIS_SELECTED) != 0
                if selNow && !selBefore { handler(Int(lv.iItem), Int(lv.iItem), false) }
                let imgNow = (lv.uNewState & UINT(LVIS_STATEIMAGEMASK)) >> 12, imgBefore = (lv.uOldState & UINT(LVIS_STATEIMAGEMASK)) >> 12
                if imgNow != imgBefore && imgBefore != 0 && imgNow != 0 { handler(nil, Int(lv.iItem), imgNow == 2) }
            }
            return 0
        case WM_CTLCOLORSTATIC:
            let dc = HDC(bitPattern: UInt(w))
            let ctl = HWND(bitPattern: Int(l))
            SetBkMode(dc, TRANSPARENT)
            if let ctl, let c = noteColors[ctl] { SetTextColor(dc, c) } else { SetTextColor(dc, GetSysColor(COLOR_WINDOWTEXT)) }
            if let ctl, classOf(ctl) == "Button" { SetBkColor(dc, GetSysColor(COLOR_WINDOW)) }
            return LRESULT(Int(bitPattern: GetSysColorBrush(COLOR_WINDOW)))
        case WM_SIZE:
            layout()
            return 0
        case WM_VSCROLL:
            let (_, h) = clientSize(hwnd)
            switch Int32(loword(w)) {
            case SB_LINEUP: scroll(to: scrollY - rowH)
            case SB_LINEDOWN: scroll(to: scrollY + rowH)
            case SB_PAGEUP: scroll(to: scrollY - h + rowH)
            case SB_PAGEDOWN: scroll(to: scrollY + h - rowH)
            case SB_THUMBTRACK, SB_THUMBPOSITION:
                var si = SCROLLINFO()
                si.cbSize = UINT(MemoryLayout<SCROLLINFO>.size)
                si.fMask = UINT(SIF_TRACKPOS)
                GetScrollInfo(hwnd, SB_VERT, &si)
                scroll(to: Int(si.nTrackPos))
            case SB_TOP: scroll(to: 0)
            case SB_BOTTOM: scroll(to: contentHeight)
            default: break
            }
            return 0
        case WM_MOUSEWHEEL:
            scroll(to: scrollY - wheelDelta(w) * rowH * 3 / 120)
            return 0
        case WM_LBUTTONDOWN:
            SetFocus(hwnd)   // clicking empty space finishes typing
            return 0
        default:
            return nil
        }
    }

    private func ensureVisible(_ h: HWND) {
        var r = RECT()
        GetWindowRect(h, &r)
        var p = POINT(x: r.left, y: r.top)
        ScreenToClient(hwnd, &p)
        let (_, ch) = clientSize(hwnd)
        let ht = Int(r.bottom - r.top)
        if p.y < 0 { scroll(to: scrollY + Int(p.y) - DPI.px(8)) }
        else if Int(p.y) + ht > ch { scroll(to: scrollY + Int(p.y) + ht - ch + DPI.px(8)) }
    }
}

let TOOLTIPS_CLASSW_String = "tooltips_class32"

private let editSubclassProc: SUBCLASSPROC = { h, msg, w, l, id, ref in
    let host = Unmanaged<FormHost>.fromOpaque(UnsafeRawPointer(bitPattern: UInt(ref))!).takeUnretainedValue()
    switch Int32(msg) {
    case WM_GETDLGCODE:
        if let m = UnsafePointer<MSG>(bitPattern: Int(l)), m.pointee.message == UINT(WM_KEYDOWN),
           Int32(m.pointee.wParam) == VK_RETURN || Int32(m.pointee.wParam) == VK_ESCAPE {
            return LRESULT(DLGC_WANTALLKEYS)
        }
    case WM_KEYDOWN:
        if let h, host.editKey(h, Int32(w), multiline: id == 2) { return 0 }
    case WM_CHAR:
        // no beep for Return / Esc in a single-line edit
        if id == 1 && (w == 13 || w == 27) { return 0 }
    default: break
    }
    return DefSubclassProc(h, msg, w, l)
}

/// Combo boxes and lists pass the mouse wheel to the panel, so scrolling the sidebar never changes a value.
private let wheelSubclassProc: SUBCLASSPROC = { h, msg, w, l, _, _ in
    if msg == UINT(WM_MOUSEWHEEL) {
        let dropped = send(h, CB_GETDROPPEDSTATE) != 0
        var cls = [WCHAR](repeating: 0, count: 32)
        GetClassNameW(h, &cls, 32)
        if String(wide: cls) == "ComboBox" && dropped { return DefSubclassProc(h, msg, w, l) }
        return SendMessageW(GetParent(h), msg, w, l)
    }
    return DefSubclassProc(h, msg, w, l)
}
