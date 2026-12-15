import WinSDK
import Foundation
import CAMCore

/// The PlasmaCutCam window (port of ContentView, the toolbar, menus and bars).
final class MainWindow: Window {
    static weak var shared: MainWindow?

    let model: AppModel
    let panelState = PanelState()
    private var trackers: [Tracker] = []

    // children
    private var toolbar: Panel!
    private var tabs: HWND?
    private var sheetForm: FormHost!
    private var editForm: FormHost!
    private(set) var sheet: SheetCanvas!
    private(set) var sketch: SketchCanvas!
    private var banner: Panel!
    private var simBar: Panel!
    private var statusBar: Panel!
    private var editStatus: Panel!
    private var gcodePanel: Panel!

    // toolbar buttons
    private var tbImport, tbNest, tbFit, tbEdit, tbLeads, tbRapids, tbShowLeads, tbDims, tbGCode, tbPost: HWND?
    // banner
    private var bannerText, bannerDetail, bannerButton, progress: HWND?
    // simulation bar
    private var simPlay, simStopBtn, simSlider, simTimeLabel, simSpeed: HWND?
    // status bar
    private var stCursor, stStats, stWarnings, stMessage, stClose: HWND?
    // editor status bar
    private var esCursor, esSnap, esTyped, esMessage, esClose: HWND?
    // G-code panel
    private var gcodeTitle, gcodeCopy, gcodeSave, gcodeText: HWND?
    private var gcodeShown = ""

    // layout
    private var sidebarWidth = 370.0   // points
    private var gcodeWidth = 340.0
    private enum Split { case sidebar, gcode }
    private var splitDrag: (Split, startX: Int, startW: Double)?
    private var splitRects: [(Split, RECT)] = []

    static let className = "PlasmaCutCamMain"

    init(model: AppModel) {
        self.model = model
        super.init()
        MainWindow.shared = self
        let settings = WindowSettings.load()
        sidebarWidth = settings.sidebarWidth
        gcodeWidth = settings.gcodeWidth
        Window.register(Self.className, background: COLOR_BTNFACE)
        create(className: Self.className, title: "PlasmaCutCam",
               style: dw(WS_OVERLAPPEDWINDOW) | dw(WS_CLIPCHILDREN),
               x: Int(CW_USEDEFAULT), y: Int(CW_USEDEFAULT), w: 1400, h: 900)
        UI.target = hwnd
        Dialogs.owner = hwnd
        DPI.scale = Double(GetDpiForWindow(hwnd)) / 96
        Fonts.make()
        // size for this monitor
        if let r = settings.frame {
            var rc = RECT(left: LONG(r[0]), top: LONG(r[1]), right: LONG(r[2]), bottom: LONG(r[3]))
            if MonitorFromRect(&rc, DWORD(MONITOR_DEFAULTTONULL)) != nil {
                SetWindowPos(hwnd, nil, rc.left, rc.top, rc.right - rc.left, rc.bottom - rc.top, UINT(SWP_NOZORDER))
            }
        } else {
            SetWindowPos(hwnd, nil, 0, 0, Int32(DPI.px(1400)), Int32(DPI.px(900)), UINT(SWP_NOZORDER | SWP_NOMOVE))
        }
        SetMenu(hwnd, buildMenuBar())
        buildChildren()
        DragAcceptFiles(hwnd, true)
        trackers.append(Tracker { [weak self] in self?.refreshSidebar() })
        trackers.append(Tracker { [weak self] in self?.refreshBars() })
        trackers.append(Tracker { [weak self] in self?.refreshLayout() })
        trackers.append(Tracker { [weak self] in self?.refreshGCode() })
        trackers.append(Tracker { [weak self] in self?.refreshTitle() })
    }

    func show(maximized: Bool) {
        ShowWindow(hwnd, maximized || WindowSettings.load().maximized ? SW_SHOWMAXIMIZED : SW_SHOWNORMAL)
        UpdateWindow(hwnd)
        SetFocus(sheet.hwnd)
    }

    func focusCanvas() {
        SetFocus(model.editingDrawingID != nil ? sketch.hwnd : sheet.hwnd)
    }

    // MARK: Children

