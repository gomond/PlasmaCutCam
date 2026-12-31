#!/bin/bash
# Installs PlasmaCutCam from this folder: the program, an applications-menu entry, icons and the .pcc
# file type.
#
#   ./install.sh            for you:        ~/.local/opt/plasmacutcam, commands in ~/.local/bin
#   ./install.sh --system   for every user: /opt/plasmacutcam, commands in /usr/local/bin (asks for sudo)
#
# (build_linux.sh also calls it with --stage to put the same files into the .deb.)
set -euo pipefail
SRC=$(cd "$(dirname "$0")" && pwd)
ID=io.github.gomond.PlasmaCutCam
MODE=user
SHARE=""; STAGE=""
while [ $# -gt 0 ]; do
    case "$1" in
        --system) MODE=system; shift ;;
        --stage) MODE=stage; STAGE="$2"; shift 2 ;;
        --share) SHARE="$2"; shift 2 ;;
        --from) SRC="$2"; shift 2 ;;
        *) echo "usage: ./install.sh [--system]" >&2; exit 2 ;;
    esac
done

case "$MODE" in
    user)
        APP_DIR="$HOME/.local/opt/plasmacutcam"; BIN="$HOME/.local/bin"; SHARE="${XDG_DATA_HOME:-$HOME/.local/share}" ;;
    system)
        if [ "$(id -u)" != 0 ]; then exec sudo "$0" --system; fi
        APP_DIR=/opt/plasmacutcam; BIN=/usr/local/bin; SHARE=/usr/local/share ;;
    stage)
        BIN="" ;;
esac

if [ "$MODE" != stage ]; then
    [ -x "$SRC/PlasmaCutCam" ] || { echo "Run install.sh from the PlasmaCutCam folder." >&2; exit 1; }
    echo "Installing PlasmaCutCam into $APP_DIR"
    rm -rf "$APP_DIR"
    mkdir -p "$APP_DIR" "$BIN"
    cp -r "$SRC/." "$APP_DIR/"
    ln -sf "$APP_DIR/PlasmaCutCam" "$BIN/plasmacutcam"
    ln -sf "$APP_DIR/pcc" "$BIN/pcc"
    EXEC="\"$APP_DIR/PlasmaCutCam\""
else
    EXEC=plasmacutcam
fi

# applications menu
mkdir -p "$SHARE/applications"
cat > "$SHARE/applications/$ID.desktop" <<DESKTOP
[Desktop Entry]
Type=Application
Name=PlasmaCutCam
GenericName=Plasma CAM
Comment=CAM for CNC plasma tables: nest parts, set lead-ins and post G-code
Exec=$EXEC %F
Icon=plasmacutcam
Terminal=false
Categories=Graphics;Engineering;
MimeType=application/x-plasmacutcam;image/vnd.dxf;image/x-dxf;image/svg+xml;
Keywords=CNC;plasma;CAM;G-code;DXF;nesting;MASSO;
StartupNotify=true
StartupWMClass=$ID
DESKTOP

# icons (the app, and .pcc files)
mkdir -p "$SHARE/icons/hicolor/scalable/apps" "$SHARE/icons/hicolor/scalable/mimetypes"
cp "$SRC/icons/plasmacutcam.svg" "$SHARE/icons/hicolor/scalable/apps/plasmacutcam.svg"
cp "$SRC/icons/plasmacutcam.svg" "$SHARE/icons/hicolor/scalable/mimetypes/application-x-plasmacutcam.svg"
if [ -f "$SRC/icons/plasmacutcam.png" ]; then
    mkdir -p "$SHARE/icons/hicolor/256x256/apps"
    cp "$SRC/icons/plasmacutcam.png" "$SHARE/icons/hicolor/256x256/apps/plasmacutcam.png"
fi

# the .pcc file type
mkdir -p "$SHARE/mime/packages"
cat > "$SHARE/mime/packages/plasmacutcam.xml" <<'MIME'
<?xml version="1.0" encoding="UTF-8"?>
<mime-info xmlns="http://www.freedesktop.org/standards/shared-mime-info">
  <mime-type type="application/x-plasmacutcam">
    <comment>PlasmaCutCam job</comment>
    <glob pattern="*.pcc"/>
  </mime-type>
</mime-info>
MIME

[ "$MODE" = stage ] && exit 0   # the .deb's triggers update the desktop's caches

command -v update-mime-database >/dev/null && update-mime-database "$SHARE/mime" >/dev/null 2>&1 || true
command -v update-desktop-database >/dev/null && update-desktop-database "$SHARE/applications" >/dev/null 2>&1 || true
command -v gtk-update-icon-cache >/dev/null && gtk-update-icon-cache -q -t "$SHARE/icons/hicolor" >/dev/null 2>&1 || true

echo "Done. Start PlasmaCutCam from your applications menu, or run: plasmacutcam"
if [ "$MODE" = user ] && [[ ":$PATH:" != *":$BIN:"* ]]; then
    echo "($BIN isn't on your PATH yet; it usually is after you log out and in again.)"
fi
