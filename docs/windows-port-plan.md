# PlasmaCutCam for Windows — port plan

## Where things start

- **CAMCore** (import, chaining, kerf offset, toolpaths, nesting, posts, drawing editor model) is plain
  Swift. On Windows it builds with Swift 6.4.3 after one fix (the SVG importer needs `FoundationXML`),
  all 72 tests pass, and `pcc` writes the same G-code as on the Mac.
- **The Mac screens** (`Sources/PlasmaCutCam`, about 4,000 lines) use SwiftUI, AppKit, CoreGraphics and
  WebKit, so none of that code runs on Windows. Some of it is logic with no UI: the app model, undo,
  simulation timeline, drawing-editor commands, recent files and the tool library.

## Approach: native Win32 front end in Swift

The Windows app is a SwiftPM target, `PlasmaCutCamWin` (now in `Sources/Desktop`), written in Swift against the Win32 API
(`WinSDK`), linked straight to CAMCore. Options that were considered and rejected:

| Option | Why not |
|---|---|
| C# WPF/WinUI app calling CAMCore through a C ABI DLL | Two languages, every model type defined twice, and a large interop surface (the canvases call dozens of CAMCore hit-test and editing functions). |
| Rewrite CAMCore in C# | Duplicates 4,000 tested lines; the Mac and Windows versions would drift apart. |
| Web UI in WebView2 | Needs the WebView2 runtime, COM from Swift, and a JS rewrite of both canvases. |
| SwiftCrossUI / swift-win32 | Too immature for this many forms and custom canvases. |

Win32 from Swift is wordy, but it has no extra runtime, and the forms are simple enough that a small
form helper covers them.

## Pieces

1. **Shared drawing code.** `SceneRenderer` draws through a small `Canvas2D` protocol (move/line/arc,
   stroke/fill, dash, colour) and no longer through `CGContext` directly. The Mac keeps
   `draw(in: CGContext, size:)` through a CoreGraphics adapter, so the Mac app and `pcc --png` don't
   change. Windows gets a GDI+ adapter (antialiased, double-buffered). GDI+'s flat C API isn't in
   Swift's `WinSDK` module, so a tiny C target, `CGdiPlus`, declares the functions used.
2. **App model.** A port of `AppModel`, `SketchEditing` and `RecentFiles` with the AppKit parts (open
   and save panels, alerts, `Timer`, `NSSound`, bookmarks) replaced by Win32 equivalents. Background
   toolpath generation and nesting still use `Task.detached`; results come back to the UI thread through a
   posted window message. The Mac app doesn't run a Win32 message loop, so it can't use the same code.
3. **Form helper.** Each sidebar panel is a function that returns rows (header, number field with
   units, text, picker, check box, button row, list). The host makes the Win32 controls, updates them in
   place, and uses Observation's `withObservationTracking` to rebuild a panel only when something it read
   changes (the same way SwiftUI does on the Mac).
4. **Main window.** Menu bar (File with Open Recent, Edit, Part, View, Help) with Windows shortcuts
   (Ctrl for ⌘). A toolbar row, a sidebar with Parts / Operations / Tools / Job tabs, the sheet canvas,
   simulation bar, status bar and the G-code panel. Drag-and-drop of DXF/SVG/PCC files, file paths on the
   command line, per-monitor DPI awareness, and the common-controls v6 manifest.
5. **Sheet canvas.** Same behaviour as the Mac: pan (drag empty space, right or middle drag), wheel
   zoom at the cursor, select and move parts (Alt snaps to 1 mm, where the Mac uses ⌥), arrow nudge,
   R / Shift+R rotate, F fit, space play/pause, Delete, double-click a part to edit it, drag pierce points
   (Alt for a free pierce), Edit Lead-ins mode, and the right-click lead-in menu.
6. **Drawing editor.** Editor sidebar (tools, selection commands, clean-up, snaps, layer) and editor
   canvas (select, window select, move and copy, line, rectangle, circle, arc, trim, snaps, Shift
   ortho, typed coordinates).
7. **Help.** The same `Help/*.html` pages, opened in the default browser. Help menu topics and F1 work
   as before.
8. **Packaging.** `scripts/build_windows.ps1` draws the icon (`scripts/make_icon.ps1`, the Mac design
   redrawn with System.Drawing), compiles the icon and version resource with `llvm-rc` from the Swift
   toolchain (or the SDK's `rc.exe`), and passes the `.res` to the linker in a release build. It then
   copies the Swift runtime DLLs the exes import (found with `llvm-readobj`), the Help pages with Mac
   keys swapped for Ctrl/Alt/Shift, the samples and a read-me into a portable `build/PlasmaCutCam-win`
   folder, and zips it. With `-Installer` it also runs Inno Setup on `scripts/PlasmaCutCam.iss` to make
   `PlasmaCutCam-Setup-<version>.exe` (per-user or all-users install, Start menu shortcut, `.pcc`
   association, *Open with* for DXF/SVG, uninstaller).
9. **Checks.** `swift test` for CAMCore. A `PCC_SNAPSHOT` developer mode, like the Mac's, opens a file,
   drives the app and saves PNGs of the window, so the screens can be checked without clicking by hand.
   The packaged folder is also run with only System32 on PATH to prove it carries everything it needs.

## Mac differences on Windows

| Mac | Windows |
|---|---|
| ⌘ shortcuts | Ctrl. Redo is Ctrl+Y as well as Ctrl+Shift+Z; Help is F1. |
| ⌥-drag | Alt-drag |
| Help window with search (WebKit) | Help pages open in the browser; no search box yet |
| Dock recent files | Not added (could use the Windows jump list later) |
| Trackpad pinch | Wheel and Ctrl+wheel zoom; precision touchpads send wheel events |
| DMG | Zip of a portable folder (no installer: Inno Setup / WiX aren't installed here) |
| `pcc --png` | Not on Windows yet (CoreGraphics only) |

## Follow-ups (not in this pass)

- ~~Share the app logic with another front end.~~ Done for Linux: the app model, drawing-editor commands,
  recent files, sidebar panels, form rows and help moved to `Sources/Desktop/Shared`, used by both the
  Windows (`Sources/Desktop/Windows`) and Linux (`Sources/Desktop/Linux`) apps; see `docs/linux-port.md`.
  The Mac app still has its own SwiftUI copy.
- An installer (Inno Setup or MSIX) with a `.pcc` file association, and code signing.
- In-app help with search (WebView2), and `pcc --png` on Windows through the GDI+ canvas.