    private func buildChildren() {
        // toolbar
        toolbar = Panel(parent: hwnd)
        tbImport = toolbar.button("\u{2B07}  Import", tip: "Import DXF / SVG (Ctrl+I)") { [model] in model.importDrawingPanel() }
        tbNest = toolbar.button("\u{25A6}  Nest", tip: "Nest all parts on the sheet (Ctrl+K)") { [model] in model.nest() }
        tbFit = toolbar.button("\u{2922}  Fit", tip: "Zoom to fit (F, Ctrl+0, or double-click)") { [weak self] in self?.zoomToFit() }
        tbEdit = toolbar.button("\u{270E}  Edit Drawing", tip: "Edit the selected part's drawing (Ctrl+Shift+E, or double-click the part)") { [model] in model.editSelectedDrawing() }
        tbLeads = toolbar.button("\u{2316}  Edit Leads", toggle: true, tip: "Move lead-ins and pierce points (L)") { [model] in model.editLeads.toggle() }
        tbRapids = toolbar.button("Rapids", toggle: true, tip: "Show rapid moves") { [model] in model.showRapids.toggle() }
        tbShowLeads = toolbar.button("Leads", toggle: true, tip: "Show lead-ins / lead-outs") { [model] in model.showLeads.toggle() }
        tbDims = toolbar.button("Dimensions", toggle: true,
                                tip: "Show dimensions of the parts, or of the selected parts (Ctrl+Alt+D). Only shown, never saved or cut.") { [model] in model.showDimensions.toggle() }
        tbGCode = toolbar.button("G-code", toggle: true, tip: "Show G-code (Ctrl+G)") { [model] in model.showGCode.toggle() }
        tbPost = toolbar.button("\u{2B06}  Post G-code", tip: "Run the post processor and save G-code (Ctrl+E)") { [model] in model.exportGCode() }
        toolbar.onLayout = { [weak self] w, h in self?.layoutToolbar(w, h) }

        // sidebar
        tabs = makeControl("SysTabControl32", style: dw(WS_CLIPSIBLINGS) | dw(TCS_FOCUSNEVER), parent: hwnd, id: 50)
        for (i, t) in SidebarTab.allCases.enumerated() {
            var item = TCITEMW()
            item.mask = UINT(TCIF_TEXT)
            _ = withWide(t.rawValue) { s in
                item.pszText = UnsafeMutablePointer(mutating: s)
                return send(tabs, TCM_INSERTITEMW, WPARAM(i), withUnsafeMutablePointer(to: &item) { LPARAM(Int(bitPattern: $0)) })
            }
        }
        sheetForm = FormHost(parent: hwnd)
        editForm = FormHost(parent: hwnd)

        // canvases
        sheet = SheetCanvas(model: model, parent: hwnd)
        sketch = SketchCanvas(model: model, parent: hwnd)

        // banner over the canvas (nesting progress / lead-in editing)
        banner = Panel(parent: hwnd, background: COLOR_INFOBK)
        bannerText = banner.label("", font: Fonts.bold)
        bannerDetail = makeControl("STATIC", style: dw(SS_LEFT) | dw(SS_NOPREFIX), parent: banner.hwnd)
        setFont(bannerDetail, Fonts.small)
        progress = banner.control("msctls_progress32", style: 0)
        _ = send(progress, PBM_SETRANGE32, 0, 1000)
        bannerButton = banner.button("Cancel") { [model] in
            if model.nestProgress != nil { model.cancelNest() } else { model.editLeads = false }
        }
        banner.onLayout = { [weak self] w, h in self?.layoutBanner(w, h) }

        // simulation bar
        simBar = Panel(parent: hwnd)
        simPlay = simBar.button("\u{25B6}", tip: "Play / pause simulation (space)") { [model] in model.simToggle() }
        simStopBtn = simBar.button("\u{25A0}", tip: "Stop simulation") { [model] in model.simStop() }
        simSlider = simBar.control("msctls_trackbar32", style: dw(TBS_HORZ) | dw(TBS_NOTICKS) | dw(WS_TABSTOP))
        _ = send(simSlider, TBM_SETRANGEMIN, 0, 0)
        _ = send(simSlider, TBM_SETRANGEMAX, 1, 10000)
        simTimeLabel = simBar.label("0:00 / 0:00", right: true)
        let speeds: [Double] = [1, 2, 5, 10, 25, 50, 100]
        simSpeed = simBar.combo(speeds.map { "\(Int($0))\u{00D7}" }) { [model] i in model.simSpeed = speeds[i] }
        simBar.onScroll = { [model] h, _ in
            let v = Double(send(h, TBM_GETPOS)) / 10000
            model.simActive = true
            model.simTime = v * model.timeline.total
        }
        simBar.onLayout = { [weak self] w, h in self?.layoutSimBar(w, h) }

        // status bar
        statusBar = Panel(parent: hwnd)
        stCursor = statusBar.label("", font: Fonts.small)
        stStats = statusBar.label("", font: Fonts.small)
        stWarnings = statusBar.button("", flat: true) { [model] in model.tab = .job }
        setFont(stWarnings, Fonts.small)
        stMessage = statusBar.label("", right: true, font: Fonts.small)
        statusBar.colors[stMessage!] = GetSysColor(COLOR_GRAYTEXT)
        stClose = statusBar.button("\u{2715}", flat: true) { [model] in model.message = nil }
        setFont(stClose, Fonts.small)
        statusBar.onLayout = { [weak self] w, h in self?.layoutStatus(w, h) }

        // editor status bar
        editStatus = Panel(parent: hwnd)
        esCursor = editStatus.label("", font: Fonts.small)
        esSnap = editStatus.label("", font: Fonts.small)
        editStatus.colors[esSnap!] = rgb(196, 98, 0)
        esTyped = editStatus.label("", font: Fonts.small)
        editStatus.colors[esTyped!] = rgb(0, 90, 180)
        esMessage = editStatus.label("", right: true, font: Fonts.small)
        editStatus.colors[esMessage!] = GetSysColor(COLOR_GRAYTEXT)
        esClose = editStatus.button("\u{2715}", flat: true) { [model] in model.message = nil }
        setFont(esClose, Fonts.small)
        editStatus.onLayout = { [weak self] w, h in self?.layoutEditStatus(w, h) }

        // G-code panel
        gcodePanel = Panel(parent: hwnd)
        gcodeTitle = gcodePanel.label("G-code", font: Fonts.bold)
        gcodeCopy = gcodePanel.button("Copy") { [model] in Dialogs.copyToClipboard(model.gcode.replacingOccurrences(of: "\n", with: "\r\n")) }
        gcodeSave = gcodePanel.button("Save\u{2026}") { [model] in model.exportGCode() }
        gcodeText = gcodePanel.control("EDIT", style: dw(ES_MULTILINE) | dw(ES_READONLY) | dw(WS_VSCROLL) | dw(WS_HSCROLL) | dw(ES_AUTOVSCROLL) | dw(ES_AUTOHSCROLL),
                                       exStyle: dw(WS_EX_CLIENTEDGE))
        setFont(gcodeText, Fonts.mono)
        _ = send(gcodeText, EM_SETLIMITTEXT, 0x7FFFFFFE, 0)
        gcodePanel.onLayout = { [weak self] w, h in self?.layoutGCode(w, h) }
    }

