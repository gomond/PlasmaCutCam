#!/bin/bash
# Builds PlasmaCutCam for Linux (GTK 4) into build/:
#   build/PlasmaCutCam/                                  portable folder (run ./PlasmaCutCam, or ./install.sh)
#   build/PlasmaCutCam-linux-<version>-<arch>.tar.gz     that folder, packed
#   build/plasmacutcam_<version>_<debarch>.deb           with --deb (Ubuntu 24.04+, Debian 13+)
#
#   scripts/build_linux.sh [--version 1.9] [--deb]
#
# Needs Swift 6 and the GTK 4 development files (Ubuntu/Debian: apt install libgtk-4-dev libxml2-dev
# libcurl4-openssl-dev), python3, and for the PNG icon rsvg-convert (librsvg2-bin; optional).
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD

VERSION=0.0-dev
DEB=0
while [ $# -gt 0 ]; do
    case "$1" in
        --version) VERSION="$2"; shift 2 ;;
        --deb) DEB=1; shift ;;
        *) echo "unknown option $1" >&2; exit 2 ;;
    esac
done
ARCH=$(uname -m)
OUT="$ROOT/build/PlasmaCutCam"
step() { echo "==> $*"; }

step "Build (release)"
# the programs find the Swift runtime in lib/ next to them
swift build -c release --product PlasmaCutCam -Xlinker -rpath -Xlinker '$ORIGIN/lib'
swift build -c release --product pcc -Xlinker -rpath -Xlinker '$ORIGIN/lib'
BIN=$(swift build -c release --show-bin-path)

step "Folder"
rm -rf "$OUT"
mkdir -p "$OUT/lib" "$OUT/icons"
cp "$BIN/PlasmaCutCam" "$BIN/pcc" "$OUT/"
strip "$OUT/PlasmaCutCam" "$OUT/pcc"

step "Swift runtime"
# the Swift libraries the programs use (the system's GTK, curl and libxml2 are not copied)
SWIFT_LIB=$(dirname "$(dirname "$(readlink -f "$(command -v swift)")")")/lib/swift/linux
for lib in $(ldd "$OUT/PlasmaCutCam" "$OUT/pcc" | awk -v t="$SWIFT_LIB" 'index($3, t) == 1 { print $3 }' | sort -u); do
    cp -L "$lib" "$OUT/lib/"
