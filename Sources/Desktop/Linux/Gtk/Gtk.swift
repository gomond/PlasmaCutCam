import CGtk
import Foundation
import Observation

// Small helpers for calling GTK 4 from Swift: pointer casts, signals with Swift closures, the UI
// thread queue and timers. GTK's C macros (GTK_BUTTON(w) and so on) aren't available in Swift, so
// widgets are passed around as `W` and cast where a typed pointer is needed.

typealias W = UnsafeMutablePointer<GtkWidget>

@inline(__always) func opaque(_ w: W) -> OpaquePointer { OpaquePointer(w) }

/// A widget as the GTK type a function wants (GTK_LABEL(w) and friends are macros).
extension UnsafeMutablePointer where Pointee == GtkWidget {
    @inline(__always) private func to<T>(_: T.Type) -> UnsafeMutablePointer<T> { UnsafeMutablePointer<T>(OpaquePointer(self)) }
    var label: OpaquePointer { OpaquePointer(self) }
    var box: UnsafeMutablePointer<GtkBox> { to(GtkBox.self) }
    var button: UnsafeMutablePointer<GtkButton> { to(GtkButton.self) }
    var toggle: UnsafeMutablePointer<GtkToggleButton> { to(GtkToggleButton.self) }
    var check: UnsafeMutablePointer<GtkCheckButton> { to(GtkCheckButton.self) }
    var window: UnsafeMutablePointer<GtkWindow> { to(GtkWindow.self) }
    var entry: UnsafeMutablePointer<GtkEntry> { to(GtkEntry.self) }
    var editable: OpaquePointer { OpaquePointer(self) }
    var textView: UnsafeMutablePointer<GtkTextView> { to(GtkTextView.self) }
    var scrolled: OpaquePointer { OpaquePointer(self) }
    var grid: UnsafeMutablePointer<GtkGrid> { to(GtkGrid.self) }
    var paned: OpaquePointer { OpaquePointer(self) }
    var stack: OpaquePointer { OpaquePointer(self) }
    var popover: UnsafeMutablePointer<GtkPopover> { to(GtkPopover.self) }
    var listBox: OpaquePointer { OpaquePointer(self) }
    var listRow: UnsafeMutablePointer<GtkListBoxRow> { to(GtkListBoxRow.self) }
    var progress: OpaquePointer { OpaquePointer(self) }
    var range: UnsafeMutablePointer<GtkRange> { to(GtkRange.self) }
    var scale: UnsafeMutablePointer<GtkScale> { to(GtkScale.self) }
    var appWindow: UnsafeMutablePointer<GtkApplicationWindow> { to(GtkApplicationWindow.self) }
    var drawingArea: UnsafeMutablePointer<GtkDrawingArea> { to(GtkDrawingArea.self) }
    var raw: UnsafeMutableRawPointer { UnsafeMutableRawPointer(self) }
}
/// Any GTK object pointer as a widget.
@inline(__always) func widget(_ p: OpaquePointer) -> W { W(p) }
@inline(__always) func widget<T>(_ p: UnsafeMutablePointer<T>) -> W { W(OpaquePointer(p)) }
/// Raw pointer to any C pointer, for g_signal_connect and g_object_unref.
@inline(__always) func rawp(_ p: W) -> UnsafeMutableRawPointer { UnsafeMutableRawPointer(p) }
@inline(__always) func rawp(_ p: OpaquePointer) -> UnsafeMutableRawPointer { UnsafeMutableRawPointer(p) }
@inline(__always) func rawp<T>(_ p: UnsafeMutablePointer<T>) -> UnsafeMutableRawPointer { UnsafeMutableRawPointer(p) }

// MARK: Signals

/// Holds a Swift closure for the lifetime of a signal connection.
final class Box<T> {
    let f: T
    init(_ f: T) { self.f = f }
}

private let releaseBox: @convention(c) (gpointer?, UnsafeMutablePointer<GClosure>?) -> Void = { data, _ in
    if let data { Unmanaged<AnyObject>.fromOpaque(data).release() }
}

@discardableResult
private func connectRaw<T>(_ obj: UnsafeMutableRawPointer, _ signal: String, _ handler: GCallback, _ f: T) -> gulong {
    let box = Box(f)
    let data = Unmanaged.passRetained(box as AnyObject).toOpaque()
    return pcc_signal_connect(obj, signal, handler, data, releaseBox)
}

