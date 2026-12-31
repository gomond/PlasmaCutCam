import CGtk
import Foundation
import CAMCore

/// The PlasmaCutCam window on Linux: menu bar, toolbar, sidebar, sheet / drawing editor, simulation
/// bar, status bar and G-code panel (the GTK twin of Windows' MainWindow).
final class MainWindow {
    static weak var shared: MainWindow?

    let model: AppModel
    let app: UnsafeMutablePointer<GtkApplication>
    let window: W
    let panelState = PanelState()
    private var trackers: [Tracker] = []

    private var sheetForm = FormHost()
    private var editForm = FormHost()
    private(set) var sheet: SheetCanvas!
    private(set) var sketch: SketchCanvas!

    // layout
    private var sidebarStack: W!
    private var centerStack: W!
    private var outerPaned: W!
    private var innerPaned: W!
    private var tabButtons: [W] = []

    // toolbar
    private var tbNest, tbEdit, tbLeads, tbRapids, tbShowLeads, tbDims, tbGCode: W?
    // banner
    private var banner, bannerText, bannerDetail, bannerButton, progress: W?
    // simulation bar
    private var simPlay, simStop, simSlider, simTime, simSpeed: W?
    private var simSliderBusy = false
    // status bar
    private var stCursor, stStats, stWarnings, stMessage, stClose: W?
    // editor status bar
    private var esCursor, esSnap, esTyped, esMessage, esClose: W?
    // G-code panel
    private var gcodePanel, gcodeText: W?
    private var gcodeShown = ""

    private var settings = WindowSettings.load()
    private var suppress = false

    init(model: AppModel, app: UnsafeMutablePointer<GtkApplication>) {
        self.model = model
        self.app = app
        window = gtk_application_window_new(app)!
        MainWindow.shared = self
        Dialogs.owner = window.window
        gtk_window_set_title(window.window, "PlasmaCutCam")
        gtk_window_set_default_size(window.window, gint(settings.width), gint(settings.height))
        if settings.maximized { gtk_window_maximize(window.window) }
        gtk_window_set_icon_name(window.window, "plasmacutcam")
        gtk_application_window_set_show_menubar(window.appWindow, 1)

        sheet = SheetCanvas(model: model)
        sketch = SketchCanvas(model: model)
        buildLayout()
        buildDropTarget()
        onBool(rawp(window), "close-request") { [weak self] in self?.closeRequested() ?? false }

        trackers.append(Tracker { [weak self] in self?.refreshSidebar() })
        trackers.append(Tracker { [weak self] in self?.refreshBars() })
        trackers.append(Tracker { [weak self] in self?.refreshLayout() })
        trackers.append(Tracker { [weak self] in self?.refreshGCode() })
        trackers.append(Tracker { [weak self] in self?.refreshTitle() })
        trackers.append(Tracker { [weak self] in self?.refreshMenus() })
    }

    func show() {
        gtk_window_present(window.window)
        gtk_widget_grab_focus(sheet.widget)
    }

    func focusCanvas() {
        gtk_widget_grab_focus(model.editingDrawingID != nil ? sketch.widget : sheet.widget)
    }

    func zoomToFit() {
        if model.editingDrawingID != nil { model.sketchFitRequest += 1 } else { model.fitRequest += 1 }
    }

    /// Finishes typing in a sidebar field before a command runs.
    func commitTyping() {
        sheetForm.commitFocused()
        editForm.commitFocused()
    }

    // MARK: Layout

