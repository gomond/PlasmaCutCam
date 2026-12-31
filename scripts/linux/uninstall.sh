#!/bin/bash
# Removes PlasmaCutCam installed with install.sh. Your settings, custom posts and tool library in
# ~/.local/share/PlasmaCutCam are kept.
#
#   ./uninstall.sh            what ./install.sh installed for you
#   ./uninstall.sh --system   what ./install.sh --system installed (asks for sudo)
set -euo pipefail
ID=io.github.gomond.PlasmaCutCam
if [ "${1:-}" = --system ]; then
    if [ "$(id -u)" != 0 ]; then exec sudo "$0" --system; fi
    APP_DIR=/opt/plasmacutcam; BIN=/usr/local/bin; SHARE=/usr/local/share
else
    APP_DIR="$HOME/.local/opt/plasmacutcam"; BIN="$HOME/.local/bin"; SHARE="${XDG_DATA_HOME:-$HOME/.local/share}"
fi
rm -rf "$APP_DIR"
rm -f "$BIN/plasmacutcam" "$BIN/pcc" \
      "$SHARE/applications/$ID.desktop" \
      "$SHARE/icons/hicolor/scalable/apps/plasmacutcam.svg" \
      "$SHARE/icons/hicolor/scalable/mimetypes/application-x-plasmacutcam.svg" \
      "$SHARE/icons/hicolor/256x256/apps/plasmacutcam.png" \
      "$SHARE/mime/packages/plasmacutcam.xml"
command -v update-mime-database >/dev/null && update-mime-database "$SHARE/mime" >/dev/null 2>&1 || true
command -v update-desktop-database >/dev/null && update-desktop-database "$SHARE/applications" >/dev/null 2>&1 || true
echo "PlasmaCutCam has been removed. Your settings in ~/.local/share/PlasmaCutCam are kept."
