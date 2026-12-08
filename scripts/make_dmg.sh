#!/bin/zsh
# Packages build/PlasmaCutCam.app into a drag-to-install disk image: build/PlasmaCutCam-<version>.dmg
#
#   ./scripts/make_dmg.sh              build the app, then the DMG
#   SKIP_BUILD=1 ./scripts/make_dmg.sh package the app that is already in build/
#   VERSION=1.1 ./scripts/make_dmg.sh  set the version shown in the app and the DMG name
#
# Without a certificate the app is ad-hoc signed: fine on this Mac, but other Macs show a
# Gatekeeper warning the first time (see README, "Installing"). With an Apple Developer ID:
#   DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)"   sign with the hardened runtime
#   NOTARY_PROFILE=<profile>   also notarize and staple; create the profile once with
#                              xcrun notarytool store-credentials <profile>
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
APP="$ROOT/build/PlasmaCutCam.app"

if [[ -z "${SKIP_BUILD:-}" ]]; then
  ./scripts/build_app.sh
fi
[[ -d "$APP" ]] || { echo "error: $APP not found - run scripts/build_app.sh first" >&2; exit 1; }

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
DMG="$ROOT/build/PlasmaCutCam-$VERSION.dmg"
STAGE="$ROOT/build/dmg-stage"

if [[ -n "${DEVELOPER_ID:-}" ]]; then
  echo "==> Signing with $DEVELOPER_ID"
  codesign --force --options runtime --timestamp --sign "$DEVELOPER_ID" "$APP/Contents/MacOS/pcc"
  codesign --force --options runtime --timestamp --sign "$DEVELOPER_ID" "$APP"
fi
codesign --verify --deep --strict "$APP"

echo "==> Staging"
rm -rf "$STAGE" "$DMG"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/PlasmaCutCam.app"
ln -s /Applications "$STAGE/Applications"
ditto "$ROOT/Samples" "$STAGE/Sample drawings"
cat > "$STAGE/Read me.txt" <<TXT
PlasmaCutCam $VERSION - plasma CAM for Apple Silicon Macs (macOS 14 or later)

Install: drag PlasmaCutCam onto the Applications folder.

First launch: if macOS says the app can't be checked for malicious software, open
System Settings > Privacy & Security, scroll down and click "Open Anyway" next to
PlasmaCutCam (needed once, because this build isn't notarized by Apple).

Command-line tool: the app contains pcc. To use it from Terminal:
  sudo mkdir -p /usr/local/bin
  sudo ln -sf /Applications/PlasmaCutCam.app/Contents/MacOS/pcc /usr/local/bin/pcc

"Sample drawings" has DXF/SVG files to try. Always dry-run new G-code before cutting.
TXT

echo "==> Creating $DMG"
hdiutil create -quiet -volname "PlasmaCutCam $VERSION" -srcfolder "$STAGE" -fs HFS+ -format ULFO -ov "$DMG"
rm -rf "$STAGE"

if [[ -n "${DEVELOPER_ID:-}" ]]; then
  codesign --force --timestamp --sign "$DEVELOPER_ID" "$DMG"
  if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    echo "==> Notarizing (this can take a few minutes)"
    xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$DMG"
  fi
fi

echo "Built $DMG ($(du -h "$DMG" | cut -f1))"
