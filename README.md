# PlasmaCutCam

A CAM program for CNC plasma tables, native on macOS (Apple Silicon), Windows and Linux, covering the
whole job from drawing to G-code: import a drawing → assign operations and tools → nest → simulate → post G-code.
All three share the same drawing, toolpath, nesting and G-code engine (`Sources/CAMCore`); Windows and
Linux also share their app model and sidebar panels (`Sources/Desktop/Shared`).

## Build & run

Requires macOS 14+ and Xcode (or the Xcode command line tools).

```bash
./scripts/build_app.sh          # builds build/PlasmaCutCam.app and build/pcc
open build/PlasmaCutCam.app
```

Development: `swift build`, `swift test`, `swift run PlasmaCutCam`.

## Installing (DMG)

```bash
./scripts/make_dmg.sh           # builds the app, then build/PlasmaCutCam-1.0.dmg
```

The disk image holds the app, an Applications shortcut to drag it onto, the sample drawings and
a short read-me. The `pcc` command-line tool is inside the app; to use it from Terminal:

```bash
sudo mkdir -p /usr/local/bin && sudo ln -sf /Applications/PlasmaCutCam.app/Contents/MacOS/pcc /usr/local/bin/pcc
```

`VERSION=1.1 ./scripts/make_dmg.sh` sets the version, and `SKIP_BUILD=1` packages the app that's
already built.

**Gatekeeper.** Without an Apple Developer ID the app is ad-hoc signed and not notarized. It runs
normally on the Mac that built it. On another Mac, the first launch of a downloaded copy is
blocked ("Apple could not verify…"): open **System Settings → Privacy & Security**, scroll down
and click **Open Anyway** next to PlasmaCutCam. That's needed once. With a paid Apple Developer
account the script can sign and notarize so there is no warning:

```bash
DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)" NOTARY_PROFILE=myprofile ./scripts/make_dmg.sh
```

(Create the notary profile once with `xcrun notarytool store-credentials myprofile`.)

## Windows