    private func buildLayout() {
        let root = vbox(0)
        append(root, buildToolbar())
        append(root, gtk_separator_new(GTK_ORIENTATION_HORIZONTAL)!)

        // sidebar: the four tabs over the sheet's form, or the drawing editor's form
        let tabs = hbox(0)
        gtk_widget_add_css_class(tabs, "linked")
        gtk_widget_set_halign(tabs, GTK_ALIGN_CENTER)
        margins(tabs, 8)
        gtk_widget_set_margin_bottom(tabs, 0)
        for t in SidebarTab.allCases {
            let b = toggleButton(t.rawValue) { [weak self] in
                guard let self, !self.suppress else { return }
                self.commitTyping()
                self.model.tab = t
            }
            tabButtons.append(b)
            append(tabs, b)
        }
        let sheetSide = vbox(0)
        append(sheetSide, tabs)
        append(sheetSide, sheetForm.widget)
        sidebarStack = gtk_stack_new()!
        gtk_stack_add_named(sidebarStack.stack, sheetSide, "sheet")
        gtk_stack_add_named(sidebarStack.stack, editForm.widget, "edit")
        gtk_widget_set_size_request(sidebarStack, 300, -1)

        // centre: banner, then the sheet with its bars, or the drawing editor
        let sheetColumn = vbox(0)
        append(sheetColumn, sheet.widget)
        append(sheetColumn, buildSimBar())
        append(sheetColumn, buildStatusBar())
        let editColumn = vbox(0)
        append(editColumn, sketch.widget)
        append(editColumn, buildEditStatus())
        centerStack = gtk_stack_new()!
        gtk_stack_add_named(centerStack.stack, sheetColumn, "sheet")
        gtk_stack_add_named(centerStack.stack, editColumn, "edit")
        gtk_widget_set_vexpand(centerStack, 1)
        let center = vbox(0)
        append(center, buildBanner())
        append(center, centerStack)
        gtk_widget_set_size_request(center, 400, -1)

        innerPaned = gtk_paned_new(GTK_ORIENTATION_HORIZONTAL)!
        gtk_paned_set_start_child(innerPaned.paned, center)
        gtk_paned_set_end_child(innerPaned.paned, buildGCodePanel())
        gtk_paned_set_resize_end_child(innerPaned.paned, 0)
        gtk_paned_set_shrink_end_child(innerPaned.paned, 0)
        gtk_paned_set_shrink_start_child(innerPaned.paned, 0)

        outerPaned = gtk_paned_new(GTK_ORIENTATION_HORIZONTAL)!
        gtk_paned_set_start_child(outerPaned.paned, sidebarStack)
        gtk_paned_set_end_child(outerPaned.paned, innerPaned)
        gtk_paned_set_resize_start_child(outerPaned.paned, 0)
        gtk_paned_set_shrink_start_child(outerPaned.paned, 0)
        gtk_paned_set_shrink_end_child(outerPaned.paned, 0)
        gtk_paned_set_position(outerPaned.paned, gint(settings.sidebarWidth))
        gtk_widget_set_vexpand(outerPaned, 1)
        append(root, outerPaned)
        gtk_window_set_child(window.window, root)
    }

    private func buildToolbar() -> W {
        let bar = hbox(4)
        margins(bar, 6)
        let m = model
        append(bar, button("\u{2B07}  Import", tip: "Import DXF / SVG (Ctrl+I)") { m.importDrawingPanel() })
        let sp1 = hbox(); gtk_widget_set_size_request(sp1, 6, -1); append(bar, sp1)
        tbNest = button("\u{25A6}  Nest", tip: "Nest all parts on the sheet (Ctrl+K)") { m.nest() }
        append(bar, tbNest!)
        append(bar, button("\u{2922}  Fit", tip: "Zoom to fit (F, Ctrl+0, or double-click)") { [weak self] in self?.zoomToFit() })
        tbEdit = button("\u{270E}  Edit Drawing", tip: "Edit the selected part's drawing (Ctrl+Shift+E, or double-click the part)") { m.editSelectedDrawing() }
        append(bar, tbEdit!)
        let sp2 = hbox(); gtk_widget_set_size_request(sp2, 6, -1); append(bar, sp2)
        func toggle(_ title: String, _ tip: String, _ f: @escaping () -> Void) -> W {
            toggleButton(title, tip: tip) { [weak self] in
                guard let self, !self.suppress else { return }
                f()
            }
        }
        tbLeads = toggle("\u{2316}  Edit Leads", "Move lead-ins and pierce points (L)") { m.editLeads.toggle() }
        tbRapids = toggle("Rapids", "Show rapid moves") { m.showRapids.toggle() }
        tbShowLeads = toggle("Leads", "Show lead-ins / lead-outs") { m.showLeads.toggle() }
        tbDims = toggle("Dimensions", "Show dimensions of the parts, or of the selected parts (Ctrl+Alt+D). Only shown, never saved or cut.") { m.showDimensions.toggle() }
        tbGCode = toggle("G-code", "Show G-code (Ctrl+G)") { m.showGCode.toggle() }
        for b in [tbLeads, tbRapids, tbShowLeads, tbDims, tbGCode] { append(bar, b!) }
        let spacer = hbox(); gtk_widget_set_hexpand(spacer, 1); append(bar, spacer)
        let post = button("\u{2B06}  Post G-code", tip: "Run the post processor and save G-code (Ctrl+E)") { m.exportGCode() }
        gtk_widget_add_css_class(post, "suggested-action")
        append(bar, post)
        return bar
    }