    func zoomToFit() {
        if model.editingDrawingID != nil { model.sketchFitRequest += 1 } else { model.fitRequest += 1 }
    }

    // MARK: Refresh (re-run when what they read changes)

    private func refreshSidebar() {
        let bar = Sidebar(model: model, state: panelState)
        if model.editingDrawingID != nil {
            editForm.setRows(bar.drawingEditor())
        } else {
            let i = SidebarTab.allCases.firstIndex(of: model.tab) ?? 0
            if send(tabs, TCM_GETCURSEL) != i { _ = send(tabs, TCM_SETCURSEL, WPARAM(i)) }
            switch model.tab {
            case .parts: sheetForm.setRows(bar.parts())
            case .operations: sheetForm.setRows(bar.operations())
            case .tools: sheetForm.setRows(bar.tools())
            case .job: sheetForm.setRows(bar.job())
            }
        }
    }

    private func refreshBars() {
        let editing = model.editingDrawingID != nil
        let p = model.project
        // toolbar
        enable(tbNest, !p.drawings.isEmpty && model.nestProgress == nil && !editing)
        enable(tbEdit, !editing && model.drawingToEdit != nil)
        enable(tbLeads, !p.placements.isEmpty && !editing)
        for (h, on) in [(tbLeads, model.editLeads), (tbRapids, model.showRapids), (tbShowLeads, model.showLeads), (tbDims, model.showDimensions), (tbGCode, model.showGCode)] {
            _ = send(h, BM_SETCHECK, WPARAM(on ? BST_CHECKED : BST_UNCHECKED))
        }
        // simulation
        let total = model.timeline.total
        setText(simPlay, model.simPlaying ? "\u{275A}\u{275A}" : "\u{25B6}")
        enable(simPlay, total > 0)
        enable(simStopBtn, model.simActive)
        let pos = total > 0 ? Int(model.simTime / total * 10000) : 0
        if GetCapture() != simSlider, send(simSlider, TBM_GETPOS) != pos { _ = send(simSlider, TBM_SETPOS, 1, LPARAM(pos)) }
        setText(simTimeLabel, "\(timeString(model.simTime)) / \(timeString(total))")
        let speeds: [Double] = [1, 2, 5, 10, 25, 50, 100]
        let si = speeds.firstIndex(of: model.simSpeed) ?? 2
        if send(simSpeed, CB_GETCURSEL) != si { _ = send(simSpeed, CB_SETCURSEL, WPARAM(si)) }
        // status
        if let c = model.cursor { setText(stCursor, "X \(model.fmtLen(c.x))   Y \(model.fmtLen(c.y))") } else { setText(stCursor, "") }
        setText(stStats, "\(model.stats.pierces) pierces \u{2022} \(model.fmtLen(model.stats.cutLength)) \(p.units.label) cut \u{2022} \(timeString(model.stats.seconds))")
        let wc = model.toolpath.warnings.count
        setText(stWarnings, wc > 0 ? "\u{26A0} \(wc) warning\(wc == 1 ? "" : "s")" : "")
        setVisible(stWarnings, wc > 0)
        setText(stMessage, model.message ?? "")
        setVisible(stClose, model.message != nil)
        // editor status
        if let c = model.sketchCursor { setText(esCursor, "X \(model.fmtLen(c.x))   Y \(model.fmtLen(c.y))") } else { setText(esCursor, "") }
        let snapping = model.sketchSnapKind != .none && model.sketchTool != .select && model.sketchTool != .trim
        setText(esSnap, snapping ? "snap: \(snapName(model.sketchSnapKind))" : "")
        setText(esTyped, model.sketchInput.isEmpty ? "" : "Typed: \(model.sketchInput)   (Return to use, Esc to clear)")
        setText(esMessage, model.message ?? "")
        setVisible(esClose, model.message != nil)
        // banner
        if let f = model.nestProgress {
            setText(bannerText, "Nesting\u{2026}")
            setText(bannerButton, "Cancel")
            _ = send(progress, PBM_SETPOS, WPARAM(Int(f * 1000)))
        } else if model.editLeads {
            setText(bannerText, "Editing lead-ins")
            setText(bannerDetail, "Click a contour to start its cut there \u{00B7} drag a pierce point to slide it along its contour \u{00B7} Alt-drag to place it anywhere \u{00B7} right-click for hole/outline side and reset. Applies to every copy of the part.")
            setText(bannerButton, "Done")
        }
        if let s = statusBar { layoutStatus(clientSize(s.hwnd).w, clientSize(s.hwnd).h) }
        if let s = editStatus { layoutEditStatus(clientSize(s.hwnd).w, clientSize(s.hwnd).h) }
    }

