import CGtk
import Foundation

/// File dialogs, message boxes, the clipboard and the desktop (GTK 4.10+). GTK's dialogs answer
/// asynchronously; these wait for the answer by running the main loop, so the shared app model can
/// use them like the Windows ones.
enum Dialogs {
    /// The main window, as parent of the dialogs.
    static var owner: UnsafeMutablePointer<GtkWindow>?
    /// What the system's file browser is called, for messages.
    static let fileManagerName = "the file manager"

    /// Runs the main loop until `done` (a dialog has answered).
    private static func wait(_ done: () -> Bool) {
        while !done() { g_main_context_iteration(nil, 1) }
    }

    /// `filters`: (description, "*.dxf;*.svg") pairs, as on Windows.
    private static func filterList(_ filters: [(String, String)]) -> OpaquePointer? {
        let store = g_list_store_new(pcc_type_file_filter())
        for (name, patterns) in filters {
            let f = gtk_file_filter_new()
            gtk_file_filter_set_name(f, name)
            for p in patterns.split(separator: ";") {
                let pat = p.trimmingCharacters(in: .whitespaces)
                if pat == "*.*" || pat == "*" { gtk_file_filter_add_pattern(f, "*") }
                else if pat.hasPrefix("*.") { gtk_file_filter_add_suffix(f, String(pat.dropFirst(2))) }   // any letter case
                else { gtk_file_filter_add_pattern(f, pat) }
            }
            g_list_store_append(store, rawp(f!))
            g_object_unref(rawp(f!))
        }
        return store
    }

    private static func dialog(_ title: String, _ filters: [(String, String)]) -> OpaquePointer {
        let d = gtk_file_dialog_new()!
        gtk_file_dialog_set_title(d, title)
        gtk_file_dialog_set_modal(d, 1)
        if let store = filterList(filters) {
            gtk_file_dialog_set_filters(d, store)
            g_object_unref(rawp(store))
        }
        return d
    }

    private static func path(_ file: OpaquePointer?) -> URL? {
        guard let file, let p = g_file_get_path(file) else { return nil }
        defer { g_free(p) }
        return URL(fileURLWithPath: String(cString: p))
    }

    static func openFiles(title: String, filters: [(String, String)], multiple: Bool) -> [URL] {
        let d = dialog(title, filters)
        defer { g_object_unref(rawp(d)) }
        var result: [URL]?
        let (cb, data) = asyncCallback { _, res in
            var err: UnsafeMutablePointer<GError>?
            if multiple {
                if let list = gtk_file_dialog_open_multiple_finish(d, res, &err) {
                    var urls: [URL] = []
                    for i in 0..<g_list_model_get_n_items(list) {
                        if let item = g_list_model_get_item(list, i) {
                            if let u = path(OpaquePointer(item)) { urls.append(u) }
                            g_object_unref(item)
                        }
                    }
                    g_object_unref(rawp(list))
                    result = urls
                } else { result = [] }
            } else {
                let file = gtk_file_dialog_open_finish(d, res, &err)
                result = path(file).map { [$0] } ?? []
                if let file { g_object_unref(rawp(file)) }
            }
            if let err { g_error_free(err) }
        }
        if multiple { gtk_file_dialog_open_multiple(d, owner, nil, cb, data) } else { gtk_file_dialog_open(d, owner, nil, cb, data) }
        wait { result != nil }
        return result ?? []
    }

    /// GTK's save dialog asks before replacing a file itself.
    static func saveFile(title: String, name: String, filters: [(String, String)], defaultExt: String, overwritePrompt: Bool = true) -> URL? {
        let d = dialog(title, filters)
        defer { g_object_unref(rawp(d)) }
        gtk_file_dialog_set_initial_name(d, name)
        var answered = false
        var url: URL?
        let (cb, data) = asyncCallback { _, res in
            var err: UnsafeMutablePointer<GError>?
            let file = gtk_file_dialog_save_finish(d, res, &err)
            url = path(file)
            if let file { g_object_unref(rawp(file)) }
            if let err { g_error_free(err) }
            answered = true
        }
        gtk_file_dialog_save(d, owner, nil, cb, data)
        wait { answered }
        return url
    }

    enum Answer { case yes, no, cancel }

    /// Shows a message with buttons; returns the index of the one chosen (-1: closed).
    @discardableResult
    private static func choose(_ message: String, detail: String?, buttons: [String], cancel: Int, defaultButton: Int) -> Int {
        let d = OpaquePointer(g_object_new_with_properties(gtk_alert_dialog_get_type(), 0, nil, nil))!
        defer { g_object_unref(rawp(d)) }
        gtk_alert_dialog_set_message(d, message)
        if let detail, !detail.isEmpty { gtk_alert_dialog_set_detail(d, detail) }
        gtk_alert_dialog_set_modal(d, 1)
        // a NULL-terminated array of C strings
        let cStrings = buttons.map { strdup($0) }
        defer { cStrings.forEach { free($0) } }
        var arr: [UnsafePointer<CChar>?] = cStrings.map { UnsafePointer($0) }
        arr.append(nil)
        arr.withUnsafeBufferPointer { gtk_alert_dialog_set_buttons(d, $0.baseAddress) }
        gtk_alert_dialog_set_cancel_button(d, gint(cancel))
        gtk_alert_dialog_set_default_button(d, gint(defaultButton))
        var answer: Int?
        let (cb, data) = asyncCallback { _, res in
            var err: UnsafeMutablePointer<GError>?
            answer = Int(gtk_alert_dialog_choose_finish(d, res, &err))
            if let err { g_error_free(err) }
        }
        gtk_alert_dialog_choose(d, owner, nil, cb, data)
        wait { answer != nil }
        return answer ?? -1
    }

    static func alert(_ title: String, _ text: String, warning: Bool = true) {
        choose(title, detail: text, buttons: ["OK"], cancel: 0, defaultButton: 0)
    }

    static func ask(_ text: String, cancel: Bool = true) -> Answer {
        let isSave = text.hasPrefix("Do you want to save")
        let buttons = isSave ? ["Save", "Don\u{2019}t Save", "Cancel"] : (cancel ? ["Yes", "No", "Cancel"] : ["Yes", "No"])
        let i = choose(text, detail: isSave ? "Your changes will be lost if you don\u{2019}t save them." : nil,
                       buttons: buttons, cancel: cancel ? 2 : 1, defaultButton: 0)
        switch i {
        case 0: return .yes
        case 1: return .no
        default: return cancel ? .cancel : .no
        }
    }

    static func copyToClipboard(_ s: String) {
        guard let display = gdk_display_get_default() else { return }
        gdk_clipboard_set_text(gdk_display_get_clipboard(display), s)
    }

    /// Opens a file or folder with the desktop's default program (Help pages in the browser).
    static func open(_ target: String) {
        let file = g_file_new_for_path(target)!
        let launcher = gtk_file_launcher_new(file)!
        gtk_file_launcher_launch(launcher, owner, nil, nil, nil)
        g_object_unref(rawp(launcher))
        g_object_unref(rawp(file))
    }

    /// Shows a file in the file manager.
    static func reveal(_ url: URL) {
        let file = g_file_new_for_path(url.path)!
        let launcher = gtk_file_launcher_new(file)!
        gtk_file_launcher_open_containing_folder(launcher, owner, nil, nil, nil)
        g_object_unref(rawp(launcher))
        g_object_unref(rawp(file))
    }
}