    private func buildBanner() -> W {
        let b = hbox(10)
        gtk_widget_add_css_class(b, "pcc-banner")
        let texts = vbox(4)
        gtk_widget_set_hexpand(texts, 1)
        bannerText = label("", css: ["pcc-header"])
        bannerDetail = label("", wrap: true, css: ["pcc-caption"])
        progress = gtk_progress_bar_new()!
        gtk_widget_set_size_request(progress!, 260, -1)
        gtk_widget_set_halign(progress!, GTK_ALIGN_START)
        append(texts, bannerText!); append(texts, bannerDetail!); append(texts, progress!)
        bannerButton = button("Cancel") { [weak self] in
            guard let self else { return }
            if self.model.nestProgress != nil { self.model.cancelNest() } else { self.model.editLeads = false }
        }
        gtk_widget_set_valign(bannerButton!, GTK_ALIGN_CENTER)
        append(b, texts); append(b, bannerButton!)
        banner = b
        return b
    }

    private let speeds: [Double] = [1, 2, 5, 10, 25, 50, 100]

    private func buildSimBar() -> W {
        let bar = hbox(6)
        margins(bar, 6)
        let m = model
        simPlay = button("\u{25B6}", tip: "Play / pause simulation (space)") { m.simToggle() }
        simStop = button("\u{25A0}", tip: "Stop simulation") { m.simStop() }
        simSlider = gtk_scale_new_with_range(GTK_ORIENTATION_HORIZONTAL, 0, 1, 0.0001)!
        gtk_scale_set_draw_value(simSlider!.scale, 0)
        gtk_widget_set_hexpand(simSlider!, 1)
        on(rawp(simSlider!), "value-changed") { [weak self] in
            guard let self, !self.simSliderBusy else { return }
            let v = gtk_range_get_value(self.simSlider!.range)
            m.simActive = true
            m.simTime = v * m.timeline.total
        }
        simTime = label("0:00 / 0:00", xalign: 1)
        gtk_widget_set_size_request(simTime!, 110, -1)
        let list = gtk_string_list_new(nil)!
        for s in speeds { gtk_string_list_append(list, "\(Int(s))\u{00D7}") }
        simSpeed = gtk_drop_down_new(list, nil)!
        onNotify(rawp(simSpeed!), "selected") { [weak self] in
            guard let self, !self.suppress else { return }
            let i = Int(gtk_drop_down_get_selected(opaque(self.simSpeed!)))
            if self.speeds.indices.contains(i) { m.simSpeed = self.speeds[i] }
        }
        for w in [simPlay, simStop, simSlider, simTime, simSpeed] { append(bar, w!) }
        return bar
    }

    private func buildStatusBar() -> W {
        let bar = hbox(10)
        gtk_widget_add_css_class(bar, "pcc-status")
        stCursor = label("", css: ["pcc-small"])
        gtk_widget_set_size_request(stCursor!, 150, -1)
        stStats = label("", css: ["pcc-small"])
        stWarnings = button("", flat: true) { [weak self] in self?.model.tab = .job }
        gtk_widget_add_css_class(stWarnings!, "pcc-small")
        gtk_widget_add_css_class(stWarnings!, "pcc-warning")
        stMessage = label("", xalign: 1, css: ["pcc-small", "dim-label"])
        gtk_label_set_ellipsize(stMessage!.label, PANGO_ELLIPSIZE_START)
        gtk_widget_set_hexpand(stMessage!, 1)
        stClose = button("\u{2715}", flat: true) { [weak self] in self?.model.message = nil }
        gtk_widget_add_css_class(stClose!, "pcc-small")
        for w in [stCursor, stStats, stWarnings, stMessage, stClose] { append(bar, w!) }
        return bar
    }