    private func snapName(_ k: Sketch.SnapKind) -> String {
        switch k {
        case .end: return "end point"
        case .mid: return "mid point"
        case .center: return "centre"
        case .intersection: return "intersection"
        case .grid: return "grid"
        case .none: return ""
        }
    }

    private func refreshLayout() {
        _ = model.editingDrawingID
        _ = model.showGCode
        _ = model.nestProgress != nil
        _ = model.editLeads
        layout()
    }

    private func refreshGCode() {
        guard model.showGCode && model.editingDrawingID == nil else { return }
        let g = model.gcode
        guard g != gcodeShown else { return }
        gcodeShown = g
        setText(gcodeText, g.replacingOccurrences(of: "\n", with: "\r\n"))
    }

    private func refreshTitle() {
        let p = model.project
        let sub = model.editingDrawing.map { "Editing \($0.name)" } ?? model.currentPost.name
        setText(hwnd, "\(p.name)\(model.isDirty ? "*" : "") \u{2014} \(sub) \u{2014} PlasmaCutCam")
    }

    // MARK: Layout

    private func layout() {
        guard let hwnd, sheet != nil else { return }
        let (w, h) = clientSize(hwnd)
        let editing = model.editingDrawingID != nil
        let tbH = DPI.px(40)
        let split = DPI.px(5)
        let sbW = min(max(DPI.px(sidebarWidth), DPI.px(300)), w / 2)
        let showG = model.showGCode && !editing
        let gW = showG ? min(max(DPI.px(gcodeWidth), DPI.px(220)), w / 3) : 0
        let top = tbH
        let bodyH = h - top
        move(toolbar.hwnd, 0, 0, w, tbH)

        // sidebar
        let tabH = DPI.px(30)
        setVisible(tabs, !editing)
        setVisible(sheetForm.hwnd, !editing)
        setVisible(editForm.hwnd, editing)
        if editing {
            move(editForm.hwnd, 0, top, sbW, bodyH)
        } else {
            move(tabs, DPI.px(4), top + DPI.px(2), sbW - DPI.px(8), tabH)
            move(sheetForm.hwnd, 0, top + tabH + DPI.px(4), sbW, bodyH - tabH - DPI.px(4))
        }

        // canvas column
        let cx = sbW + split
        let cw = w - cx - (showG ? gW + split : 0)
        let statusH = DPI.px(24)
        let simH = DPI.px(36)
        let showBanner = !editing && (model.nestProgress != nil || model.editLeads)
        let bannerH = showBanner ? DPI.px(model.editLeads && model.nestProgress == nil ? 58 : 46) : 0
        setVisible(banner.hwnd, showBanner)
        setVisible(progress, model.nestProgress != nil)
        setVisible(bannerDetail, model.nestProgress == nil)
        if showBanner { move(banner.hwnd, cx, top, cw, bannerH) }
        setVisible(sheet.hwnd, !editing)
        setVisible(sketch.hwnd, editing)
        setVisible(simBar.hwnd, !editing)
        setVisible(statusBar.hwnd, !editing)
        setVisible(editStatus.hwnd, editing)
        if editing {
            move(sketch.hwnd, cx, top, cw, bodyH - statusH)
            move(editStatus.hwnd, cx, h - statusH, cw, statusH)
        } else {
            move(sheet.hwnd, cx, top + bannerH, cw, bodyH - bannerH - simH - statusH)
            move(simBar.hwnd, cx, h - simH - statusH, cw, simH)
            move(statusBar.hwnd, cx, h - statusH, cw, statusH)
        }
        setVisible(gcodePanel.hwnd, showG)
        if showG { move(gcodePanel.hwnd, w - gW, top, gW, bodyH) }

        splitRects = [(.sidebar, RECT(left: LONG(sbW), top: LONG(top), right: LONG(sbW + split), bottom: LONG(h)))]
        if showG { splitRects.append((.gcode, RECT(left: LONG(w - gW - split), top: LONG(top), right: LONG(w - gW), bottom: LONG(h)))) }
        InvalidateRect(hwnd, nil, true)
    }

    private func layoutToolbar(_ w: Int, _ h: Int) {
        let pad = DPI.px(6), gap = DPI.px(4)
        var x = pad
        let bh = h - 2 * pad
        func place(_ b: HWND?, extra: Int = 0) {
            let tw = Fonts.textSize(getText(b), font: Fonts.ui).w + DPI.px(22)
            move(b, x, pad, tw, bh)
            x += tw + gap + extra
        }
        place(tbImport, extra: DPI.px(10))
        place(tbNest); place(tbFit); place(tbEdit, extra: DPI.px(10))
        place(tbLeads); place(tbRapids); place(tbShowLeads); place(tbDims); place(tbGCode)
        let pw = Fonts.textSize(getText(tbPost), font: Fonts.ui).w + DPI.px(22)
        move(tbPost, max(x + DPI.px(10), w - pw - pad), pad, pw, bh)
    }

