# PlasmaCutCam for Linux

The Linux app is a GTK 4 front end written in Swift, built on the same engine (`CAMCore`) as the Mac
and Windows apps, and sharing the Windows app's model and sidebar panels.

## Layout

`Sources/Desktop` holds both desktop front ends. `Package.swift` defines one of two targets on it,
depending on the platform being built for, so they can share files without making them a public library:

| Folder | Built into | What it is |
|---|---|---|
| `Shared/` | Windows and Linux | `AppModel` (undo, simulation timeline, background toolpaths and nesting, lead editing), drawing-editor commands, recent files, the sidebar panels (`Panels.swift`) and their rows (`FormRows.swift`), help |
| `Windows/` | Windows (`PlasmaCutCamWin`) | Win32 windows, dialogs, GDI+ canvas, menus, splash |
| `Linux/` | Linux (`PlasmaCutCamLinux`) | GTK 4 windows, dialogs, Cairo canvas, menus, About |

The shared files call a few platform pieces by name, and each platform folder defines them:
`UI.async` / `UI.after` / `UI.cancel` (UI thread and timers), `Tracker` (re-runs a function when the
observable model properties it read change), `Dialogs` (open, save, alert, ask, reveal, clipboard),
`beep()`, `exeFolder`, `nativePath` and `MainWindow.shared?.focusCanvas()`.

## Linux pieces

- `Sources/CGtk`: a system-library target (`pkg-config gtk4`) with a few C helpers for macros Swift
  can't call (`g_signal_connect`, the GType macros).
- `Linux/Gtk/Gtk.swift`: casts between GTK's pointer types, signals with Swift closures, the UI
  queue (`g_idle_add`) and timers (`g_timeout_add`), widget helpers, the desktop's dark-style setting.
- `Linux/Gtk/Dialogs.swift`: GTK 4.10's `GtkFileDialog`, `GtkAlertDialog` and `GtkFileLauncher`. They
  answer asynchronously; the calls wait for the answer by running the main loop, so the shared model
  uses them like the Windows ones.
- `Linux/Gtk/CairoCanvas.swift`: `Canvas2D` on Cairo, with Pango for text. Callers draw in points
  with y up; the canvas flips once for Cairo.
- `Linux/Gtk/FormHost.swift`: shows a panel's `[FormRow]` with GTK widgets, keeping the widgets of
  rows with the same key so typing, focus and scrolling survive refreshes.
- `Linux/Gtk/Pointer.swift`: mouse input for the canvases (GtkGestureDrag for press / drag /
  release of any button, with double-clicks counted there, because GtkGestureClick stops reporting once
  the pointer moves), wheel, pinch and keys; the right-click menu.
- `Linux/Views`: the main window (menu bar from `GMenu` with window actions and accelerators,
  toolbar, sidebar tabs, banner, simulation and status bars, G-code panel, paned layout, file drops),
  the sheet canvas and the drawing-editor canvas (ports of the Windows ones), About.

## Packaging

`scripts/build_linux.sh` builds release binaries that find the Swift runtime in `lib/` next to them
(`-rpath $ORIGIN/lib`), copies only the Swift libraries they use, the Help pages (with Mac keys
changed to Ctrl / Alt), samples, icon and `build-info.json`, and packs the folder. `--deb` also makes a
Debian package (`/opt/plasmacutcam`, `/usr/bin/plasmacutcam`, menu entry, icons, `.pcc` type) using the
templates in `scripts/linux/install.sh`. GTK, curl and libxml2 come from the system.

The package needs GTK 4.10+ and glibc 2.39+ (it is built on Ubuntu 24.04): Ubuntu 24.04, Debian 13,
Fedora 40, Linux Mint 22 and newer. Ubuntu 22.04 has GTK 4.6, too old for the file dialogs used.

## Checking it without a desktop

The app runs under Xvfb (`GDK_BACKEND=x11 GSK_RENDERER=cairo`), driven with `xdotool` and captured with
ImageMagick's `import`; `PCC_DARK=1` or `0` forces the dark or light style.

## Not on Linux yet

- Send to MASSO (Mac only so far; MASSO Link 3 also runs on Linux, and `CAMCore` already has the client).
- A splash screen at start-up (About shows the version and build details).
- In-app help with search: Help opens the pages in the browser, as on Windows.
- AppImage / Flatpak packages; ARM64 builds.