    private func buildEditStatus() -> W {
        let bar = hbox(10)
        gtk_widget_add_css_class(bar, "pcc-status")
        esCursor = label("", css: ["pcc-small"])
        gtk_widget_set_size_request(esCursor!, 150, -1)
        esSnap = label("", css: ["pcc-small", "pcc-snap"])
        esTyped = label("", css: ["pcc-small", "pcc-typed"])
        esMessage = label("", xalign: 1, css: ["pcc-small", "dim-label"])
        gtk_label_set_ellipsize(esMessage!.label, PANGO_ELLIPSIZE_START)
        gtk_widget_set_hexpand(esMessage!, 1)
        esClose = button("\u{2715}", flat: true) { [weak self] in self?.model.message = nil }
        gtk_widget_add_css_class(esClose!, "pcc-small")
        for w in [esCursor, esSnap, esTyped, esMessage, esClose] { append(bar, w!) }
        return bar
    }

    private func buildGCodePanel() -> W {
        let panel = vbox(0)
        let head = hbox(6)
        margins(head, 8)
        let title = label("G-code", css: ["pcc-header"])
        gtk_widget_set_hexpand(title, 1)
        append(head, title)
        append(head, button("Copy") { [weak self] in if let self { Dialogs.copyToClipboard(self.model.gcode) } })
        append(head, button("Save\u{2026}") { [weak self] in self?.model.exportGCode() })
        append(panel, head)
        let tv = gtk_text_view_new()!
        gtk_text_view_set_editable(tv.textView, 0)
        gtk_text_view_set_monospace(tv.textView, 1)
        gtk_text_view_set_left_margin(tv.textView, 6)
        let sc = gtk_scrolled_window_new()!
        gtk_scrolled_window_set_child(sc.scrolled, tv)
        gtk_widget_set_vexpand(sc, 1)
        append(panel, sc)
        gtk_widget_set_size_request(panel, 220, -1)
        gcodeText = tv
        gcodePanel = panel
        return panel
    }

    private func buildDropTarget() {
        let target = gtk_drop_target_new(pcc_type_file_list(), GDK_ACTION_COPY)!
        onDrop(rawp(target)) { [weak self] value in
            guard let self, let value, let boxed = g_value_get_boxed(value) else { return false }
            var urls: [URL] = []
            var node = gdk_file_list_get_files(OpaquePointer(boxed))
            let head = node
            while let n = node {
                if let f = n.pointee.data, let p = g_file_get_path(OpaquePointer(f)) {
                    urls.append(URL(fileURLWithPath: String(cString: p)))
                    g_free(p)
                }
                node = n.pointee.next
            }
            g_slist_free(head)
            gtk_window_present(self.window.window)
            for u in urls { self.model.openAsked(url: u) }
            return !urls.isEmpty
        }
        gtk_widget_add_controller(window, target)
    }

    // MARK: Refresh (re-run when what they read changes)