    private func layoutBanner(_ w: Int, _ h: Int) {
        let pad = DPI.px(10)
        let bw = DPI.px(80)
        move(bannerButton, w - bw - pad, (h - DPI.px(26)) / 2, bw, DPI.px(26))
        let textW = w - bw - 3 * pad
        move(bannerText, pad, DPI.px(4), textW, Fonts.lineHeight + DPI.px(4))
        if model.nestProgress != nil {
            move(progress, pad, DPI.px(8) + Fonts.lineHeight + DPI.px(2), min(textW, DPI.px(260)), DPI.px(12))
        } else {
            move(bannerDetail, pad, DPI.px(6) + Fonts.lineHeight, textW, h - Fonts.lineHeight - DPI.px(8))
        }
    }

    private func layoutSimBar(_ w: Int, _ h: Int) {
        let pad = DPI.px(6)
        let bh = h - 2 * pad
        move(simPlay, pad, pad, DPI.px(34), bh)
        move(simStopBtn, pad + DPI.px(38), pad, DPI.px(34), bh)
        let comboW = DPI.px(70)
        let timeW = DPI.px(110)
        move(simSpeed, w - comboW - pad, pad, comboW, DPI.px(200))
        move(simTimeLabel, w - comboW - timeW - 2 * pad, pad, timeW, bh)
        let sx = pad + DPI.px(80)
        move(simSlider, sx, pad, w - sx - comboW - timeW - 3 * pad, bh)
    }

    private func layoutStatus(_ w: Int, _ h: Int) {
        let pad = DPI.px(8)
        var x = pad
        if getText(stCursor).isEmpty { move(stCursor, x, 0, 0, h) } else {
            let cw = DPI.px(150); move(stCursor, x, 0, cw, h); x += cw + pad
        }
        let sw = Fonts.textSize(getText(stStats), font: Fonts.small).w + DPI.px(4)
        move(stStats, x, 0, sw, h); x += sw + pad
        if IsWindowVisible(stWarnings!) {
            let ww = Fonts.textSize(getText(stWarnings), font: Fonts.small).w + DPI.px(16)
            move(stWarnings, x, DPI.px(2), ww, h - DPI.px(4)); x += ww + pad
        }
        let closeW = model.message != nil ? DPI.px(22) : 0
        move(stClose, w - closeW - DPI.px(4), DPI.px(2), closeW, h - DPI.px(4))
        move(stMessage, x, 0, max(0, w - x - closeW - DPI.px(8)), h)
    }

    private func layoutEditStatus(_ w: Int, _ h: Int) {
        let pad = DPI.px(8)
        var x = pad
        let cw = DPI.px(150)
        move(esCursor, x, 0, cw, h); x += cw + pad
        let sw = Fonts.textSize(getText(esSnap), font: Fonts.small).w + DPI.px(4)
        move(esSnap, x, 0, sw, h); x += sw + pad
        let tw = Fonts.textSize(getText(esTyped), font: Fonts.small).w + DPI.px(4)
        move(esTyped, x, 0, tw, h); x += tw + pad
        let closeW = model.message != nil ? DPI.px(22) : 0
        move(esClose, w - closeW - DPI.px(4), DPI.px(2), closeW, h - DPI.px(4))
        move(esMessage, x, 0, max(0, w - x - closeW - DPI.px(8)), h)
    }

    private func layoutGCode(_ w: Int, _ h: Int) {
        let pad = DPI.px(8)
        let bh = DPI.px(26)
        let bw1 = Fonts.textSize("Save\u{2026}", font: Fonts.ui).w + DPI.px(22)
        let bw2 = Fonts.textSize("Copy", font: Fonts.ui).w + DPI.px(22)
        move(gcodeSave, w - pad - bw1, pad, bw1, bh)
        move(gcodeCopy, w - 2 * pad - bw1 - bw2, pad, bw2, bh)
        move(gcodeTitle, pad, pad, w / 2, bh)
        move(gcodeText, 0, bh + 2 * pad, w, h - bh - 2 * pad)
    }

    // MARK: Menus

    struct Shortcut {
        var vk: Int32
        var ctrl = true
        var shift = false
        var alt = false
        var text: String {
            var parts: [String] = []
            if ctrl { parts.append("Ctrl") }
            if alt { parts.append("Alt") }
            if shift { parts.append("Shift") }
            let key: String
            switch vk {
            case VK_F1: key = "F1"
            case VK_DELETE: key = "Del"
            case VK_SPACE: key = "Space"
            default: key = String(UnicodeScalar(UInt8(vk)))
            }
            parts.append(key)
            return parts.joined(separator: "+")
        }
    }

    indirect enum MenuEntry {
        case item(String, Shortcut? = nil, enabled: Bool = true, checked: Bool = false, () -> Void)
        case separator
        case label(String)
        case submenu(String, [MenuEntry])
    }

    private enum TopMenu: Int, CaseIterable { case file, edit, part, view, help }
    private var topMenus: [HMENU?: TopMenu] = [:]
    private var menuActions: [Int: () -> Void] = [:]
    private var nextMenuID = 3000

    private func buildMenuBar() -> HMENU? {
        let bar = CreateMenu()
        for t in TopMenu.allCases {
            let pop = CreatePopupMenu()
            topMenus[pop] = t
            let title = ["&File", "&Edit", "&Part", "&View", "&Help"][t.rawValue]
            _ = withWide(title) { AppendMenuW(bar, UINT(MF_POPUP), UINT_PTR(UInt(bitPattern: Int(bitPattern: pop))), $0) }
        }
        return bar
    }