done
strip --strip-unneeded "$OUT"/lib/*.so
if LD_LIBRARY_PATH= ldd "$OUT/PlasmaCutCam" "$OUT/pcc" | grep -q "not found"; then
    LD_LIBRARY_PATH= ldd "$OUT/PlasmaCutCam" "$OUT/pcc" | grep "not found" >&2
    echo "A library is missing from the folder." >&2; exit 1
fi

step "Help pages"
cp -r "$ROOT/Help" "$OUT/Help"
# The pages are written for the Mac. Swap Mac keys and places for Linux ones in this copy.
python3 - "$OUT/Help" <<'PY'
import pathlib, re, sys
cmd, opt, shift, dele = "\u2318", "\u2325", "\u21e7", "\u232b"
swaps = [
    (shift + cmd + "Z", "Ctrl+Shift+Z"),
    (opt + cmd + "G", "Ctrl+G"),
    (opt + cmd + "P", "Ctrl+Alt+P"),
    (opt + cmd + "D", "Ctrl+Alt+D"),
    (cmd + "?", "F1"),
    (shift + cmd, "Ctrl+Shift+"),
    (cmd, "Ctrl+"),
    (dele, "Delete"),
    ("<kbd>Return</kbd>", "<kbd>Enter</kbd>"),
    ("Drag empty space, right-drag, or scroll with two fingers on a trackpad.", "Drag empty space, or drag with the right or middle mouse button."),
    ("Scroll wheel, pinch on a trackpad, or <kbd>Ctrl+</kbd>-scroll.", "Mouse wheel, or pinch on a touchpad."),
    ("<td>Scroll, pinch</td>", "<td>Mouse wheel, pinch</td>"),
    ("<td>Drag empty space, right-drag, two-finger scroll</td>", "<td>Drag empty space, right-drag or middle-drag</td>"),
    ("the Finder", "the file manager"),
    ("~/Library/Application Support/PlasmaCutCam/Posts/", "~/.local/share/PlasmaCutCam/Posts/"),
]
for page in pathlib.Path(sys.argv[1]).glob("*.html"):
    t = page.read_text(encoding="utf-8")
    for a, b in swaps:
        t = t.replace(a, b)
    t = re.sub(shift + r"(?=[A-Z0-9])", "Shift+", t)
    t = re.sub(opt + r"(?=[A-Z0-9])", "Alt+", t)
    t = t.replace(shift, "Shift").replace(opt, "Alt")
    t = re.sub(r"\s*Recent files are also listed when you\s+right-click PlasmaCutCam in the Dock\.", "", t)
    page.write_text(t, encoding="utf-8")
    for left in ("Finder", "Dock", cmd, "trackpad", "Library/"):
        if left in t:
            print(f"warning: {page.name} still mentions '{left}'", file=sys.stderr)
PY

step "Icon, samples and build details"
cp "$ROOT/Resources/linux/plasmacutcam.svg" "$OUT/icons/"
if command -v rsvg-convert >/dev/null; then
    rsvg-convert -w 256 -h 256 "$ROOT/Resources/linux/plasmacutcam.svg" -o "$OUT/icons/plasmacutcam.png"
fi
mkdir -p "$OUT/Samples"
find "$ROOT/Samples" -maxdepth 1 \( -name '*.dxf' -o -name '*.svg' -o -name '*.nc' -o -name '*.pcc' \) -exec cp {} "$OUT/Samples/" \;
COMMIT=$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || true)
if [ -n "$COMMIT" ] && [ -n "$(git -C "$ROOT" status --porcelain --untracked-files=no 2>/dev/null)" ]; then COMMIT="$COMMIT+"; fi
printf '{\n  "version": "%s",\n  "commit": "%s",\n  "date": "%s"\n}\n' "$VERSION" "$COMMIT" "$(date +%Y-%m-%d)" > "$OUT/build-info.json"

step "Installer and read-me"
cp "$ROOT/scripts/linux/install.sh" "$ROOT/scripts/linux/uninstall.sh" "$OUT/"
chmod +x "$OUT/install.sh" "$OUT/uninstall.sh"
cat > "$OUT/README.txt" <<EOF
PlasmaCutCam $VERSION for Linux
$(printf '=%.0s' $(seq 1 $((25 + ${#VERSION}))))

CAM for CNC plasma tables: import DXF and SVG drawings, nest parts, set lead-ins and pierce points,
simulate the cut and post G-code (MASSO DTHC, Mach3/4, LinuxCNC QtPlasmaC, GRBL, generic RS-274).

Needs a 64-bit Linux with GTK 4.10 or later: Ubuntu 24.04, Debian 13, Fedora 40, Linux Mint 22 or
newer. The Swift runtime is included in lib/.

Run it from this folder:            ./PlasmaCutCam
Install it for your user:           ./install.sh
  (adds PlasmaCutCam to the applications menu, opens .pcc jobs, and puts plasmacutcam and pcc
  in ~/.local/bin; ./install.sh --system installs for every user, with sudo)
Remove it again:                    ./uninstall.sh   (or ./uninstall.sh --system)

Help > PlasmaCutCam Help (F1) opens the user guide in your browser.

pcc is the command-line version, for scripts:
    ./pcc Samples/bracket.dxf -o bracket.nc

Settings, custom posts and the tool library are kept in ~/.local/share/PlasmaCutCam.
Always dry-run new G-code (torch off) before cutting.
EOF

step "Archive"
NAME="PlasmaCutCam-linux-$VERSION-$ARCH"
tar -C "$ROOT/build" --transform "s,^PlasmaCutCam,PlasmaCutCam-$VERSION," -czf "$ROOT/build/$NAME.tar.gz" PlasmaCutCam
echo "    build/$NAME.tar.gz"

if [ "$DEB" = 1 ]; then
    step "Debian package"
    DEBARCH=$(dpkg --print-architecture)
    DEBVER=$(echo "$VERSION" | sed 's/-dev$/~dev/')
    PKG="$ROOT/build/deb"
    rm -rf "$PKG"
    mkdir -p "$PKG/DEBIAN" "$PKG/opt/plasmacutcam" "$PKG/usr/bin"
    cp -r "$OUT/." "$PKG/opt/plasmacutcam/"
    rm "$PKG/opt/plasmacutcam/install.sh" "$PKG/opt/plasmacutcam/uninstall.sh"
    ln -s /opt/plasmacutcam/PlasmaCutCam "$PKG/usr/bin/plasmacutcam"
    ln -s /opt/plasmacutcam/pcc "$PKG/usr/bin/pcc"
    # desktop entry, icons and the .pcc file type, from the same templates install.sh uses
    "$ROOT/scripts/linux/install.sh" --stage "$PKG" --from "$OUT" --share "$PKG/usr/share"
    SIZE=$(du -sk "$PKG" | cut -f1)
    cat > "$PKG/DEBIAN/control" <<EOF
Package: plasmacutcam
Version: $DEBVER
Architecture: $DEBARCH
Maintainer: PlasmaCutCam <https://github.com/gomond/PlasmaCutCam/issues>
Installed-Size: $SIZE
Depends: libgtk-4-1 (>= 4.10), libcurl4t64 | libcurl4, libxml2
Section: graphics
Priority: optional
Homepage: https://github.com/gomond/PlasmaCutCam
Description: CAM for CNC plasma tables
 Import DXF and SVG drawings, nest parts, set lead-ins and pierce points,
 simulate the cut and post G-code for MASSO (with DTHC), Mach3/4,
 LinuxCNC QtPlasmaC, GRBL/FluidNC and generic RS-274 controllers.
EOF
    dpkg-deb --root-owner-group --build "$PKG" "$ROOT/build/plasmacutcam_${DEBVER}_${DEBARCH}.deb" >/dev/null
    echo "    build/plasmacutcam_${DEBVER}_${DEBARCH}.deb"
fi
echo "Done."
