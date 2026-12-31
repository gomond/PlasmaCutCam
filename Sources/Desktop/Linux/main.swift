import CGtk
import Foundation
import CAMCore

// PlasmaCutCam for Linux: a GTK 4 front end on CAMCore, sharing the app model and sidebar panels with
// the Windows version (Sources/Desktop/Shared).

setlocale(LC_NUMERIC, "C")   // numbers in G-code and fields always use a full stop

let style = """
.pcc-header { font-weight: bold; margin-top: 6px; }
.pcc-caption { font-size: smaller; opacity: 0.7; }
.pcc-small { font-size: smaller; }
.pcc-warning { color: #c46200; }
.pcc-success { color: #107c10; }
.pcc-snap { color: #c46200; }
.pcc-typed { color: #005ab4; }
.pcc-status { padding: 2px 8px; min-height: 22px; border-top: 1px solid alpha(currentColor, 0.15); }
.pcc-status button { min-height: 0; padding: 0 6px; }
.pcc-grid button { padding-left: 4px; padding-right: 4px; }
.pcc-banner { padding: 8px 12px; background-color: alpha(#f2b600, 0.18); border-bottom: 1px solid alpha(currentColor, 0.15); }
"""

var mainWindow: MainWindow?
var model: AppModel?

// The desktop matches windows to PlasmaCutCam's menu entry and icon by this name (Wayland app id, X11 WM_CLASS).
g_set_prgname("io.github.gomond.PlasmaCutCam")
let app = gtk_application_new("io.github.gomond.PlasmaCutCam", G_APPLICATION_NON_UNIQUE)!
on(rawp(app), "activate") {
    guard mainWindow == nil else { mainWindow?.show(); return }
    followDesktopColorScheme()
    loadCSS(style)
    // the icon from the package (share/icons) when installed; the repository's Resources in development
    if let theme = gtk_icon_theme_get_for_display(gdk_display_get_default()) {
        for dir in [exeFolder.appendingPathComponent("../share/icons").standardized.path,
                    exeFolder.appendingPathComponent("icons").path] {
            gtk_icon_theme_add_search_path(theme, dir)
        }
    }
    let m = AppModel()
    model = m
    let w = MainWindow(model: m, app: app)
    mainWindow = w
    w.show()
    // Files given on the command line (Open With, file association): jobs open, drawings are imported.
    for arg in CommandLine.arguments.dropFirst() where !arg.hasPrefix("-") {
        let url = URL(fileURLWithPath: arg)
        UI.async { m.openAsked(url: url) }
    }
}
// GLib doesn't see the arguments: files are opened above, and an unknown option would stop the app.
let status = g_application_run(UnsafeMutablePointer<GApplication>(OpaquePointer(app)), 0, nil)
g_object_unref(rawp(app))
exit(status)