Requires Windows 10 or 11 (64-bit), the [Swift toolchain for Windows](https://www.swift.org/install/windows/)
(6.x) with the Visual Studio C++ build tools it needs.

```powershell
powershell -ExecutionPolicy Bypass -File scripts\build_windows.ps1    # build\PlasmaCutCam-win + build\PlasmaCutCam-win-1.0.zip
build\PlasmaCutCam-win\PlasmaCutCam.exe
```

The folder (and the zip) holds `PlasmaCutCam.exe`, `pcc.exe`, the Swift runtime DLLs they need, the
Help pages (with Ctrl/Alt/Shift in place of the Mac keys), the sample drawings and a read-me. Copy the
folder anywhere and run it; nothing needs installing. `-Version 1.1` sets the version, `-NoZip` skips
the zip. The exe is not code-signed, so SmartScreen may warn on the first run of a downloaded copy
(*More info → Run anyway*).

`-Installer` also builds `build\PlasmaCutCam-Setup-1.0.exe` with [Inno Setup 6](https://jrsoftware.org/isinfo.php)
(`winget install JRSoftware.InnoSetup`; the script is `scripts/PlasmaCutCam.iss`). The installer
installs just for the current user by default (no admin needed, into `%LOCALAPPDATA%\Programs`) or
for all users (Program Files). It adds a Start menu shortcut (a desktop one is optional), opens `.pcc`
jobs with PlasmaCutCam, lists it under *Open with* for DXF and SVG files, and adds an uninstaller in
*Settings → Apps*. Uninstalling leaves your settings in `%LOCALAPPDATA%\PlasmaCutCam`. The setup
program is not signed either, so SmartScreen warns the same way.

Development: `swift build`, `swift test`, `swift run PlasmaCutCam` work as on the Mac.

The Windows screens are a native Win32 app written in Swift (`Sources/Desktop/Windows`), drawn with
GDI+. It has the same tabs, toolbar, canvas, drawing editor, lead editing, nesting, simulation and
G-code panel as the Mac app. Differences: shortcuts use Ctrl instead of ⌘ (Ctrl+Y redoes, Ctrl+G shows
the G-code, Ctrl+Alt+P plays the simulation, F1 opens Help), Help opens in your web browser, and
settings, recent files and custom posts live in `%LOCALAPPDATA%\PlasmaCutCam`. On Windows the G-code
panel is plain text without colours or line numbers, and it doesn't open by itself after posting.
`docs/windows-port-plan.md` describes how the port is put together.

## Linux

Needs a 64-bit Linux with GTK 4.10 or later: Ubuntu 24.04, Debian 13, Fedora 40, Linux Mint 22 or newer.
To build, install Swift 6 ([swift.org](https://www.swift.org/install/linux/)) and the GTK 4 development
files, then run the build script:

```bash
sudo apt install libgtk-4-dev libxml2-dev libcurl4-openssl-dev librsvg2-bin   # Ubuntu / Debian
scripts/build_linux.sh --version 1.9 --deb
```

It makes:

- `build/PlasmaCutCam/`: a portable folder with the Swift runtime in `lib/`. Run `./PlasmaCutCam`, or
  `./install.sh` to add it to the applications menu, open `.pcc` jobs with it and put `plasmacutcam`
  and `pcc` in `~/.local/bin` (`./install.sh --system` installs for every user; `./uninstall.sh` removes it).
- `build/PlasmaCutCam-linux-<version>-x86_64.tar.gz`: that folder, packed.
- `build/plasmacutcam_<version>_amd64.deb` (with `--deb`): installs into `/opt/plasmacutcam` with a menu entry.

GitHub Actions (`.github/workflows/linux.yml`) builds and tests it on every push to `main` and every pull
request, and attaches the `.tar.gz` and `.deb` to the release when a version tag is pushed.

Development: `swift build`, `swift test`, `swift run PlasmaCutCam`.

The Linux screens are a GTK 4 app written in Swift (`Sources/Desktop/Linux`), drawn with Cairo. They
match the Windows app: the same menus, toolbar, tabs, canvas, drawing editor, lead editing, nesting,
simulation and G-code panel, with Ctrl shortcuts (Ctrl+Shift+Z or Ctrl+Y redoes, F1 opens Help in your
browser). The app follows the desktop's light or dark style. Settings, recent files, the tool library
and custom posts live in `~/.local/share/PlasmaCutCam`. `docs/linux-port.md` describes how it is put together.

## Features

| Area | What it does |
|---|---|
| Import | DXF (ASCII: LINE, ARC, CIRCLE, LWPOLYLINE/POLYLINE with bulges, ELLIPSE, SPLINE, INSERT/blocks, OCS mirroring, `$INSUNITS`) and SVG (paths incl. curves/arcs, rect, circle, ellipse, polygon, groups, transforms, Inkscape layers). Loose segments are chained into contours (0.05 mm gap tolerance). SolidCraft designs (`.sc`): each body becomes a part, via SolidCraft's `solidcraft-cli` (SolidCraft must be installed): sheet metal as its flat pattern, other plates as their largest flat face; bodies that are not plates are skipped. Drop files onto the sheet to import. |
| Drawing editor | Clean up and change a part's drawing without leaving the app: select (click, window, whole contour), delete, move, copy, rotate, mirror, scale, change layer; draw lines, rectangles, circles and arcs with snaps and typed coordinates; trim, join gaps, delete stray bits. Every copy on the sheet updates as you edit, with undo. |
| Built-in help | **Help ▸ PlasmaCutCam Help** (⌘? on the Mac, F1 on Windows) opens a user guide (in the app with a topic list and search on the Mac, in your web browser on Windows); the Help menu also jumps straight to common topics. The pages are plain HTML in `Help/`, copied into the app by `scripts/build_app.sh` and `scripts/build_windows.ps1`. |
| Units | Work in mm or inches. Per-part unit override (treat a unitless DXF as inches) and scale factor. |
| Parts | Multiple parts per job, quantities, copies, drag to move (⌥ snaps to 1 mm), arrow-key nudge, rotate (R / ⇧R or any angle), mirror, duplicate, delete. |
| Nesting | **True-shape nesting**: parts interlock by their real outline, small parts drop into the holes of bigger ones (and are cut before the part around them), rotation in 180°/90°/45°/15° steps, pack-left or pack-down gravity, part spacing, sheet margin, runs in the background with progress and Cancel. Rectangular (bounding-box) nesting is still available. |
| Operations | **Plasma cut** (kerf compensation: auto outside/inside, outside, inside, on-line, extra allowance), **Mark/etch** (on-line, marker tool), **Center punch** (spots hole centres up to a diameter). Operations run in list order and can be limited to layers and/or parts. Layers named *etch/mark/scribe/engrave* automatically get a marking operation; layers claimed by an operation are skipped by "all layers" operations. |
| Toolpaths | Arc-preserving kerf offset (true G2/G3 output), cut direction (standard: outer CW / holes CCW, or reversed), lead-in (line/arc, angle/sweep), lead-out, overcut, start point (longest edge / nearest / sharpest corner), **movable lead-ins and pierce points** per contour, automatic lead shrinking in small holes, small-hole speed reduction, inside-out cut order (holes before the part, nested parts handled), nearest-neighbour ordering. |
| Tools | Tool library / cut chart: kerf, feed, pierce height, pierce delay, cut height, THC flag, amps, pressure, notes. Save as default library for new jobs. |
| Simulation | Animated playback with torch position, completed cuts highlighted, scrub slider, speed 1×–100×. |
| Estimates | Pierce count, cut length, rapid length, run time. Warnings for open contours, features too small for the kerf, parts off the sheet. |
| Posts | **MASSO with MASSO DTHC (default)**, Mach3/Mach4 THC (G31 touch-off), generic RS-274 fixed Z, LinuxCNC QtPlasmaC, GRBL/FluidNC (no Z). Editable JSON templates. |
| Files | Jobs saved as `.pcc` (JSON). Undo/redo. |
| Dimensions | *View ▸ Show Dimensions* (⌥⌘D) overlays each part's overall width and height, hole diameters and cut-out sizes to check a drawing before cutting. View only: never saved, cut or posted. `pcc --png out.png --dims` draws them in the preview. |
| CLI | `build/pcc drawing.dxf --qty 10 --post qtplasmac -o out.ngc --png preview.png`; several drawings with their own quantities: `build/pcc ring.dxf=4 washer.dxf=30 --sheet 1220x800 --rotate 45 -o job.nc` (run `build/pcc` alone for all options) |

## Using it

1. **Parts** tab → *Import Drawing…* (⌘I). Check the size; change *Drawing units* if it came in at the wrong scale. Set quantities and press **Nest** (⌘K), or drag parts by hand.
2. **Tools** tab → enter your cut chart values (the defaults are only examples — use your torch maker's chart).
3. **Operations** tab → the default *Cut parts* operation cuts everything. Add marking / center-punch operations as needed and restrict them to layers.
4. **Job** tab → sheet size, material, units, post processor, safe Z, touch-off settings.
5. Press ▶ to simulate, then **Post G-code** (⌘E).

Canvas: drag empty space or right-drag to pan, scroll wheel / pinch / ⌘-scroll to zoom, double-click or F to fit, space to play/pause.
Opening a job or importing a drawing zooms to its parts; Zoom to Fit (⌘0, F or double-click) shows the whole sheet.

**File ▸ Open Recent** lists the last 10 jobs you opened or saved and the last 10 drawings you
imported. Choosing a job opens it (offering to save unsaved changes first); choosing a drawing
imports it into the current job. Files that were moved or renamed are still found; deleted ones drop
off the list. Recent files also appear when you right-click PlasmaCutCam in the Dock.

### Editing a drawing

To clean up or change a part's drawing, **double-click the part on the sheet**, or use *Edit Drawing*
(Parts tab, toolbar, or ⇧⌘E). The part opens on its own at its true size; **Done** (or ⇧⌘E again)
takes you back to the sheet. Every change shows straight away on every copy of the part, and ⌘Z
undoes it. Parts don't move on the sheet when the drawing grows or shrinks.

| Tool | Key | How |
|---|---|---|
| Select | V | Click a line, ⇧-click to add, double-click for the whole contour. Drag a window: left to right picks what is fully inside, right to left also picks what it touches. Drag the selection to move it, ⌥-drag to copy, arrow keys nudge 1 mm (⇧ 10 mm), ⌫ deletes, ⌘A selects all. |
| Line | L | Click point after point; each line is saved as you go. Return, Esc, right-click or double-click ends the chain. |
| Rectangle | R | Click two opposite corners. |
| Circle | C | Click the centre, then a point on the circle (or type the radius). |
| Arc | A | Click the start, a point the arc passes through, then the end. |
| Trim | T | Click the piece of a line or arc to cut away, up to the nearest crossings. A line nothing crosses is removed whole. |

- **Snapping:** the cursor snaps to end points (□), mid points (△), centres (○), intersections (×)
  and the grid; turn each on or off in the sidebar. Hold ⇧ to stay level, upright or at 45°.
- **Typing coordinates:** while drawing, type `x,y` for an exact point, `@dx,dy` for a point relative
  to the last one, or a single number for a length along the cursor's direction (a radius for a
  circle), then press Return. Values are in the job's units.
- **Selection** (sidebar): change layer, move or copy by an exact distance, rotate by an angle about the
  selection's centre, scale, mirror left–right or up–down.
- **Clean up** (sidebar): *Join gaps up to* bridges ends that almost meet; with lines selected it becomes
  *Join Selected* and only joins those. The result (or why nothing could be joined, and how far the
  nearest gap is) shows under the button. It also connects a line that
  stops on a circle, arc or line partway along it (or just short of it), as in many manufacturers'
  drawings, by splitting that circle, arc or line where the line meets it; you can then click each
  piece on its own and delete the ones you don't want to cut. Join works within each layer.
  *Delete pieces under* removes stray bits smaller than the size given. Ends that don't meet anything
  show as red dots, and the sidebar counts them.
- Pan with right-drag, middle-drag or two-finger scroll; zoom with the scroll wheel or pinch; F or ⌘0 fits.

Lead-in edits stay on contours you didn't change.

### Moving lead-ins and pierce points

- **Drag a pierce point** (red dot) to slide the lead-in around its contour. This works at any time.
- **⌥-drag a pierce point** to put it anywhere, for example in a scrap area. The lead-in becomes a
  straight line from there to the contour.
- **Right-click a pierce point** to choose which side the contour is cut from:
  - *Cut as Hole — Lead-in Inside*: the kerf and lead-in go inside the contour.
  - *Cut as Outline — Lead-in Outside*: they go outside.
  - *Choose Side Automatically*: undoes either choice.

  The same menu resets that lead-in, or every lead-in on the part.
- **Edit Leads** mode (toolbar, L or ⌘L) also lets you click anywhere on a contour to start its cut
  there. Parts can't be dragged while it is on. Press Esc or *Done* to leave it.

Moved lead-ins have a ring around the pierce point. The edits belong to the part, so every copy
uses them, and they stay in place when parts are nested or rotated. A plain drag or click puts the
operation's normal lead-in at the new spot; only ⌥-drag keeps a free pierce point. You get a warning
when a free pierce point is on the part side of the cut (red ring), when its lead-in crosses the
part, or when a pierce point is off the sheet. *Lead-in edits → Reset* in the Parts tab clears a
part's edits.

Holes are found automatically: a closed contour inside another closed contour is a hole and is cut
from the inside, so its lead-in is in the scrap. On import, lines or arcs drawn twice and repeated
identical shapes are removed, so outlines close properly. Jobs saved by earlier versions are
repaired when opened.

## MASSO + MASSO DTHC

The default post follows MASSO's *Plasma POST Processor Requirements* (MASSO software V5 or later):

```
G21 / G17 / G90 / G80 / G94
T112 M6                                   plasma mode (tool must stay 112)
G200 F200 P3.8 D400 C1.5 V0 A0 O0 S0      written again whenever the tool changes
G0 X.. Y..                                rapid to pierce point at safe Z
M3                                        MASSO touches off, pierces, waits D ms, drops to C
M667 F600                                 THC on (left out for small holes if enabled)
G1/G2/G3 ...                              no Z words while cutting
M666                                      THC off
M5
G0 Z15
```

Where the G200 values come from:

| G200 | Source in PlasmaCutCam |
|---|---|
| F touch-off feed | Job → MASSO plasma → Touch-off feed |
| P pierce height, C cut height | the tool |
| D pierce delay | the tool's pierce delay, converted to milliseconds |
| V arc voltage | the tool's arc voltage (0 = MASSO auto voltage) |
| O probe input | Job → MASSO plasma → Probe input (O0 touch switch, O1 ohmic) |
| S stop after pierce | S1 when the sheet thickness is at least Job → *Pause after pierce from* (0 = never) |
| A anti-dive | always A0 (MASSO lists it as not yet implemented) |

`M667 F` uses Job → Torch height control → THC Z feed. Marking and punch tools run without THC.
Set the torch touch offset and the DTHC voltage divider in MASSO itself. MASSO V4 plasma software
is not supported by this post.

## Customising post processors

*Job → Customise post…* writes a copy of the selected post to
`~/Library/Application Support/PlasmaCutCam/Posts/<id>-custom.json` (Windows:
`%LOCALAPPDATA%\PlasmaCutCam\Posts\<id>-custom.json`) and shows it in Finder or File Explorer.
Edit it, then press *Reload posts*. Any `*.json` post in that folder is loaded at startup.

Each template is a list of lines. A line starting with `#` becomes a comment; lines that expand
to nothing are dropped. Sections: `header`, `footer`, `toolChange`, `rapid`, `linear`, `arcCW`,
`arcCCW`, `cutStart`, `cutEnd`, `markStart`, `markEnd`, `punch`, `smallHoleStart`, `smallHoleEnd`.
Options: `useArcs`, `lineNumbers`, `decimalsMM`, `decimalsInch`, `commentStart`, `commentEnd`, `fileExtension`.

Variables (lengths/feeds already converted to the job units):

| Variable | Meaning |
|---|---|
| `{x} {y}` | target position; `{i} {j}` arc centre offset (incremental) |
| `{F}` | ` F<feed>` only when the feed changes, `{feed}` always the feed |
| `{units}` | `G21` or `G20` |
| `{safeZ} {pierceHeight} {cutHeight} {plungeFeed}` | heights / plunge feed |
| `{pierceDelay}` seconds, `{pierceDelayMs}` milliseconds | |
| `{probeDepth} {probeFeed} {switchOffset}` | touch-off |
| `{toolNumber} {toolName} {kerf} {amps}` | tool info |
| `{smallHolePct}` | feed percentage used for small holes |
| `{program} {date} {material} {thickness} {cutCount} {cutLength} {time} {returnHome} {blend}` | job info |

**Always dry-run new G-code** (torch off, or air only) before cutting. Check the dwell (`G4 P`)
units and touch-off sequence for your controller.

## How true-shape nesting works

Each part is rasterised onto a fine grid (about 0.5–1.5 mm per cell, chosen from the sheet
size and spacing, or set with *Accuracy*). The raster is conservative: a cell is marked whenever
any material touches it, so parts can never come closer than the spacing, only up to about one
grid cell further apart. Parts are placed largest first at the first free spot in the gravity
direction, trying every allowed rotation; between rotations it prefers the narrowest result, then
the lowest centre of mass. Holes stay free, so smaller parts fill them. Holes are taken only
from layers that a plasma-cut operation cuts through, so an etched circle is not a hole.
If an open contour lies outside a part's outer boundary (a broken outline), that part is nested
as its bounding box.

## Not included yet

Multiple sheets, nesting around existing sheet offcuts, text/font tools, fillets and offsets in the drawing editor, Lua scripting posts, tabs/bridges,
plate alignment, rotary tube cutting, binary DXF, and per-contour lead settings (length, type).

## Project layout

```
Sources/CAMCore        geometry (offset, chaining), DXF/SVG/SolidCraft import, model, toolpaths, nesting, posts, renderer
Sources/PlasmaCutCam   SwiftUI/AppKit Mac app
Sources/Desktop/Shared   app model, sidebar panels and help for the Windows and Linux apps
Sources/Desktop/Windows  Win32 Windows app (Swift + WinSDK, drawn with GDI+)
Sources/Desktop/Linux    GTK 4 Linux app (Swift, drawn with Cairo)
Sources/CGdiPlus       C declarations for the GDI+ flat API, used by the Windows app
Sources/CGtk           GTK 4 module map and C helpers, used by the Linux app
Sources/pcc            command-line front end
Tests/CAMCoreTests     unit tests
scripts/               build_app.sh, make_dmg.sh, make_icon.swift (Mac); build_windows.ps1, make_icon.ps1, PlasmaCutCam.iss (Windows);
                       build_linux.sh, linux/install.sh, linux/uninstall.sh (Linux); make_samples.py
Resources/linux/       the app icon as SVG, for Linux
Samples/               test drawings
```