private func box<T>(_ data: gpointer?) -> T { (Unmanaged<AnyObject>.fromOpaque(data!).takeUnretainedValue() as! Box<T>).f }

typealias VoidFn = () -> Void

/// Signals with no arguments: clicked, toggled, activate, leave ...
@discardableResult
func on(_ obj: UnsafeMutableRawPointer, _ signal: String, _ f: @escaping VoidFn) -> gulong {
    let t: @convention(c) (gpointer?, gpointer?) -> Void = { _, d in (box(d) as VoidFn)() }
    return connectRaw(obj, signal, unsafeBitCast(t, to: GCallback.self), f)
}

/// Signals that return a gboolean with no arguments (close-request).
@discardableResult
func onBool(_ obj: UnsafeMutableRawPointer, _ signal: String, _ f: @escaping () -> Bool) -> gulong {
    let t: @convention(c) (gpointer?, gpointer?) -> gboolean = { _, d in (box(d) as () -> Bool)() ? 1 : 0 }
    return connectRaw(obj, signal, unsafeBitCast(t, to: GCallback.self), f)
}

/// "notify::property" signals.
@discardableResult
func onNotify(_ obj: UnsafeMutableRawPointer, _ property: String, _ f: @escaping VoidFn) -> gulong {
    let t: @convention(c) (gpointer?, gpointer?, gpointer?) -> Void = { _, _, d in (box(d) as VoidFn)() }
    return connectRaw(obj, "notify::" + property, unsafeBitCast(t, to: GCallback.self), f)
}

/// GtkGestureClick pressed / released: (number of presses, x, y).
@discardableResult
func onClick(_ obj: UnsafeMutableRawPointer, _ signal: String, _ f: @escaping (Int, Double, Double) -> Void) -> gulong {
    let t: @convention(c) (gpointer?, gint, gdouble, gdouble, gpointer?) -> Void = { _, n, x, y, d in
        (box(d) as (Int, Double, Double) -> Void)(Int(n), x, y)
    }
    return connectRaw(obj, signal, unsafeBitCast(t, to: GCallback.self), f)
}

/// GtkEventControllerMotion motion: (x, y).
@discardableResult
func onXY(_ obj: UnsafeMutableRawPointer, _ signal: String, _ f: @escaping (Double, Double) -> Void) -> gulong {
    let t: @convention(c) (gpointer?, gdouble, gdouble, gpointer?) -> Void = { _, x, y, d in (box(d) as (Double, Double) -> Void)(x, y) }
    return connectRaw(obj, signal, unsafeBitCast(t, to: GCallback.self), f)
}

/// GtkEventControllerScroll scroll: (dx, dy) -> handled.
@discardableResult
func onScrollSignal(_ obj: UnsafeMutableRawPointer, _ f: @escaping (Double, Double) -> Bool) -> gulong {
    let t: @convention(c) (gpointer?, gdouble, gdouble, gpointer?) -> gboolean = { _, x, y, d in
        (box(d) as (Double, Double) -> Bool)(x, y) ? 1 : 0
    }
    return connectRaw(obj, "scroll", unsafeBitCast(t, to: GCallback.self), f)
}

/// GtkEventControllerKey key-pressed: (keyval, modifier state) -> handled.
@discardableResult
func onKey(_ obj: UnsafeMutableRawPointer, _ f: @escaping (UInt32, UInt32) -> Bool) -> gulong {
    let t: @convention(c) (gpointer?, guint, guint, UInt32, gpointer?) -> gboolean = { _, kv, _, state, d in
        (box(d) as (UInt32, UInt32) -> Bool)(kv, state) ? 1 : 0
    }
    return connectRaw(obj, "key-pressed", unsafeBitCast(t, to: GCallback.self), f)
}

/// GtkDrawingArea resize: (width, height).
@discardableResult
func onResize(_ obj: UnsafeMutableRawPointer, _ f: @escaping (Int, Int) -> Void) -> gulong {
    let t: @convention(c) (gpointer?, gint, gint, gpointer?) -> Void = { _, w, h, d in (box(d) as (Int, Int) -> Void)(Int(w), Int(h)) }
    return connectRaw(obj, "resize", unsafeBitCast(t, to: GCallback.self), f)
}

/// GtkDropTarget drop: (value, x, y) -> accepted.
@discardableResult
func onDrop(_ obj: UnsafeMutableRawPointer, _ f: @escaping (UnsafePointer<GValue>?) -> Bool) -> gulong {
    let t: @convention(c) (gpointer?, UnsafePointer<GValue>?, gdouble, gdouble, gpointer?) -> gboolean = { _, v, _, _, d in
        (box(d) as (UnsafePointer<GValue>?) -> Bool)(v) ? 1 : 0
    }
    return connectRaw(obj, "drop", unsafeBitCast(t, to: GCallback.self), f)
}