    private func entries(_ t: TopMenu) -> [MenuEntry] {
        let m = model
        let editing = m.editingDrawingID != nil
        switch t {
        case .file:
            var recent: [MenuEntry] = []
            let jobs = m.recentJobs, drawings = m.recentDrawings
            for (url, title) in zip(jobs, RecentFiles.titles(jobs)) { recent.append(.item(title) { m.openAsked(url: url) }) }
            if !drawings.isEmpty {
                if !jobs.isEmpty { recent.append(.separator) }
                recent.append(.label("Drawings \u{2014} imported into the current job"))
                for (url, title) in zip(drawings, RecentFiles.titles(drawings)) { recent.append(.item(title) { m.openAsked(url: url) }) }
            }
            if !m.recentFiles.isEmpty { recent.append(.separator) }
            recent.append(.item("Clear Menu", enabled: !m.recentFiles.isEmpty) { m.clearRecentFiles() })
            return [
                .item("&New Job", Shortcut(vk: 0x4E)) { m.newProject() },
                .item("&Open\u{2026}", Shortcut(vk: 0x4F)) { m.openProject() },
                .submenu("Open &Recent", recent),
                .separator,
                .item("&Import DXF / SVG\u{2026}", Shortcut(vk: 0x49)) { m.importDrawingPanel() },
                .separator,
                .item("&Save", Shortcut(vk: 0x53)) { m.save() },
                .item("Save &As\u{2026}", Shortcut(vk: 0x53, shift: true)) { m.save(as: true) },
                .separator,
                .item("&Post G-code\u{2026}", Shortcut(vk: 0x45)) { m.exportGCode() },
                .separator,
                .item("E&xit") { [weak self] in _ = self.map { PostMessageW($0.hwnd, UINT(WM_CLOSE), 0, 0) } },
            ]
        case .edit:
            return [
                .item("&Undo", Shortcut(vk: 0x5A), enabled: m.canUndo) { m.undo() },
                .item("&Redo", Shortcut(vk: 0x59), enabled: m.canRedo) { m.redo() },
                .separator,
                .item("Select &All", Shortcut(vk: 0x41), enabled: editing) { m.sketchSelectAll() },
            ]
        case .part:
            return [
                .item("&Nest All Parts", Shortcut(vk: 0x4B), enabled: !editing && !m.project.drawings.isEmpty && m.nestProgress == nil) { m.nest() },
                .separator,
                editing
                    ? .item("&Finish Editing Drawing", Shortcut(vk: 0x45, shift: true)) { m.endEditing() }
                    : .item("&Edit Drawing", Shortcut(vk: 0x45, shift: true), enabled: m.drawingToEdit != nil) { m.editSelectedDrawing() },
                .separator,
                .item("Rotate 90\u{00B0} CCW\tR", enabled: !editing && !m.selection.isEmpty) { m.rotateSelection(by: 90) },
                .item("Rotate 90\u{00B0} CW\tShift+R", enabled: !editing && !m.selection.isEmpty) { m.rotateSelection(by: -90) },
                .item("&Duplicate", Shortcut(vk: 0x44), enabled: !editing && !m.selection.isEmpty) { m.duplicateSelection() },
                .item("Select All &Parts", Shortcut(vk: 0x41, shift: true), enabled: !editing) { m.selection = Set(m.project.placements.map { $0.id }) },
                .item("Delete\tDel", enabled: !editing && !m.selection.isEmpty) { m.deleteSelection() },
            ]
        case .view:
            return [
                .item("Zoom to &Fit", Shortcut(vk: 0x30)) { [weak self] in self?.zoomToFit() },
                .item("Show &Rapids", checked: m.showRapids) { m.showRapids.toggle() },
                .item("Show &Lead-ins", checked: m.showLeads) { m.showLeads.toggle() },
                .item("Show &Dimensions", Shortcut(vk: 0x44, alt: true), checked: m.showDimensions) { m.showDimensions.toggle() },
                .item("&Edit Lead-ins", Shortcut(vk: 0x4C), enabled: !editing, checked: m.editLeads) { m.editLeads.toggle() },
                .item("Show &G-code", Shortcut(vk: 0x47), checked: m.showGCode) { m.showGCode.toggle() },
                .separator,
                .item(m.simPlaying ? "&Pause Simulation" : "&Play Simulation", Shortcut(vk: 0x50, alt: true), enabled: !editing) { m.simToggle() },
                .item("&Stop Simulation", enabled: !editing) { m.simStop() },
            ]
        case .help:
            return [
                .item("PlasmaCutCam &Help", Shortcut(vk: VK_F1, ctrl: false)) { Help.show("index.html") },
                .separator,
                .item("Getting Started") { Help.show("getting-started.html") },
                .item("Importing Drawings") { Help.show("importing.html") },
                .item("The Drawing Editor") { Help.show("drawing-editor.html") },
                .item("Lead-ins and Pierce Points") { Help.show("lead-ins.html") },
                .item("MASSO and G-code") { Help.show("masso-and-gcode.html") },
                .separator,
                .item("Keyboard Shortcuts") { Help.show("keyboard-shortcuts.html") },
                .item("Troubleshooting") { Help.show("troubleshooting.html") },
                .separator,
                .item("&About PlasmaCutCam") { Dialogs.alert("PlasmaCutCam \(AppInfo.version) for Windows", "CAM for CNC plasma tables: import, nest, simulate and post G-code (MASSO DTHC, Mach3/4, LinuxCNC QtPlasmaC, GRBL, generic RS-274).", warning: false) },
            ]
        }
    }

