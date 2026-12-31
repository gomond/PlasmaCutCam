import CGtk
import Foundation

/// GtkListBox row-selected: (row index, or -1 when none).
@discardableResult
private func onRowSelected(_ obj: UnsafeMutableRawPointer, _ f: @escaping (Int) -> Void) -> gulong {
    let box = Box(f)
    let t: @convention(c) (gpointer?, UnsafeMutablePointer<GtkListBoxRow>?, gpointer?) -> Void = { _, row, d in
        let b = Unmanaged<AnyObject>.fromOpaque(d!).takeUnretainedValue() as! Box<(Int) -> Void>
        b.f(row.map { Int(gtk_list_box_row_get_index($0)) } ?? -1)
    }
    let release: @convention(c) (gpointer?, UnsafeMutablePointer<GClosure>?) -> Void = { d, _ in
        if let d { Unmanaged<AnyObject>.fromOpaque(d).release() }
    }
    return pcc_signal_connect(obj, "row-selected", unsafeBitCast(t, to: GCallback.self),
                              Unmanaged.passRetained(box as AnyObject).toOpaque(), release)
}

/// Scrolling sidebar panel that shows a list of `FormRow`s (the GTK twin of Windows' FormHost).
final class FormHost {
    private final class Slot {
        var row: FormRow
        let container: W
        var label: W?
        var editor: W?
        var suffix: W?
        var buttons: [W] = []
        /// List rows: their check buttons and title / subtitle labels.
        var listChecks: [W] = []
        var listTitles: [W] = []
        init(row: FormRow, container: W) { self.row = row; self.container = container }
    }

    /// The scrolled window to put in the layout.
    let widget: W
    private let column: W
    private var slots: [Slot] = []
    private var suppress = false
    /// Entry / text view → commit closure, for Enter, focus loss and commitFocused().
    private var commits: [UnsafeMutableRawPointer: () -> Void] = [:]
    private var reverts: [UnsafeMutableRawPointer: () -> Void] = [:]
    private var justCommitted: W?

    init() {
        widget = gtk_scrolled_window_new()!
        gtk_scrolled_window_set_policy(widget.scrolled, GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC)
        gtk_widget_set_vexpand(widget, 1)
        column = vbox(6)
        margins(column, 10)
        gtk_scrolled_window_set_child(widget.scrolled, column)
    }

    // MARK: Rows