/// GSimpleAction activate (parameter ignored).
@discardableResult
func onActivate(_ action: OpaquePointer, _ f: @escaping VoidFn) -> gulong {
    let t: @convention(c) (gpointer?, OpaquePointer?, gpointer?) -> Void = { _, _, d in (box(d) as VoidFn)() }
    return connectRaw(rawp(action), "activate", unsafeBitCast(t, to: GCallback.self), f)
}

/// Draw function of a GtkDrawingArea.
func setDrawFunc(_ area: W, _ f: @escaping (OpaquePointer, Int, Int) -> Void) {
    let t: GtkDrawingAreaDrawFunc = { _, cr, w, h, d in
        guard let cr else { return }
        (box(d) as (OpaquePointer, Int, Int) -> Void)(cr, Int(w), Int(h))
    }
    let data = Unmanaged.passRetained(Box(f) as AnyObject).toOpaque()
    let destroy: GDestroyNotify = { d in if let d { Unmanaged<AnyObject>.fromOpaque(d).release() } }
    gtk_drawing_area_set_draw_func(area.drawingArea, t, data, destroy)
}

/// Callback of an asynchronous GIO / GTK call (file and alert dialogs).
func asyncCallback(_ f: @escaping (OpaquePointer?, OpaquePointer?) -> Void) -> (GAsyncReadyCallback, gpointer) {
    let t: GAsyncReadyCallback = { src, res, d in
        guard let d else { return }
        let b = Unmanaged<AnyObject>.fromOpaque(d).takeRetainedValue() as! Box<(OpaquePointer?, OpaquePointer?) -> Void>
        b.f(src.map { OpaquePointer($0) }, res)
    }
    return (t, Unmanaged.passRetained(Box(f) as AnyObject).toOpaque())
}

// MARK: The UI thread

enum UI {
    /// A timer from `after`, for `cancel`.
    typealias TimerID = guint

    private static let lock = NSLock()
    private static var queue: [() -> Void] = []
    private static var posted = false

    /// Runs `f` on the UI thread soon (callable from any thread).
    static func async(_ f: @escaping () -> Void) {
        lock.lock()
        queue.append(f)
        let needPost = !posted
        posted = true
        lock.unlock()
        guard needPost else { return }
        let cb: @convention(c) (gpointer?) -> gboolean = { _ in UI.drain(); return 0 }
        g_idle_add_full(G_PRIORITY_DEFAULT, cb, nil, nil)
    }

    static func drain() {
        lock.lock()
        let items = queue
        queue.removeAll()
        posted = false
        lock.unlock()
        for f in items { f() }
    }

    private static var timers: [guint: (repeats: Bool, f: () -> Void)] = [:]
    private static var nextKey: UInt = 0
    private static var keyToSource: [UInt: guint] = [:]

    @discardableResult
    static func after(_ seconds: Double, repeats: Bool = false, _ f: @escaping () -> Void) -> TimerID {
        nextKey += 1
        let key = nextKey
        let cb: @convention(c) (gpointer?) -> gboolean = { d in
            let key = UInt(bitPattern: d)
            guard let id = UI.keyToSource[key], let t = UI.timers[id] else { return 0 }
            if !t.repeats { UI.timers[id] = nil; UI.keyToSource[key] = nil }
            t.f()
            return t.repeats && UI.timers[id] != nil ? 1 : 0
        }
        let ms = guint(max(1, min(Double(UInt32.max), (seconds * 1000).rounded())))
        let id = g_timeout_add_full(G_PRIORITY_DEFAULT, ms, cb, UnsafeMutableRawPointer(bitPattern: key), nil)
        timers[id] = (repeats, f)
        keyToSource[key] = id
        return id
    }

    static func cancel(_ id: TimerID?) {
        guard let id, timers[id] != nil else { return }
        timers[id] = nil
        keyToSource = keyToSource.filter { $0.value != id }
        g_source_remove(id)
    }
}

/// Re-runs `body` whenever an observable property it read changes (like SwiftUI's view updates).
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

// MARK: Odds and ends the shared code uses

func beep() {
    if let d = gdk_display_get_default() { gdk_display_beep(d) }
}