    private func fill(_ menu: HMENU?, _ items: [MenuEntry]) {
        while GetMenuItemCount(menu) > 0 { DeleteMenu(menu, 0, UINT(MF_BYPOSITION)) }
        for e in items {
            switch e {
            case .item(let title, let sc, let enabled, let checked, let action):
                nextMenuID += 1
                let id = nextMenuID
                menuActions[id] = action
                var flags = UINT(MF_STRING)
                if !enabled { flags |= UINT(MF_GRAYED) }
                if checked { flags |= UINT(MF_CHECKED) }
                let text = sc.map { "\(title)\t\($0.text)" } ?? title
                _ = withWide(text) { AppendMenuW(menu, flags, UINT_PTR(id), $0) }
            case .separator:
                AppendMenuW(menu, UINT(MF_SEPARATOR), 0, nil)
            case .label(let t):
                _ = withWide(t) { AppendMenuW(menu, UINT(MF_STRING | MF_GRAYED), 0, $0) }
            case .submenu(let t, let sub):
                let pop = CreatePopupMenu()
                fill(pop, sub)
                _ = withWide(t) { AppendMenuW(menu, UINT(MF_POPUP), UINT_PTR(UInt(bitPattern: Int(bitPattern: pop))), $0) }
            }
        }
    }

    /// Keyboard shortcuts: the same entries the menus show.
    func handleShortcut(_ msg: MSG) -> Bool {
        guard msg.message == UINT(WM_KEYDOWN) || msg.message == UINT(WM_SYSKEYDOWN) else { return false }
        let vk = Int32(msg.wParam)
        let c = ctrlDown, s = shiftDown, a = altDown
        guard c || vk == VK_F1 else { return false }
        // editing text: leave the usual text shortcuts to the edit control
        if let f = GetFocus(), className(of: f) == "Edit", c, !a, [0x41, 0x43, 0x56, 0x58, 0x5A, 0x59].contains(vk) { return false }
        if c && !a && vk == 0x5A && s {   // Ctrl+Shift+Z = redo
            commitTyping(); model.redo(); return true
        }
        for t in TopMenu.allCases {
            if run(entries(t), vk: vk, ctrl: c, shift: s, alt: a) { return true }
        }
        return false
    }

    private func run(_ items: [MenuEntry], vk: Int32, ctrl: Bool, shift: Bool, alt: Bool) -> Bool {
        for e in items {
            switch e {
            case .item(_, let sc?, let enabled, _, let action) where sc.vk == vk && sc.ctrl == ctrl && sc.shift == shift && sc.alt == alt:
                if enabled { commitTyping(); action() } else { beep() }
                return true
            case .submenu(_, let sub):
                if run(sub, vk: vk, ctrl: ctrl, shift: shift, alt: alt) { return true }
            default: break
            }
        }
        return false
    }

    private func className(of h: HWND) -> String {
        var buf = [WCHAR](repeating: 0, count: 64)
        GetClassNameW(h, &buf, 64)
        return String(wide: buf)
    }

    /// Finishes typing in a sidebar field before a command runs.
    func commitTyping() {
        sheetForm.commitFocused()
        editForm.commitFocused()
    }

    // MARK: Messages

