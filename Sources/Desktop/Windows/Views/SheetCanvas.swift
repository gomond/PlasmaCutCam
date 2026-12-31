import WinSDK
import Foundation
import CAMCore

/// The sheet: parts, toolpaths and simulation (port of CanvasNSView). Coordinates inside are points
/// with y up, like the Mac; `toMM` converts mouse positions.
final class SheetCanvas: Window {
    let model: AppModel
    private var tracker: Tracker?
    private var lastFitRequest = -1
    private var didInitialFit = false

    /// points per mm, and where mm (0,0) is (points, y up)
    var scale: Double = 0.5
    var offset = Vec2(40, 40)

    private enum Drag {
        case none
        case pan(start: Vec2, startOffset: Vec2)
        case move(id: UUID, startMM: Vec2, starts: [UUID: Vec2])
        case lead(AppModel.LeadTarget, pierce: Bool)
    }
    private var drag: Drag = .none
    private var cursor: HCURSOR? = Cursors.arrow
    private var trackingLeave = false
    /// Alt was used for a drag: don't let its release open the menu bar.
    var swallowAltRelease = false

    static let className = "PCCSheetCanvas"

    init(model: AppModel, parent: HWND?) {
        self.model = model
        super.init()
        Window.register(Self.className, style: UINT(CS_DBLCLKS))
        create(className: Self.className, style: dw(WS_CHILD) | dw(WS_VISIBLE) | dw(WS_CLIPSIBLINGS) | dw(WS_TABSTOP), parent: parent)
        tracker = Tracker { [weak self] in self?.observe() }
    }

    /// Reads everything the renderer uses, so any change repaints.
    private func observe() {
        _ = model.project
        _ = model.toolpath.cuts.count
        _ = model.toolpath.warnings
        _ = model.selection
        _ = model.simTime
        _ = model.simActive
        _ = (model.showRapids, model.showLeads, model.showParts, model.editLeads, model.showDimensions)
        if model.fitRequest != lastFitRequest {
            lastFitRequest = model.fitRequest
            fitAll()
        }
        invalidate()
    }

    var sizePt: (w: Double, h: Double) {
        let (w, h) = clientSize(hwnd)
        return (Double(w) / DPI.scale, Double(h) / DPI.scale)
    }

    var view: Affine { Affine(a: scale, b: 0, c: 0, d: scale, tx: offset.x, ty: offset.y) }

    /// Mouse position (client pixels, y down) → points, y up.
    func toPt(_ l: LPARAM) -> Vec2 {
        Vec2(Double(xParam(l)) / DPI.scale, sizePt.h - Double(yParam(l)) / DPI.scale)
    }
    func toMM(_ p: Vec2) -> Vec2 { Vec2((p.x - offset.x) / scale, (p.y - offset.y) / scale) }
    /// mm → client pixels (for tests that send mouse messages)
    func toClient(_ mm: Vec2) -> (Int, Int) {
        let p = view.apply(mm)
        return (Int((p.x * DPI.scale).rounded()), Int(((sizePt.h - p.y) * DPI.scale).rounded()))
    }

    /// Fits the sheet and all parts, or just the area the model asked for (e.g. a newly imported drawing).
    func fitAll() {
        let (w, h) = sizePt
        guard w > 10 else { return }
        let p = model.project
        var r: Rect
        if let target = model.pendingFitRect {
            model.pendingFitRect = nil
            r = target.expanded(by: Swift.max(5, 0.05 * Swift.max(target.width, target.height)))
        } else {
            r = Rect(minX: 0, minY: 0, maxX: p.sheet.width, maxY: p.sheet.height)
            for pl in p.placements { if let d = p.drawing(pl.drawingID) { r = r.union(pl.placedBounds(for: d.bounds)) } }
        }
        let a = SceneRenderer.fit(r, width: w, height: h, margin: 30)
        scale = a.a
        offset = Vec2(a.tx, a.ty)
        invalidate()
    }

    private func paint() {
        guard let hwnd else { return }
        var o = SceneRenderer.Options()
        o.dark = Theme.dark
        o.selected = model.selection
        o.showRapids = model.showRapids
        o.showLeads = model.showLeads
        o.showDimensions = model.showDimensions
        o.showParts = model.showParts
        o.editLeads = model.editLeads
        if let s = model.simState() {
            o.simCutIndex = s.0
            o.simCutDone = s.1
            o.simTorch = s.2
            o.simTorchOn = s.3
        }
        let r = SceneRenderer(project: model.project, toolpath: model.toolpath, view: view, options: o)
        paintBuffered(hwnd) { c, w, h in r.draw(on: c, width: w, height: h) }
    }