    private func refreshSidebar() {
        let bar = Sidebar(model: model, state: panelState)
        if model.editingDrawingID != nil {
            editForm.setRows(bar.drawingEditor())
        } else {
            suppress = true
            for (b, t) in zip(tabButtons, SidebarTab.allCases) { setToggle(b, t == model.tab) }
            suppress = false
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
        suppress = true
        defer { suppress = false }
        // toolbar
        enable(tbNest, !p.drawings.isEmpty && model.nestProgress == nil && !editing)
        enable(tbEdit, !editing && model.drawingToEdit != nil)
        enable(tbLeads, !p.placements.isEmpty && !editing)
        for (w, on) in [(tbLeads, model.editLeads), (tbRapids, model.showRapids), (tbShowLeads, model.showLeads),
                        (tbDims, model.showDimensions), (tbGCode, model.showGCode)] { setToggle(w, on) }
        // simulation
        let total = model.timeline.total
        gtk_button_set_label(simPlay!.button, model.simPlaying ? "\u{275A}\u{275A}" : "\u{25B6}")
        enable(simPlay, total > 0)
        enable(simStop, model.simActive)
        let pos = total > 0 ? model.simTime / total : 0
        if abs(gtk_range_get_value(simSlider!.range) - pos) > 1e-6 {
            simSliderBusy = true
            gtk_range_set_value(simSlider!.range, pos)
            simSliderBusy = false
        }
        setText(simTime, "\(timeString(model.simTime)) / \(timeString(total))")
        let si = guint(speeds.firstIndex(of: model.simSpeed) ?? 2)
        if gtk_drop_down_get_selected(opaque(simSpeed!)) != si { gtk_drop_down_set_selected(opaque(simSpeed!), si) }
        // status
        setText(stCursor, model.cursor.map { "X \(model.fmtLen($0.x))   Y \(model.fmtLen($0.y))" } ?? "")
        setText(stStats, "\(model.stats.pierces) pierces \u{2022} \(model.fmtLen(model.stats.cutLength)) \(p.units.label) cut \u{2022} \(timeString(model.stats.seconds))")
        let wc = model.toolpath.warnings.count
        gtk_button_set_label(stWarnings!.button, wc > 0 ? "\u{26A0} \(wc) warning\(wc == 1 ? "" : "s")" : "")
        setVisible(stWarnings, wc > 0)
        setText(stMessage, model.message ?? "")
        setVisible(stClose, model.message != nil)
        // editor status
        setText(esCursor, model.sketchCursor.map { "X \(model.fmtLen($0.x))   Y \(model.fmtLen($0.y))" } ?? "")
        let snapping = model.sketchSnapKind != .none && model.sketchTool != .select && model.sketchTool != .trim
        setText(esSnap, snapping ? "snap: \(snapName(model.sketchSnapKind))" : "")
        setText(esTyped, model.sketchInput.isEmpty ? "" : "Typed: \(model.sketchInput)   (Return to use, Esc to clear)")
        setText(esMessage, model.message ?? "")
        setVisible(esClose, model.message != nil)
        // banner
        if let f = model.nestProgress {
            setText(bannerText, "Nesting\u{2026}")
            gtk_button_set_label(bannerButton!.button, "Cancel")
            gtk_progress_bar_set_fraction(progress!.progress, f)
        } else if model.editLeads {
            setText(bannerText, "Editing lead-ins")
            setText(bannerDetail, "Click a contour to start its cut there \u{00B7} drag a pierce point to slide it along its contour \u{00B7} Alt-drag to place it anywhere \u{00B7} right-click for hole/outline side and reset. Applies to every copy of the part.")
            gtk_button_set_label(bannerButton!.button, "Done")
        }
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
        let editing = model.editingDrawingID != nil
        gtk_stack_set_visible_child_name(sidebarStack.stack, editing ? "edit" : "sheet")
        gtk_stack_set_visible_child_name(centerStack.stack, editing ? "edit" : "sheet")
        let showBanner = !editing && (model.nestProgress != nil || model.editLeads)
        setVisible(banner, showBanner)
        setVisible(progress, model.nestProgress != nil)
        setVisible(bannerDetail, model.nestProgress == nil)
        let showG = model.showGCode && !editing
        if showG != (gtk_widget_get_visible(gcodePanel!) != 0) {
            setVisible(gcodePanel, showG)
            if showG {
                // open at the remembered width
                UI.async { [weak self] in
                    guard let self else { return }
                    let w = Int(gtk_widget_get_width(self.innerPaned))
                    if w > 0 { gtk_paned_set_position(self.innerPaned.paned, gint(max(400, w - Int(self.settings.gcodeWidth)))) }
                }
            }
        }
        if editing != wasEditing {
            // the canvas that just appeared gets the keyboard (tool keys, typed coordinates)
            wasEditing = editing
            UI.async { [weak self] in self?.focusCanvas() }
        } else {
            UI.async { [weak self] in self?.focusCanvasIfNothingFocused() }
        }
    }

    private var wasEditing = false

    private func focusCanvasIfNothingFocused() {
        let focus = gtk_root_get_focus(OpaquePointer(window))
        if focus == nil { focusCanvas() }
    }

    private func refreshGCode() {
        guard model.showGCode && model.editingDrawingID == nil else { return }
        let g = model.gcode
        guard g != gcodeShown else { return }
        gcodeShown = g
        gtk_text_buffer_set_text(gtk_text_view_get_buffer(gcodeText!.textView), g, -1)
    }

    private func refreshTitle() {
        let p = model.project
        let sub = model.editingDrawing.map { "Editing \($0.name)" } ?? model.currentPost.name
        gtk_window_set_title(window.window, "\(p.name)\(model.isDirty ? "*" : "") \u{2014} \(sub) \u{2014} PlasmaCutCam")
    }

    // MARK: Menus

    indirect enum MenuEntry {
        /// id (action name), title, accelerators (GTK syntax, several separated by spaces), enabled,
        /// toggle state (nil: plain item)
        case item(String, String, String?, enabled: Bool, toggle: Bool?, () -> Void)
        case separator
        case label(String)
        case submenu(String, [MenuEntry])
    }

    private var actions: [String: OpaquePointer] = [:]
    private var actionHandlers: [String: () -> Void] = [:]
    private var accelsSet = Set<String>()
    private var menuSignature = ""

    private func item(_ id: String, _ title: String, _ accel: String? = nil, enabled: Bool = true, toggle: Bool? = nil,
                      _ f: @escaping () -> Void) -> MenuEntry {
        .item(id, title, accel, enabled: enabled, toggle: toggle, f)
    }

    private func menus() -> [(String, [MenuEntry])] {
        let m = model
        let editing = m.editingDrawingID != nil
        var recent: [MenuEntry] = []
        let jobs = m.recentJobs, drawings = m.recentDrawings
        for (i, (url, title)) in zip(jobs, RecentFiles.titles(jobs)).enumerated() { recent.append(item("recent-job-\(i)", title) { m.openAsked(url: url) }) }
        if !drawings.isEmpty {
            if !jobs.isEmpty { recent.append(.separator) }
            recent.append(.label("Drawings \u{2014} imported into the current job"))
            for (i, (url, title)) in zip(drawings, RecentFiles.titles(drawings)).enumerated() { recent.append(item("recent-drawing-\(i)", title) { m.openAsked(url: url) }) }
        }
        if !m.recentFiles.isEmpty { recent.append(.separator) }
        recent.append(item("recent-clear", "Clear Menu", enabled: !m.recentFiles.isEmpty) { m.clearRecentFiles() })
        return [
            ("_File", [
                item("new", "_New Job", "<Control>n") { m.newProject() },
                item("open", "_Open\u{2026}", "<Control>o") { m.openProject() },
                .submenu("Open _Recent", recent),
                .separator,
                item("import", "_Import DXF / SVG\u{2026}", "<Control>i") { m.importDrawingPanel() },
                .separator,
                item("save", "_Save", "<Control>s") { m.save() },
                item("save-as", "Save _As\u{2026}", "<Control><Shift>s") { m.save(as: true) },
                .separator,
                item("post", "_Post G-code\u{2026}", "<Control>e") { m.exportGCode() },
                .separator,
                item("quit", "_Quit", "<Control>q") { [weak self] in self.map { gtk_window_close($0.window.window) } },
            ]),
            ("_Edit", [
                item("undo", "_Undo", "<Control>z", enabled: m.canUndo) { m.undo() },
                item("redo", "_Redo", "<Control><Shift>z <Control>y", enabled: m.canRedo) { m.redo() },
                .separator,
                item("select-all", "Select _All", "<Control>a", enabled: editing) { m.sketchSelectAll() },
            ]),
            ("_Part", [
                item("nest", "_Nest All Parts", "<Control>k", enabled: !editing && !m.project.drawings.isEmpty && m.nestProgress == nil) { m.nest() },
                .separator,
                editing
                    ? item("edit-drawing", "_Finish Editing Drawing", "<Control><Shift>e") { m.endEditing() }
                    : item("edit-drawing", "_Edit Drawing", "<Control><Shift>e", enabled: m.drawingToEdit != nil) { m.editSelectedDrawing() },
                .separator,
                item("rotate-ccw", "Rotate 90\u{00B0} CCW  (R)", enabled: !editing && !m.selection.isEmpty) { m.rotateSelection(by: 90) },
                item("rotate-cw", "Rotate 90\u{00B0} CW  (Shift+R)", enabled: !editing && !m.selection.isEmpty) { m.rotateSelection(by: -90) },
                item("duplicate", "_Duplicate", "<Control>d", enabled: !editing && !m.selection.isEmpty) { m.duplicateSelection() },
                item("select-parts", "Select All _Parts", "<Control><Shift>a", enabled: !editing) { m.selection = Set(m.project.placements.map { $0.id }) },
                item("delete", "Delete  (Del)", enabled: !editing && !m.selection.isEmpty) { m.deleteSelection() },
            ]),
            ("_View", [
                item("fit", "Zoom to _Fit", "<Control>0") { [weak self] in self?.zoomToFit() },
                item("show-rapids", "Show _Rapids", toggle: m.showRapids) { m.showRapids.toggle() },
                item("show-leads", "Show _Lead-ins", toggle: m.showLeads) { m.showLeads.toggle() },
                item("show-dims", "Show _Dimensions", "<Control><Alt>d", toggle: m.showDimensions) { m.showDimensions.toggle() },
                item("edit-leads", "_Edit Lead-ins", "<Control>l", enabled: !editing, toggle: m.editLeads) { m.editLeads.toggle() },
                item("show-gcode", "Show _G-code", "<Control>g", toggle: m.showGCode) { m.showGCode.toggle() },
                .separator,
                item("sim-play", m.simPlaying ? "_Pause Simulation" : "_Play Simulation", "<Control><Alt>p", enabled: !editing) { m.simToggle() },
                item("sim-stop", "_Stop Simulation", enabled: !editing) { m.simStop() },
            ]),
            ("_Help", [
                item("help", "PlasmaCutCam _Help", "F1") { Help.show("index.html") },
                .separator,
                item("help-start", "Getting Started") { Help.show("getting-started.html") },
                item("help-import", "Importing Drawings") { Help.show("importing.html") },
                item("help-editor", "The Drawing Editor") { Help.show("drawing-editor.html") },
                item("help-leads", "Lead-ins and Pierce Points") { Help.show("lead-ins.html") },
                item("help-masso", "MASSO and G-code") { Help.show("masso-and-gcode.html") },
                .separator,
                item("help-keys", "Keyboard Shortcuts") { Help.show("keyboard-shortcuts.html") },
                item("help-trouble", "Troubleshooting") { Help.show("troubleshooting.html") },
                .separator,
                item("about", "_About PlasmaCutCam") { [weak self] in if let self { About.show(over: self.window) } },
            ]),
        ]
    }

    /// Rebuilds the menu bar when its items change; keeps the actions' enabled and ticked state current.
    private func refreshMenus() {
        let all = menus()
        var signature = ""
        func walk(_ entries: [MenuEntry]) {
            for e in entries {
                switch e {
                case .item(let id, let title, let accel, let enabled, let toggle, let f):
                    signature += "i\(id)|\(title);"
                    actionHandlers[id] = f
                    let action = actions[id] ?? makeAction(id, toggle: toggle)
                    g_simple_action_set_enabled(action, enabled ? 1 : 0)
                    if let toggle { g_simple_action_set_state(action, g_variant_new_boolean(toggle ? 1 : 0)) }
                    if let accel, !accelsSet.contains(id) {
                        accelsSet.insert(id)
                        let cs = accel.split(separator: " ").map { strdup(String($0)) }
                        var arr: [UnsafePointer<CChar>?] = cs.map { UnsafePointer($0) } + [nil]
                        arr.withUnsafeMutableBufferPointer { gtk_application_set_accels_for_action(app, "win." + id, $0.baseAddress) }
                        cs.forEach { free($0) }
                    }
                case .separator: signature += "-;"
                case .label(let t): signature += "l\(t);"
                case .submenu(let t, let sub): signature += "s\(t)["; walk(sub); signature += "]"
                }
            }
        }
        for (title, entries) in all { signature += "M\(title)["; walk(entries); signature += "]" }
        guard signature != menuSignature else { return }
        menuSignature = signature
        let bar = g_menu_new()!
        for (title, entries) in all { g_menu_append_submenu(bar, title, menuModel(buildMenu(entries))) }
        gtk_application_set_menubar(app, menuModel(bar))
        g_object_unref(rawp(bar))
    }

    private func makeAction(_ id: String, toggle: Bool?) -> OpaquePointer {
        let a: OpaquePointer = toggle.map { g_simple_action_new_stateful(id, nil, g_variant_new_boolean($0 ? 1 : 0)) } ?? g_simple_action_new(id, nil)
        onActivate(a) { [weak self] in
            guard let self else { return }
            // text fields keep their own Ctrl+Z / Ctrl+A
            if ["undo", "redo", "select-all"].contains(id), let focus = gtk_root_get_focus(OpaquePointer(self.window)), self.isTextField(focus) {
                let name = id == "undo" ? "text.undo" : id == "redo" ? "text.redo" : "selection.select-all"
                gtk_widget_activate_action_variant(focus, name, nil)
                return
            }
            self.commitTyping()
            self.actionHandlers[id]?()
        }
        g_action_map_add_action(OpaquePointer(window), a)
        actions[id] = a
        return a
    }

    private func isTextField(_ w: W) -> Bool {
        let t = String(cString: g_type_name(G_TYPE_FROM_INSTANCE_compat(w)))
        return t == "GtkText" || t == "GtkTextView"
    }

    private func menuModel(_ m: OpaquePointer) -> UnsafeMutablePointer<GMenuModel> { UnsafeMutablePointer<GMenuModel>(m) }

    private func buildMenu(_ entries: [MenuEntry]) -> OpaquePointer {
        let menu = g_menu_new()!
        var section = g_menu_new()!
        func flush() {
            if g_menu_model_get_n_items(menuModel(section)) > 0 { g_menu_append_section(menu, nil, menuModel(section)) }
            g_object_unref(rawp(section))
            section = g_menu_new()!
        }
        for e in entries {
            switch e {
            case .item(let id, let title, _, _, _, _):
                g_menu_append(section, title, "win." + id)
            case .separator:
                flush()
            case .label(let t):
                g_menu_append(section, t, "win.menu-label")   // no such action: shown greyed
            case .submenu(let t, let sub):
                g_menu_append_submenu(section, t, menuModel(buildMenu(sub)))
            }
        }
        flush()
        g_object_unref(rawp(section))
        return menu
    }

    // MARK: Closing

    private func closeRequested() -> Bool {
        commitTyping()
        if model.nestProgress != nil { model.cancelNest() }
        guard model.confirmDiscard() else { return true }   // keep the window open
        saveSettings()
        return false
    }

    private func saveSettings() {
        // the size it has now (GTK doesn't always copy a resize into the default size)
        let w = gtk_widget_get_width(window), h = gtk_widget_get_height(window)
        settings.maximized = gtk_window_is_maximized(window.window) != 0
        if !settings.maximized, w > 0, h > 0 { settings.width = Int(w); settings.height = Int(h) }
        settings.sidebarWidth = Double(gtk_paned_get_position(outerPaned.paned))
        if gtk_widget_get_visible(gcodePanel!) != 0 {
            settings.gcodeWidth = Double(gtk_widget_get_width(innerPaned) - gtk_paned_get_position(innerPaned.paned))
        }
        settings.save()
    }
}

/// The GType of an instance (G_TYPE_FROM_INSTANCE is a macro).
func G_TYPE_FROM_INSTANCE_compat(_ w: W) -> GType {
    UnsafeMutableRawPointer(w).assumingMemoryBound(to: GTypeInstance.self).pointee.g_class.pointee.g_type
}

/// Window size and sidebar widths, kept between runs.
struct WindowSettings: Codable {
    var width = 1400
    var height = 900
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