    /// Replaces the rows; widgets of rows with the same key and shape are kept and updated.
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
                let s = build(r)
                update(s)
                newSlots.append(s)
            }
        }
        for s in old.values { destroy(s) }
        // keep the widgets in row order
        var prev: W? = nil
        for s in newSlots {
            gtk_box_reorder_child_after(column.box, s.container, prev)
            prev = s.container
        }
        slots = newSlots
    }

    /// Commits a field that is being typed in (before a menu command or tab change runs).
    func commitFocused() {
        guard let root = gtk_widget_get_root(widget), let focus = gtk_root_get_focus(root) else { return }
        // the focus is the GtkText inside a GtkEntry, or the text view itself
        var w: W? = focus
        while let cur = w {
            if let c = commits[rawp(cur)] { c(); return }
            w = gtk_widget_get_parent(cur)
        }
    }

    private func build(_ r: FormRow) -> Slot {
        let container = hbox(6)
        gtk_widget_set_margin_start(container, gint(16 * r.indent))
        gtk_box_append(column.box, container)
        let s = Slot(row: r, container: container)
        switch r.kind {
        case .header:
            let l = label("", css: ["pcc-header"])
            gtk_widget_set_hexpand(l, 1)
            gtk_label_set_wrap(l.label, 1)
            s.label = l
            append(container, l)
        case .note:
            let l = label("", wrap: true)
            gtk_widget_set_hexpand(l, 1)
            s.label = l
            append(container, l)
        case .value:
            s.label = label("")
            gtk_widget_set_hexpand(s.label!, 1)
            let v = label("", xalign: 1)
            gtk_label_set_ellipsize(v.label, PANGO_ELLIPSIZE_END)
            s.editor = v
            append(container, s.label!); append(container, v)
        case .number(_, _, _, _, _, _, let b):
            s.label = label("")
            gtk_widget_set_hexpand(s.label!, 1)
            gtk_label_set_ellipsize(s.label!.label, PANGO_ELLIPSIZE_END)
            let e = entry(s, multiline: false)
            gtk_editable_set_width_chars(e.editable, 7)
            gtk_editable_set_max_width_chars(e.editable, 7)
            gtk_editable_set_alignment(e.editable, 1)
            s.suffix = label("", css: ["dim-label"])
            append(container, s.label!); append(container, e); append(container, s.suffix!)
            if let b { let bw = makeButton(s, b, index: 0); append(container, bw) }
        case .text(let l, _, let m, let ph, _, let b):
            if !l.isEmpty { s.label = label(""); append(container, s.label!) }
            let e = entry(s, multiline: m)
            if !m, !ph.isEmpty { gtk_entry_set_placeholder_text(e.entry, ph) }
            if m {
                let sc = gtk_scrolled_window_new()!
                gtk_scrolled_window_set_child(sc.scrolled, e)
                gtk_scrolled_window_set_min_content_height(sc.scrolled, 70)
                gtk_widget_set_hexpand(sc, 1)
                gtk_widget_add_css_class(sc, "frame")
                if s.label != nil { gtk_orientable_set_orientation(OpaquePointer(container), GTK_ORIENTATION_VERTICAL) }
                append(container, sc)
            } else {
                gtk_widget_set_hexpand(e, 1)
                append(container, e)
            }
            if let b { append(container, makeButton(s, b, index: 0)) }
        case .picker:
            s.label = label("")
            gtk_widget_set_hexpand(s.label!, 1)
            let dd = dropDown(nil)
            gtk_widget_set_size_request(dd, 170, -1)
            s.editor = dd
            onNotify(rawp(dd), "selected") { [weak self, weak s] in
                guard let self, let s, !self.suppress, case .picker(_, let options, _, let set) = s.row.kind else { return }
                let i = Int(gtk_drop_down_get_selected(opaque(dd)))
                if i >= 0 && i < options.count { set(i) }
            }
            append(container, s.label!); append(container, dd)
        case .toggle:
            let c = gtk_check_button_new_with_label("")!
            s.editor = c
            on(rawp(c), "toggled") { [weak self, weak s] in
                guard let self, let s, !self.suppress, case .toggle(_, _, _, let set) = s.row.kind else { return }
                set(gtk_check_button_get_active(c.check) != 0)
            }
            append(container, c)
        case .buttons(let bs, let columns, let right):
            if columns > 0 {
                let g = gtk_grid_new()!
                gtk_grid_set_column_spacing(g.grid, 4)
                gtk_grid_set_row_spacing(g.grid, 4)
                gtk_grid_set_column_homogeneous(g.grid, 1)
                gtk_widget_set_hexpand(g, 1)
                gtk_widget_add_css_class(g, "pcc-grid")
                for (i, b) in bs.enumerated() {
                    let w = makeButton(s, b, index: i)
                    // a narrow sidebar shortens the labels rather than widening the panel
                    if let l = gtk_button_get_child(w.button) { gtk_label_set_ellipsize(l.label, PANGO_ELLIPSIZE_END) }
                    gtk_grid_attach(g.grid, w, gint(i % columns), gint(i / columns), 1, 1)
                }
                append(container, g)
            } else {
                let flow = gtk_flow_box_new()!
                gtk_flow_box_set_selection_mode(OpaquePointer(flow), GTK_SELECTION_NONE)
                gtk_flow_box_set_column_spacing(OpaquePointer(flow), 4)
                gtk_flow_box_set_row_spacing(OpaquePointer(flow), 4)
                gtk_flow_box_set_max_children_per_line(OpaquePointer(flow), 8)
                gtk_widget_set_hexpand(flow, 1)
                if right { gtk_widget_set_halign(flow, GTK_ALIGN_END) }
                for (i, b) in bs.enumerated() {
                    gtk_flow_box_append(OpaquePointer(flow), makeButton(s, b, index: i))
                }
                // flow box children take focus themselves; let the buttons have it
                var child = gtk_widget_get_first_child(flow)
                while let c = child { gtk_widget_set_focusable(c, 0); child = gtk_widget_get_next_sibling(c) }
                append(container, flow)
            }
        case .list:
            let lb = gtk_list_box_new()!
            gtk_list_box_set_selection_mode(lb.listBox, GTK_SELECTION_SINGLE)
            gtk_widget_add_css_class(lb, "frame")
            gtk_widget_set_hexpand(lb, 1)
            s.editor = lb
            onRowSelected(rawp(lb)) { [weak self, weak s] i in
                guard let self, let s, !self.suppress, i >= 0, case .list(_, _, let select, _) = s.row.kind else { return }
                select(i)
            }
            append(container, lb)
        case .gap:
            gtk_widget_set_size_request(container, -1, 4)
        }
        return s
    }

    private func entry(_ s: Slot, multiline: Bool) -> W {
        let e: W
        if multiline {
            e = gtk_text_view_new()!
            gtk_text_view_set_wrap_mode(e.textView, GTK_WRAP_WORD_CHAR)
            margins(e, 0)
            gtk_text_view_set_left_margin(e.textView, 4); gtk_text_view_set_right_margin(e.textView, 4)
        } else {
            e = gtk_entry_new()!
            on(rawp(e), "activate") { [weak self] in
                guard let self else { return }
                self.commits[rawp(e)]?()
                // let the refresh this commit causes show the model's value (e.g. rounded), then go
                // back to protecting whatever is typed next
                self.justCommitted = e
                UI.async { [weak self] in
                    UI.async { if self?.justCommitted == e { self?.justCommitted = nil } }
                }
            }
        }
        s.editor = e
        // commit when the field loses focus; Esc puts the old value back
        let focus = gtk_event_controller_focus_new()!
        on(rawp(focus), "leave") { [weak self] in
            guard let self else { return }
            self.commits[rawp(e)]?()
            self.justCommitted = nil
        }
        gtk_widget_add_controller(e, focus)
        let keys = gtk_event_controller_key_new()!
        onKey(rawp(keys)) { [weak self] kv, _ in
            guard kv == UInt32(GDK_KEY_Escape), let r = self?.reverts[rawp(e)] else { return false }
            r()
            return true
        }
        gtk_widget_add_controller(e, keys)
        return e
    }

    private func makeButton(_ s: Slot, _ b: FormButton, index: Int) -> W {
        let w: W = b.checked != nil ? gtk_toggle_button_new_with_label(b.title)! : gtk_button_new_with_label(b.title)!
        if let tip = b.tip { gtk_widget_set_tooltip_text(w, tip) }
        on(rawp(w), "clicked") { [weak self, weak s] in
            guard let self, let s, !self.suppress else { return }
            self.commitFocused()
            let bs: [FormButton]
            switch s.row.kind {
            case .buttons(let list, _, _): bs = list
            case .number(_, _, _, _, _, _, let b?), .text(_, _, _, _, _, let b?): bs = [b]
            default: bs = []
            }
            guard bs.indices.contains(index) else { return }
            bs[index].action()
            // a toggle shows the model's state, not its own click
            if let c = bs[index].checked { self.suppress = true; setToggle(w, c); self.suppress = false }
        }
        s.buttons.append(w)
        return w
    }

    private func setEditText(_ e: W, _ v: String, multiline: Bool) {
        let focused = gtk_widget_has_focus(e) != 0 || (gtk_widget_get_focus_child(e) != nil)
        if focused && justCommitted != e { return }   // don't overwrite typing
        if multiline {
            let buf = gtk_text_view_get_buffer(e.textView)
            if textViewText(e) != v { gtk_text_buffer_set_text(buf, v, -1) }
        } else {
            replaceText(e, v)
        }
    }

    /// Sets an entry's text, keeping the cursor at the end (set_text puts it at the start).
    private func replaceText(_ e: W, _ v: String) {
        guard entryText(e) != v else { return }
        gtk_editable_set_text(e.editable, v)
        gtk_editable_set_position(e.editable, -1)
    }

    private func entryText(_ e: W) -> String { gtk_editable_get_text(e.editable).map { String(cString: $0) } ?? "" }

    private func textViewText(_ e: W) -> String {
        let buf = gtk_text_view_get_buffer(e.textView)
        var a = GtkTextIter(), b = GtkTextIter()
        gtk_text_buffer_get_bounds(buf, &a, &b)
        guard let c = gtk_text_buffer_get_text(buf, &a, &b, 1) else { return "" }
        defer { g_free(c) }
        return String(cString: c)
    }

    private func noteClass(_ style: NoteStyle) -> String {
        switch style {
        case .caption: return "pcc-caption"
        case .normal: return "pcc-normal"
        case .warning: return "pcc-warning"
        case .success: return "pcc-success"
        }
    }

    private func setClass(_ w: W, _ cls: String, among all: [String]) {
        for c in all where c != cls { gtk_widget_remove_css_class(w, c) }
        gtk_widget_add_css_class(w, cls)
    }

    private func update(_ s: Slot) {
        switch s.row.kind {
        case .header(let t):
            setText(s.label, t)
        case .note(let t, let style):
            setText(s.label, t)
            if let l = s.label { setClass(l, noteClass(style), among: ["pcc-caption", "pcc-normal", "pcc-warning", "pcc-success"]) }
        case .value(let l, let v, let warn):
            setText(s.label, l)
            setText(s.editor, v)
            if let e = s.editor { if warn { gtk_widget_add_css_class(e, "pcc-warning") } else { gtk_widget_remove_css_class(e, "pcc-warning") } }
        case .number(let l, let v, let digits, let suf, let enabled, let set, let b):
            setText(s.label, l)
            setText(s.suffix, suf)
            guard let e = s.editor else { break }
            setEditText(e, Self.format(v, digits), multiline: false)
            enable(e, enabled)
            commits[rawp(e)] = { [weak self] in
                guard let self else { return }
                let t = self.entryText(e).replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)
                if let d = Double(t), d.isFinite {
                    if Self.format(d, digits) != Self.format(v, digits) { set(d) }
                    self.replaceText(e, Self.format(d, digits))
                } else {
                    beep()
                    self.replaceText(e, Self.format(v, digits))
                }
            }
            reverts[rawp(e)] = { gtk_editable_set_text(e.editable, Self.format(v, digits)) }
            if let b { updateButtons(s, [b]) }
        case .text(let l, let v, let m, _, let set, let b):
            setText(s.label, l)
            guard let e = s.editor else { break }
            setEditText(e, v, multiline: m)
            commits[rawp(e)] = { [weak self] in
                guard let self else { return }
                let t = m ? self.textViewText(e) : self.entryText(e)
                if t != v { set(t) }
            }
            reverts[rawp(e)] = { [weak self] in self?.setEditText(e, v, multiline: m) }
            if let b { updateButtons(s, [b]) }
        case .picker(let l, let options, let sel, _):
            setText(s.label, l)
            guard let dd = s.editor else { break }
            if let model = gtk_drop_down_get_model(opaque(dd)), stringListItems(model) == options {
                // same choices
            } else {
                let list = gtk_string_list_new(nil)!
                for o in options { gtk_string_list_append(list, o) }
                gtk_drop_down_set_model(opaque(dd), list)
                g_object_unref(rawp(list))
            }
            let want = sel.map { guint($0) } ?? guint(GTK_INVALID_LIST_POSITION)
            if gtk_drop_down_get_selected(opaque(dd)) != want { gtk_drop_down_set_selected(opaque(dd), want) }
        case .toggle(let l, let on, let enabled, _):
            guard let c = s.editor else { break }
            let cur = gtk_check_button_get_label(c.check).map { String(cString: $0) } ?? ""
            if cur != l { gtk_check_button_set_label(c.check, l) }
            if (gtk_check_button_get_active(c.check) != 0) != on { gtk_check_button_set_active(c.check, on ? 1 : 0) }
            enable(c, enabled)
        case .buttons(let bs, _, _):
            updateButtons(s, bs)
        case .list(let items, let sel, _, let check):
            guard let lb = s.editor else { break }
            if s.listTitles.count != items.count {
                while let child = gtk_widget_get_first_child(lb) { gtk_list_box_remove(lb.listBox, child) }
                s.listChecks = []; s.listTitles = []
                for i in items.indices {
                    let row = hbox(8)
                    margins(row, 6)
                    if check != nil {
                        let c = gtk_check_button_new()!
                        on(rawp(c), "toggled") { [weak self, weak s] in
                            guard let self, let s, !self.suppress, case .list(_, _, _, let check?) = s.row.kind else { return }
                            check(i, gtk_check_button_get_active(c.check) != 0)
                        }
                        append(row, c)
                        s.listChecks.append(c)
                    }
                    let text = label("")
                    gtk_label_set_ellipsize(text.label, PANGO_ELLIPSIZE_END)
                    gtk_widget_set_hexpand(text, 1)
                    append(row, text)
                    s.listTitles.append(text)
                    gtk_list_box_append(lb.listBox, row)
                }
            }
            for (i, item) in items.enumerated() {
                let markup = "<b>\(escapeMarkup(item.title))</b>" + (item.subtitle.isEmpty ? "" : "\n<small>\(escapeMarkup(item.subtitle))</small>")
                gtk_label_set_markup(s.listTitles[i].label, markup)
                if check != nil, s.listChecks.indices.contains(i) {
                    let on = item.checked == true
                    if (gtk_check_button_get_active(s.listChecks[i].check) != 0) != on { gtk_check_button_set_active(s.listChecks[i].check, on ? 1 : 0) }
                }
            }
            let current = gtk_list_box_get_selected_row(lb.listBox).map { Int(gtk_list_box_row_get_index($0)) }
            if current != sel {
                if let sel, let row = gtk_list_box_get_row_at_index(lb.listBox, gint(sel)) { gtk_list_box_select_row(lb.listBox, row) }
                else { gtk_list_box_unselect_all(lb.listBox) }
            }
        case .gap:
            break
        }
    }

    private func updateButtons(_ s: Slot, _ bs: [FormButton]) {
        for (w, b) in zip(s.buttons, bs) {
            let cur = gtk_button_get_label(w.button).map { String(cString: $0) } ?? ""
            if cur != b.title { gtk_button_set_label(w.button, b.title) }
            enable(w, b.enabled)
            if let c = b.checked { setToggle(w, c) }
        }
    }

    private func destroy(_ s: Slot) {
        var all: [W] = [s.label, s.editor, s.suffix].compactMap { $0 }
        all += s.buttons
        for w in all { commits[rawp(w)] = nil; reverts[rawp(w)] = nil }
        gtk_box_remove(column.box, s.container)
    }

    private func stringListItems(_ model: OpaquePointer) -> [String] {
        var out: [String] = []
        let n = g_list_model_get_n_items(model)
        for i in 0..<n {
            if let p = gtk_string_list_get_string(model, i) { out.append(String(cString: p)) } else { return [] }
        }
        return out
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
}

func escapeMarkup(_ s: String) -> String {
    s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
}