    override func handle(_ msg: UINT, _ w: WPARAM, _ l: LPARAM) -> LRESULT? {
        if msg == UI.postMessage { UI.drain(); return 0 }
        switch Int32(msg) {
        case WM_SIZE:
            layout()
            return 0
        case WM_GETMINMAXINFO:
            if let mmi = UnsafeMutablePointer<MINMAXINFO>(bitPattern: Int(l)) {
                mmi.pointee.ptMinTrackSize = POINT(x: LONG(DPI.px(1000)), y: LONG(DPI.px(640)))
            }
            return 0
        case WM_TIMER:
            UI.fire(UINT_PTR(w))
            return 0
        case WM_INITMENUPOPUP:
            let menu = HMENU(bitPattern: UInt(w))
            if let t = topMenus[menu] {
                commitTyping()
                fill(menu, entries(t))
            }
            return 0
        case WM_COMMAND:
            if l == 0, hiword(w) == 0, let a = menuActions[loword(w)] {
                a()
                return 0
            }
            return nil
        case WM_NOTIFY:
            if let nm = UnsafePointer<NMHDR>(bitPattern: Int(l)), nm.pointee.hwndFrom == tabs, nm.pointee.code == u32(TCN_SELCHANGE) {
                let i = Int(send(tabs, TCM_GETCURSEL))
                if SidebarTab.allCases.indices.contains(i) {
                    commitTyping()
                    model.tab = SidebarTab.allCases[i]
                }
            }
            return 0
        case WM_DROPFILES:
            let drop = HDROP(bitPattern: UInt(w))
            let n = DragQueryFileW(drop, 0xFFFFFFFF, nil, 0)
            var urls: [URL] = []
            for i in 0..<n {
                let len = DragQueryFileW(drop, i, nil, 0)
                var buf = [WCHAR](repeating: 0, count: Int(len) + 1)
                DragQueryFileW(drop, i, &buf, len + 1)
                urls.append(URL(fileURLWithPath: String(wide: buf)))
            }
            DragFinish(drop)
            SetForegroundWindow(hwnd)
            for u in urls { model.openAsked(url: u) }
            return 0
        case WM_SETCURSOR:
            if HWND(bitPattern: UInt(w)) == hwnd, loword(WPARAM(UInt(bitPattern: Int(l)))) == Int(HTCLIENT), splitAt(cursorPos()) != nil {
                SetCursor(Cursors.sizeWE)
                return 1
            }
            return nil
        case WM_LBUTTONDOWN:
            let p = POINT(x: LONG(xParam(l)), y: LONG(yParam(l)))
            if let s = splitAt(p) {
                splitDrag = (s, Int(p.x), s == .sidebar ? sidebarWidth : gcodeWidth)
                SetCapture(hwnd)
            }
            return 0
        case WM_MOUSEMOVE:
            if let d = splitDrag {
                let dx = Double(xParam(l) - d.startX) / DPI.scale
                if d.0 == .sidebar { sidebarWidth = min(max(d.startW + dx, 300), 700) } else { gcodeWidth = min(max(d.startW - dx, 220), 800) }
                layout()
            }
            return 0
        case WM_LBUTTONUP:
            if splitDrag != nil { splitDrag = nil; ReleaseCapture() }
            return 0
        case WM_SYSCOMMAND:
            // Alt used for a drag on the canvas: its release must not open the menu bar
            if (Int32(w) & 0xFFF0) == SC_KEYMENU, l == 0, sheet.swallowAltRelease || sketch.swallowAltRelease {
                sheet.swallowAltRelease = false; sketch.swallowAltRelease = false
                return 0
            }
            return nil
        case WM_ACTIVATE:
            if loword(w) != WA_INACTIVE { UI.async { [weak self] in if GetFocus() == nil || GetFocus() == self?.hwnd { self?.focusCanvas() } } }
            return nil
        case WM_DPICHANGED:
            DPI.scale = Double(hiword(w)) / 96
            Fonts.make()
            for p in [toolbar, banner, simBar, statusBar, editStatus, gcodePanel] { p?.refreshFonts() }
            setFont(tabs, Fonts.ui); setFont(bannerText, Fonts.bold); setFont(gcodeTitle, Fonts.bold); setFont(gcodeText, Fonts.mono)
            for h in [stCursor, stStats, stWarnings, stMessage, stClose, esCursor, esSnap, esTyped, esMessage, esClose, bannerDetail] { setFont(h, Fonts.small) }
            sheetForm.reset(); editForm.reset()
            if let r = UnsafePointer<RECT>(bitPattern: Int(l))?.pointee {
                SetWindowPos(hwnd, nil, r.left, r.top, r.right - r.left, r.bottom - r.top, UINT(SWP_NOZORDER | SWP_NOACTIVATE))
            }
            refreshSidebar()
            layout()
            return 0
        case WM_SETTINGCHANGE:
            return nil
        case WM_CLOSE:
            commitTyping()
            if model.nestProgress != nil { model.cancelNest() }
            guard model.confirmDiscard() else { return 0 }
            saveSettings()
            DestroyWindow(hwnd)
            return 0
        case WM_DESTROY:
            PostQuitMessage(0)
            return 0
        default:
            return nil
        }
    }

    private func cursorPos() -> POINT {
        var p = POINT()
        GetCursorPos(&p)
        ScreenToClient(hwnd, &p)
        return p
    }

    private func splitAt(_ p: POINT) -> Split? {
        for (s, r) in splitRects where p.x >= r.left && p.x < r.right && p.y >= r.top && p.y < r.bottom { return s }
        return nil
    }

    private func saveSettings() {
        var wp = WINDOWPLACEMENT()
        wp.length = UINT(MemoryLayout<WINDOWPLACEMENT>.size)
        GetWindowPlacement(hwnd, &wp)
        let r = wp.rcNormalPosition
        WindowSettings(frame: [Int(r.left), Int(r.top), Int(r.right), Int(r.bottom)], maximized: wp.showCmd == UINT(SW_SHOWMAXIMIZED),
                       sidebarWidth: sidebarWidth, gcodeWidth: gcodeWidth).save()
    }
}

/// Window position and sidebar widths, kept between runs.
struct WindowSettings: Codable {
    var frame: [Int]?
    var maximized = false
    var sidebarWidth = 370.0
    var gcodeWidth = 340.0

    static var url: URL { AppFolders.data.appendingPathComponent("window.json") }

    static func load() -> WindowSettings {
        if ProcessInfo.processInfo.environment["PCC_SNAPSHOT"] != nil { return WindowSettings() }
        guard let d = try? Data(contentsOf: url), let s = try? JSONDecoder().decode(WindowSettings.self, from: d) else { return WindowSettings() }
        return s
    }

    func save() {
        if ProcessInfo.processInfo.environment["PCC_SNAPSHOT"] != nil { return }
        try? FileManager.default.createDirectory(at: AppFolders.data, withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(self) { try? d.write(to: Self.url) }
    }
}

enum AppInfo {
    static let version = "1.0"
}