    // MARK: Mouse

    private func mouseDown(_ p: Vec2, clicks: Int, alt: Bool, shift: Bool) {
        SetFocus(hwnd)
        SetCapture(hwnd)
        if alt { swallowAltRelease = true }
        if model.editLeads { leadMouseDown(p, clicks: clicks, alt: alt); return }
        // pierce points can be dragged at any time (without the Edit Leads mode)
        if clicks == 1, !model.simActive, let hit = model.pierceHit(toMM(p), tolerance: 8 / scale) {
            beginPierceDrag(hit.target, from: hit.cut, alt: alt)
            return
        }
        if clicks == 2 {
            // double-click a part to edit its drawing; empty space fits the view
            if let id = model.placementAt(toMM(p)), let pl = model.project.placements.first(where: { $0.id == id }) {
                drag = .none
                ReleaseCapture()
                model.beginEditing(pl.drawingID)
            } else {
                fitAll()
            }
            return
        }
        let mm = toMM(p)
        if let id = model.placementAt(mm) {
            if shift {
                if model.selection.contains(id) { model.selection.remove(id) } else { model.selection.insert(id) }
            } else if !model.selection.contains(id) {
                model.selection = [id]
            }
            if let pl = model.project.placements.first(where: { $0.id == id }) { model.selectedDrawing = pl.drawingID }
            var starts: [UUID: Vec2] = [:]
            for pl in model.project.placements where model.selection.contains(pl.id) { starts[pl.id] = pl.position }
            model.breakUndoCoalescing()
            drag = .move(id: id, startMM: mm, starts: starts)
        } else {
            if !shift { model.selection = [] }
            drag = .pan(start: p, startOffset: offset)
        }
    }

    private func mouseDragged(_ p: Vec2, alt: Bool) {
        switch drag {
        case .none: break
        case .pan(let start, let startOffset):
            offset = startOffset + (p - start)
            invalidate()
        case .move(_, let startMM, let starts):
            var d = toMM(p) - startMM
            if alt { d = Vec2(d.x.rounded(), d.y.rounded()) }   // snap to 1 mm
            for (pid, s) in starts { model.movePlacement(pid, to: s + d) }
        case .lead(let target, let pierce):
            if pierce { model.moveLeadPierce(target, to: toMM(p)) } else { model.moveLeadStart(target, to: toMM(p)) }
        }
        model.cursor = toMM(p)
    }

    private func mouseUp(_ p: Vec2) {
        drag = .none
        ReleaseCapture()
        updateCursor(at: p)
    }

    private func rightMouseDown(_ p: Vec2, screen: POINT) {
        SetFocus(hwnd)
        if !model.simActive {
            let mm = toMM(p)
            if let t = model.pierceHit(mm, tolerance: 8 / scale)?.target
                ?? (model.editLeads ? model.contourHit(mm, tolerance: 6 / scale) : nil) {
                showLeadMenu(for: t, at: screen)
                return
            }
        }
        SetCapture(hwnd)
        drag = .pan(start: p, startOffset: offset)
    }

    private func leadMouseDown(_ p: Vec2, clicks: Int, alt: Bool) {
        let mm = toMM(p)
        if let hit = model.pierceHit(mm, tolerance: 8 / scale) {
            beginPierceDrag(hit.target, from: hit.cut, alt: alt)
        } else if let t = model.contourHit(mm, tolerance: 6 / scale) {
            // click on a contour: start the cut there (and keep dragging along it)
            model.breakUndoCoalescing()
            model.moveLeadStart(t, to: mm)
            drag = .lead(t, pierce: false)
            setCursor(Cursors.sizeAll)
        } else if clicks == 2 {
            fitAll()
        } else {
            drag = .pan(start: p, startOffset: offset)
        }
    }

    /// Drag a pierce point: it slides along the contour, or (Alt) goes anywhere.
    private func beginPierceDrag(_ t: AppModel.LeadTarget, from cut: CutPath, alt: Bool) {
        model.breakUndoCoalescing()
        if alt { model.pinLeadStart(t, at: cut.contourStart) }
        drag = .lead(t, pierce: alt)
        setCursor(Cursors.sizeAll)
    }

