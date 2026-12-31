import CGtk
import Foundation

/// Mouse input for a canvas: press / drag / release of any button, double-clicks, motion, leave and
/// the scroll wheel, in widget coordinates (points, y down). GtkGestureClick stops reporting once the
/// pointer moves, so presses and releases come from a GtkGestureDrag and double-clicks are counted here.
final class PointerInput {
    struct Event {
        var x: Double
        var y: Double
        var button: Int
        var clicks: Int
        var mods: Mods
    }

    var onPress: (Event) -> Void = { _ in }
    var onDrag: (Event) -> Void = { _ in }
    var onRelease: (Event) -> Void = { _ in }
    var onMove: (Double, Double, Mods) -> Void = { _, _, _ in }
    var onLeave: () -> Void = {}
    /// (dx, dy, x, y, mods): wheel notches or touchpad distance.
    var onScroll: (Double, Double, Double, Double, Mods) -> Void = { _, _, _, _, _ in }
    /// Pinch zoom: factor since the last report, at (x, y).
    var onPinch: (Double, Double, Double) -> Void = { _, _, _ in }

    private var start = (x: 0.0, y: 0.0)
    private var button = 1
    private var last = (x: 0.0, y: 0.0)
    private var lastPress: (time: Int, x: Double, y: Double, button: Int, clicks: Int)?
    private var pinchScale = 1.0

    init(_ area: W) {
        let drag = gtk_gesture_drag_new()!
        gtk_gesture_single_set_button(drag, 0)   // every button
        onXY(rawp(drag), "drag-begin") { [weak self] x, y in
            guard let self else { return }
            self.start = (x, y)
            self.last = (x, y)
            self.button = Int(gtk_gesture_single_get_current_button(drag))
            let mods = Mods.current(drag)
            // double-click: a second press of the same button, soon, near the first
            let now = Int(g_get_monotonic_time())
            var clicks = 1
            if let p = self.lastPress, p.button == self.button, now - p.time < 400_000, abs(p.x - x) < 6, abs(p.y - y) < 6 {
                clicks = p.clicks + 1
            }
            self.lastPress = (now, x, y, self.button, clicks)
            self.onPress(Event(x: x, y: y, button: self.button, clicks: clicks, mods: mods))
        }
        onXY(rawp(drag), "drag-update") { [weak self] dx, dy in
            guard let self else { return }
            let p = (self.start.x + dx, self.start.y + dy)
            self.last = p
            self.onDrag(Event(x: p.0, y: p.1, button: self.button, clicks: 1, mods: Mods.current(drag)))
        }
        onXY(rawp(drag), "drag-end") { [weak self] dx, dy in
            guard let self else { return }
            self.onRelease(Event(x: self.start.x + dx, y: self.start.y + dy, button: self.button, clicks: 1,
                                 mods: Mods.current(drag)))
        }
        gtk_widget_add_controller(area, drag)

        let motion = gtk_event_controller_motion_new()!
        onXY(rawp(motion), "motion") { [weak self] x, y in
            self?.last = (x, y)
            self?.onMove(x, y, Mods.current(motion))
        }
        on(rawp(motion), "leave") { [weak self] in self?.onLeave() }
        gtk_widget_add_controller(area, motion)

        let scroll = gtk_event_controller_scroll_new(GTK_EVENT_CONTROLLER_SCROLL_BOTH_AXES)!
        onScrollSignal(rawp(scroll)) { [weak self] dx, dy in
            guard let self else { return false }
            self.onScroll(dx, dy, self.last.x, self.last.y, Mods.current(scroll))
            return true
        }
        gtk_widget_add_controller(area, scroll)

        let zoom = gtk_gesture_zoom_new()!
        on(rawp(zoom), "begin") { [weak self] in self?.pinchScale = 1 }
        let t: @convention(c) (OpaquePointer?, gdouble, gpointer?) -> Void = { g, scale, d in
            guard let d, let g else { return }
            let me = Unmanaged<PointerInput>.fromOpaque(d).takeUnretainedValue()
            var cx = 0.0, cy = 0.0
            _ = gtk_gesture_get_bounding_box_center(g, &cx, &cy)
            me.onPinch(scale / me.pinchScale, cx, cy)
            me.pinchScale = scale
        }
        pcc_signal_connect(rawp(zoom), "scale-changed", unsafeBitCast(t, to: GCallback.self), Unmanaged.passUnretained(self).toOpaque(), nil)
        gtk_widget_add_controller(area, zoom)
    }
}

/// Keys pressed while a widget has focus: (keyval, mods) -> handled.
func addKeyHandler(_ w: W, _ f: @escaping (UInt32, Mods) -> Bool) {
    let keys = gtk_event_controller_key_new()!
    onKey(rawp(keys)) { kv, state in f(kv, Mods(raw: state)) }
    gtk_widget_add_controller(w, keys)
}

/// A small right-click menu: items with a tick, greyed items and separators.
final class PopupMenu {
    private var items: [(title: String, enabled: Bool, checked: Bool, action: () -> Void)?] = []

    func add(_ title: String, enabled: Bool = true, checked: Bool = false, _ action: @escaping () -> Void) {
        items.append((title, enabled, checked, action))
    }

    func separator() { items.append(nil) }

    /// Shows the menu at (x, y) in `parent`'s coordinates.
    func show(on parent: W, x: Double, y: Double) {
        let pop = gtk_popover_new()!
        gtk_popover_set_has_arrow(pop.popover, 0)
        gtk_widget_set_halign(pop, GTK_ALIGN_START)
        let col = vbox(0)
        for item in items {
            guard let item else {
                let sep = gtk_separator_new(GTK_ORIENTATION_HORIZONTAL)!
                gtk_widget_set_margin_top(sep, 4); gtk_widget_set_margin_bottom(sep, 4)
                append(col, sep)
                continue
            }
            let b = gtk_button_new()!
            let l = label((item.checked ? "\u{2713}  " : "     ") + item.title)
            gtk_button_set_child(b.button, l)
            gtk_widget_add_css_class(b, "flat")
            enable(b, item.enabled)
            let action = item.action
            on(rawp(b), "clicked") {
                gtk_popover_popdown(pop.popover)
                action()
            }
            append(col, b)
        }
        gtk_popover_set_child(pop.popover, col)
        gtk_widget_set_parent(pop, parent)
        var r = GdkRectangle(x: gint(x), y: gint(y), width: 1, height: 1)
        gtk_popover_set_pointing_to(pop.popover, &r)
        on(rawp(pop), "closed") { UI.async { gtk_widget_unparent(pop) } }
        gtk_popover_popup(pop.popover)
    }
}