/// The folder the PlasmaCutCam program is in.
let exeFolder: URL = {
    let path = (try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/exe")) ?? CommandLine.arguments[0]
    return URL(fileURLWithPath: path).deletingLastPathComponent()
}()

/// A path for display and for other programs.
func nativePath(_ url: URL) -> String { url.path }

/// GDK modifier bits from a key or pointer event.
struct Mods {
    var raw: UInt32
    var shift: Bool { raw & GDK_SHIFT_MASK.rawValue != 0 }
    var ctrl: Bool { raw & GDK_CONTROL_MASK.rawValue != 0 }
    var alt: Bool { raw & GDK_ALT_MASK.rawValue != 0 }

    /// The modifiers held during the event a controller is handling.
    static func current(_ controller: OpaquePointer) -> Mods { Mods(raw: gtk_event_controller_get_current_event_state(controller).rawValue) }
}

// MARK: Building widgets

func label(_ text: String, xalign: Float = 0, wrap: Bool = false, css: [String] = []) -> W {
    let l = gtk_label_new(text)!
    gtk_label_set_xalign(l.label, xalign)
    if wrap {
        gtk_label_set_wrap(l.label, 1)
        gtk_label_set_wrap_mode(l.label, PANGO_WRAP_WORD_CHAR)
        gtk_label_set_max_width_chars(l.label, 1)   // let it wrap to the panel's width
    }
    for c in css { gtk_widget_add_css_class(l, c) }
    return l
}

func button(_ title: String, tip: String? = nil, flat: Bool = false, _ action: @escaping VoidFn) -> W {
    let b = gtk_button_new_with_label(title)!
    if let tip { gtk_widget_set_tooltip_text(b, tip) }
    if flat { gtk_widget_add_css_class(b, "flat") }
    on(rawp(b), "clicked", action)
    return b
}

func toggleButton(_ title: String, tip: String? = nil, _ action: @escaping VoidFn) -> W {
    let b = gtk_toggle_button_new_with_label(title)!
    if let tip { gtk_widget_set_tooltip_text(b, tip) }
    on(rawp(b), "clicked", action)
    return b
}

func hbox(_ spacing: Int = 6) -> W { gtk_box_new(GTK_ORIENTATION_HORIZONTAL, gint(spacing))! }
func vbox(_ spacing: Int = 6) -> W { gtk_box_new(GTK_ORIENTATION_VERTICAL, gint(spacing))! }
func append(_ box: W, _ child: W) { gtk_box_append(box.box, child) }

func setText(_ labelWidget: W?, _ s: String) {
    guard let labelWidget else { return }
    let cur = gtk_label_get_text(labelWidget.label).map { String(cString: $0) } ?? ""
    if cur != s { gtk_label_set_text(labelWidget.label, s) }
}

func setVisible(_ w: W?, _ on: Bool) {
    guard let w else { return }
    if (gtk_widget_get_visible(w) != 0) != on { gtk_widget_set_visible(w, on ? 1 : 0) }
}

func enable(_ w: W?, _ on: Bool) {
    guard let w else { return }
    if (gtk_widget_get_sensitive(w) != 0) != on { gtk_widget_set_sensitive(w, on ? 1 : 0) }
}

func setToggle(_ w: W?, _ on: Bool) {
    guard let w else { return }
    if (gtk_toggle_button_get_active(w.toggle) != 0) != on { gtk_toggle_button_set_active(w.toggle, on ? 1 : 0) }
}

func margins(_ w: W, _ m: Int) {
    gtk_widget_set_margin_start(w, gint(m)); gtk_widget_set_margin_end(w, gint(m))
    gtk_widget_set_margin_top(w, gint(m)); gtk_widget_set_margin_bottom(w, gint(m))
}

/// Application-wide style sheet.
func loadCSS(_ css: String) {
    let provider = gtk_css_provider_new()
    gtk_css_provider_load_from_string(provider, css)
    gtk_style_context_add_provider_for_display(gdk_display_get_default(), OpaquePointer(provider), guint(GTK_STYLE_PROVIDER_PRIORITY_APPLICATION))
}

/// Whether the desktop prefers a dark theme.
var prefersDark: Bool {
    guard let settings = gtk_settings_get_default() else { return false }
    let theme = (objectString(rawp(settings), "gtk-theme-name") ?? "").lowercased()
    return objectBool(rawp(settings), "gtk-application-prefer-dark-theme") || theme.hasSuffix("-dark") || theme.contains(":dark")
}

/// GNOME and others keep the dark preference in org.gnome.desktop.interface color-scheme; plain GTK 4
/// apps (without libadwaita) don't read it, so pass it on to GTK. PCC_DARK=1 / 0 overrides it.
func followDesktopColorScheme() {
    guard let settings = gtk_settings_get_default() else { return }
    var dark: Bool?
    if let v = ProcessInfo.processInfo.environment["PCC_DARK"] { dark = v == "1" }
    else if let source = g_settings_schema_source_get_default(),
            let schema = g_settings_schema_source_lookup(source, "org.gnome.desktop.interface", 1) {
        if g_settings_schema_has_key(schema, "color-scheme") != 0, let gs = g_settings_new("org.gnome.desktop.interface") {
            if let c = g_settings_get_string(gs, "color-scheme") {
                dark = String(cString: c) == "prefer-dark"
                g_free(c)
            }
            g_object_unref(rawp(gs))
        }
        g_settings_schema_unref(schema)
    }
    guard let dark else { return }
    var v = GValue()
    g_value_init(&v, pcc_type_boolean())
    g_value_set_boolean(&v, dark ? 1 : 0)
    g_object_set_property(UnsafeMutableRawPointer(settings).assumingMemoryBound(to: GObject.self), "gtk-application-prefer-dark-theme", &v)
    g_value_unset(&v)
}

/// A GObject property (g_object_get is variadic, so Swift can't call it).
func objectBool(_ obj: UnsafeMutableRawPointer, _ name: String) -> Bool {
    var v = GValue()
    g_value_init(&v, pcc_type_boolean())
    defer { g_value_unset(&v) }
    g_object_get_property(obj.assumingMemoryBound(to: GObject.self), name, &v)
    return g_value_get_boolean(&v) != 0
}

func objectString(_ obj: UnsafeMutableRawPointer, _ name: String) -> String? {
    var v = GValue()
    g_value_init(&v, pcc_type_string())
    defer { g_value_unset(&v) }
    g_object_get_property(obj.assumingMemoryBound(to: GObject.self), name, &v)
    return g_value_get_string(&v).map { String(cString: $0) }
}

// MARK: Drop-downs

/// GtkSignalListItemFactory setup / bind: (list item).
@discardableResult
func onListItem(_ factory: OpaquePointer, _ signal: String, _ f: @escaping (OpaquePointer) -> Void) -> gulong {
    let t: @convention(c) (gpointer?, OpaquePointer?, gpointer?) -> Void = { _, item, d in
        guard let item, let d else { return }
        (Unmanaged<AnyObject>.fromOpaque(d).takeUnretainedValue() as! Box<(OpaquePointer) -> Void>).f(item)
    }
    let release: @convention(c) (gpointer?, UnsafeMutablePointer<GClosure>?) -> Void = { d, _ in
        if let d { Unmanaged<AnyObject>.fromOpaque(d).release() }
    }
    return pcc_signal_connect(rawp(factory), signal, unsafeBitCast(t, to: GCallback.self),
                              Unmanaged.passRetained(Box(f) as AnyObject).toOpaque(), release)
}

/// A factory showing a GtkStringList's strings as labels; `ellipsize` lets the closed drop-down be
/// narrower than its longest choice.
func stringFactory(ellipsize: Bool) -> OpaquePointer {
    let f = gtk_signal_list_item_factory_new()!
    onListItem(f, "setup") { item in
        let l = gtk_label_new(nil)!
        gtk_label_set_xalign(l.label, 0)
        if ellipsize { gtk_label_set_ellipsize(l.label, PANGO_ELLIPSIZE_END) }
        gtk_list_item_set_child(item, l)
    }
    onListItem(f, "bind") { item in
        guard let l = gtk_list_item_get_child(item), let obj = gtk_list_item_get_item(item) else { return }
        let s = gtk_string_object_get_string(OpaquePointer(obj)).map { String(cString: $0) } ?? ""
        gtk_label_set_text(l.label, s)
        gtk_widget_set_tooltip_text(l, ellipsize ? s : nil)
    }
    return f
}

/// A drop-down that may be narrower than its longest choice.
func dropDown(_ model: OpaquePointer?) -> W {
    let dd = gtk_drop_down_new(model, nil)!
    gtk_drop_down_set_factory(opaque(dd), stringFactory(ellipsize: true))
    gtk_drop_down_set_list_factory(opaque(dd), stringFactory(ellipsize: false))
    return dd
}