    private func showLeadMenu(for t: AppModel.LeadTarget, at screen: POINT) {
        guard let d = model.project.drawing(t.drawingID) else { return }
        let isHole = model.cut(for: t)?.isHole ?? false
        let forced = d.leadEdit(t.contour)?.hole
        let menu = PopupMenu()
        menu.add("Cut as Hole \u{2014} Lead-in Inside", checked: isHole) { [model] in model.setCutAsHole(t, true) }
        menu.add("Cut as Outline \u{2014} Lead-in Outside", checked: !isHole) { [model] in model.setCutAsHole(t, false) }
        menu.add("Choose Side Automatically", enabled: forced != nil) { [model] in model.setCutAsHole(t, nil) }
        menu.separator()
        menu.add("Reset This Lead-in", enabled: d.leadEdit(t.contour) != nil) { [model] in model.resetLeads(t, wholePart: false) }
        menu.add("Reset All Lead-ins on \u{201C}\(d.name)\u{201D}", enabled: !d.leadEdits.isEmpty) { [model] in model.resetLeads(t, wholePart: true) }
        menu.show(at: screen, owner: hwnd)
    }

    private func setCursor(_ c: HCURSOR?) {
        cursor = c
        SetCursor(c)
    }

    private func updateCursor(at p: Vec2) {
        guard !model.simActive else { setCursor(Cursors.arrow); return }
        let mm = toMM(p)
        if model.pierceHit(mm, tolerance: 8 / scale) != nil { setCursor(Cursors.sizeAll) }
        else if model.editLeads, model.contourHit(mm, tolerance: 6 / scale) != nil { setCursor(Cursors.hand) }
        else { setCursor(Cursors.arrow) }
    }

    func zoom(by f: Double, at p: Vec2) {
        let before = toMM(p)
        scale = min(200, max(0.02, scale * f))
        offset = Vec2(p.x - before.x * scale, p.y - before.y * scale)
        invalidate()
    }

    // MARK: Keyboard

    private func keyDown(_ vk: Int32) -> Bool {
        let step: Double = shiftDown ? 10 : 1
        switch vk {
        case VK_ESCAPE where model.editLeads: model.editLeads = false
        case VK_DELETE, VK_BACK: model.deleteSelection()
        case VK_LEFT: model.nudgeSelection(Vec2(-step, 0))
        case VK_RIGHT: model.nudgeSelection(Vec2(step, 0))
        case VK_DOWN: model.nudgeSelection(Vec2(0, -step))
        case VK_UP: model.nudgeSelection(Vec2(0, step))
        case 0x52 where !ctrlDown: model.rotateSelection(by: shiftDown ? -90 : 90)   // R
        case 0x46 where !ctrlDown: fitAll()                                           // F
        case 0x4C where !ctrlDown: model.editLeads.toggle()                           // L
        case VK_SPACE: model.simToggle()
        default: return false
        }
        return true
    }

    // MARK: Messages

