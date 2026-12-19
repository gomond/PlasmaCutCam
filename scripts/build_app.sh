#!/bin/zsh
# Builds PlasmaCutCam.app (Apple Silicon) into ./build
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
APP="$ROOT/build/PlasmaCutCam.app"
WORK="$ROOT/build/work"

echo "==> Compiling (release, arm64)"
swift build -c release --arch arm64 --product PlasmaCutCam
swift build -c release --arch arm64 --product pcc
BIN="$(swift build -c release --arch arm64 --show-bin-path)"

echo "==> Assembling bundle"
rm -rf "$APP" "$WORK"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$WORK"
cp "$BIN/PlasmaCutCam" "$APP/Contents/MacOS/PlasmaCutCam"
cp "$BIN/pcc" "$APP/Contents/MacOS/pcc"      # command-line tool travels inside the app
cp "$BIN/pcc" "$ROOT/build/pcc"

echo "==> Help pages"
ditto "$ROOT/Help" "$APP/Contents/Resources/Help"   # shown by Help > PlasmaCutCam Help

echo "==> Splash picture"
cp "$ROOT/Resources/splash.jpg" "$APP/Contents/Resources/splash.jpg"   # splash / About window

echo "==> Icon"
swift scripts/make_icon.swift "$WORK/icon.png"
ICONSET="$WORK/AppIcon.iconset"
mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  sips -z $s $s "$WORK/icon.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) "$WORK/icon.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

VERSION="${VERSION:-1.0}"
BUILD_NUMBER="${BUILD_NUMBER:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}"
GIT_COMMIT="$(git rev-parse --short HEAD 2>/dev/null || true)"
[[ -n "$GIT_COMMIT" && -n "$(git status --porcelain --untracked-files=no 2>/dev/null)" ]] && GIT_COMMIT="$GIT_COMMIT+"
BUILD_DATE="$(date +%Y-%m-%d)"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>PlasmaCutCam</string>
  <key>CFBundleDisplayName</key><string>PlasmaCutCam</string>
  <key>CFBundleIdentifier</key><string>local.plasmacutcam.app</string>
  <key>CFBundleExecutable</key><string>PlasmaCutCam</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
  <key>PCCGitCommit</key><string>$GIT_COMMIT</string>
  <key>PCCBuildDate</key><string>$BUILD_DATE</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>PlasmaCutCam Job</string>
      <key>CFBundleTypeRole</key><string>Editor</string>
      <key>CFBundleTypeExtensions</key><array><string>pcc</string></array>
      <key>LSHandlerRank</key><string>Owner</string>
    </dict>
    <dict>
      <key>CFBundleTypeName</key><string>DXF Drawing</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>CFBundleTypeExtensions</key><array><string>dxf</string></array>
      <key>LSHandlerRank</key><string>Alternate</string>
    </dict>
    <dict>
      <key>CFBundleTypeName</key><string>SVG Drawing</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>CFBundleTypeExtensions</key><array><string>svg</string></array>
      <key>LSHandlerRank</key><string>Alternate</string>
    </dict>
    <dict>
      <key>CFBundleTypeName</key><string>SolidCraft Design</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>CFBundleTypeExtensions</key><array><string>sc</string><string>solidcraft</string></array>
      <key>LSHandlerRank</key><string>Alternate</string>
    </dict>
  </array>
</dict>
</plist>
PLIST

echo "==> Ad-hoc code signing"
codesign --force --deep --sign - "$APP"
rm -rf "$WORK"
echo "Built $APP"
echo "Command line tool: $ROOT/build/pcc"