    override func handle(_ msg: UINT, _ w: WPARAM, _ l: LPARAM) -> LRESULT? {
        switch Int32(msg) {
        case WM_PAINT:
            paint()
            return 0
        case WM_ERASEBKGND:
            return 1
        case WM_SIZE:
            if !didInitialFit, clientSize(hwnd).w > 10 { didInitialFit = true; fitAll() }
            invalidate()
            return 0
        case WM_LBUTTONDOWN:
            mouseDown(toPt(l), clicks: 1, alt: altDown, shift: w & WPARAM(MK_SHIFT) != 0)
            return 0
        case WM_LBUTTONDBLCLK:
            mouseDown(toPt(l), clicks: 2, alt: altDown, shift: w & WPARAM(MK_SHIFT) != 0)
            return 0
        case WM_LBUTTONUP, WM_RBUTTONUP, WM_MBUTTONUP:
            mouseUp(toPt(l))
            return 0
        case WM_RBUTTONDOWN:
            var sp = POINT(x: LONG(xParam(l)), y: LONG(yParam(l)))
            ClientToScreen(hwnd, &sp)
            rightMouseDown(toPt(l), screen: sp)
            return 0
        case WM_MBUTTONDOWN:
            SetFocus(hwnd)
            SetCapture(hwnd)
            drag = .pan(start: toPt(l), startOffset: offset)
            return 0
        case WM_MOUSEMOVE:
            if !trackingLeave {
                var tme = TRACKMOUSEEVENT(cbSize: DWORD(MemoryLayout<TRACKMOUSEEVENT>.size), dwFlags: DWORD(TME_LEAVE), hwndTrack: hwnd, dwHoverTime: 0)
                TrackMouseEvent(&tme)
                trackingLeave = true
            }
            let p = toPt(l)
            if case .none = drag {
                model.cursor = toMM(p)
                updateCursor(at: p)
            } else {
                mouseDragged(p, alt: altDown)
            }
            return 0
        case WM_MOUSELEAVE:
            trackingLeave = false
            model.cursor = nil
            return 0
        case WM_CAPTURECHANGED:
            drag = .none
            return 0
        case WM_MOUSEWHEEL:
            var sp = POINT(x: LONG(xParam(l)), y: LONG(yParam(l)))
            ScreenToClient(hwnd, &sp)
            let p = Vec2(Double(sp.x) / DPI.scale, sizePt.h - Double(sp.y) / DPI.scale)
            let d = Double(wheelDelta(w)) / 120
            if w & WPARAM(MK_SHIFT) != 0 {
                offset = offset + Vec2(d * 40, 0); invalidate()
            } else {
                zoom(by: pow(1.2, d), at: p)
            }
            return 0
        case WM_MOUSEHWHEEL:
            offset = offset - Vec2(Double(wheelDelta(w)) / 120 * 40, 0)
            invalidate()
            return 0
        case WM_SETCURSOR:
            if loword(WPARAM(UInt(bitPattern: Int(l)))) == Int(HTCLIENT) { SetCursor(cursor); return 1 }
            return nil
        case WM_GETDLGCODE:
            return LRESULT(DLGC_WANTARROWS | DLGC_WANTCHARS)
        case WM_KEYDOWN:
            return keyDown(Int32(w)) ? 0 : nil
        case WM_SYSKEYUP where Int32(w) == VK_MENU && swallowAltRelease:
            swallowAltRelease = false
            return 0
        case WM_SETFOCUS, WM_KILLFOCUS:
            invalidate()
            return 0
        case WM_COMMAND:
            return PopupMenu.dispatch(loword(w)) ? 0 : nil
        default:
            return nil
        }
    }
}

/// Light or dark canvas, following Windows' app colour setting.
enum Theme {
    static var dark: Bool = {
        var value: DWORD = 1
        var size = DWORD(MemoryLayout<DWORD>.size)
        let r = withWide("Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize") { key in
            withWide("AppsUseLightTheme") { name in
                RegGetValueW(HKEY_CURRENT_USER, key, name, DWORD(RRF_RT_REG_DWORD), nil, &value, &size)
            }
        }
        return r == ERROR_SUCCESS && value == 0
    }()
}

/// A right-click menu built from closures. The choice comes back as WM_COMMAND to the owner window,
/// which passes it to `PopupMenu.dispatch` (TrackPopupMenu's return value is a BOOL in Swift).
final class PopupMenu {
    private let menu = CreatePopupMenu()
    private var actions: [() -> Void] = []
    static let firstID = 9000
    private static var active: PopupMenu?

    func add(_ title: String, enabled: Bool = true, checked: Bool = false, _ action: @escaping () -> Void) {
        actions.append(action)
        var flags = UINT(MF_STRING)
        if !enabled { flags |= UINT(MF_GRAYED) }
        if checked { flags |= UINT(MF_CHECKED) }
        _ = withWide(title) { AppendMenuW(menu, flags, UINT_PTR(Self.firstID + actions.count - 1), $0) }
    }

    func separator() { AppendMenuW(menu, UINT(MF_SEPARATOR), 0, nil) }

    func show(at p: POINT, owner: HWND?) {
        Self.active = self
        SetForegroundWindow(GetAncestor(owner, UINT(GA_ROOT)))
        TrackPopupMenu(menu, UINT(TPM_RIGHTBUTTON), p.x, p.y, 0, owner, nil)
        DestroyMenu(menu)
    }

    /// Runs the chosen item; returns false if `id` isn't from a popup menu.
    static func dispatch(_ id: Int) -> Bool {
        guard let m = active, id >= firstID, id - firstID < m.actions.count else { return false }
        active = nil
        m.actions[id - firstID]()
        return true
    }
}
