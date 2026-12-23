#!/bin/bash
# Builds MeiSound.app into ./build. Usage: scripts/build-app.sh [release|debug]  (default: release)
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-release}"
APP="build/MeiSound.app"
# Version lives in the VERSION file; bump it for every new version (1.0.0 → 1.0.1 → …).
VERSION="$(tr -d '[:space:]' < VERSION)"
# Build number: increases with every version (major*10000 + minor*100 + patch).
IFS=. read -r V_MAJ V_MIN V_PAT <<< "$VERSION"
BUILD=$(( V_MAJ * 10000 + V_MIN * 100 + V_PAT ))

swift build -c "$CONFIG"
BIN="$(swift build -c "$CONFIG" --show-bin-path)/MeiSound"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/MeiSound"
# Release: drop local symbols (smaller binary). Debug builds keep them.
[ "$CONFIG" = "release" ] && strip -x "$APP/Contents/MacOS/MeiSound"

# App icon: an Icon Composer document (light and dark fill, symbol layer), so macOS renders it
# in every "Icon & widget style". actool turns it into Assets.car (looked up by
# CFBundleIconName) plus AppIcon.icns for macOS before 26.
swift scripts/make-icon.swift Resources/AppIcon.icon
# Absolute paths: actool resolves relative ones against $PWD, which can differ from the real directory.
ROOT="$(pwd -P)"
xcrun actool --compile "$ROOT/$APP/Contents/Resources" --platform macosx --minimum-deployment-target 14.2 \
      --app-icon AppIcon --output-partial-info-plist "$ROOT/build/actool-partial.plist" "$ROOT/Resources/AppIcon.icon" > build/actool.log 2>&1 \
  || { echo "actool failed (see build/actool.log)"; exit 1; }
# actool's .icns only has small sizes: replace it with the light (default) rendering at every size.
ICTOOL="$(xcode-select -p)/../Applications/Icon Composer.app/Contents/Executables/ictool"
if [ -x "$ICTOOL" ]; then
  ICONSET="build/AppIcon.iconset"
  rm -rf "$ICONSET"; mkdir -p "$ICONSET"
  for s in 16 32 128 256 512; do
    for sc in 1 2; do
      suffix=""; [ "$sc" = 2 ] && suffix="@2x"
      # ictool draws the tile edge to edge; macOS icons use 824 of 1024 px, so render smaller and pad.
      px=$(( s * sc )); tile=$(( px * 824 / 1024 ))
      out="$ROOT/$ICONSET/icon_${s}x${s}${suffix}.png"
      "$ICTOOL" "$ROOT/Resources/AppIcon.icon" --export-image --output-file "$out" \
        --platform macOS --rendition Default --width "$tile" --height "$tile" --scale 1 > /dev/null
      sips -p "$px" "$px" "$out" > /dev/null
    done
  done
  iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>MeiSound</string>
  <key>CFBundleDisplayName</key><string>MeiSound</string>
  <key>CFBundleIdentifier</key><string>com.meisound.app</string>
  <key>CFBundleExecutable</key><string>MeiSound</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${BUILD}</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIconName</key><string>AppIcon</string>
  <key>NSHumanReadableCopyright</key><string>Copyright © 2026 Jacob Berelman.
All rights reserved.</string>
  <key>LSMinimumSystemVersion</key><string>14.2</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSBluetoothAlwaysUsageDescription</key><string>MeiSound connects your Bluetooth headphones and speakers when you pick them as an output.</string>
  <key>NSAudioCaptureUsageDescription</key><string>MeiSound changes the volume and output of individual apps, which needs access to their audio.</string>
  <key>NSAppleEventsUsageDescription</key><string>MeiSound sets the system sounds volume.</string>
</dict>
</plist>
PLIST

# Ad-hoc signature for local use. For distribution, sign with your Developer ID and notarize:
#   codesign --force --options runtime --sign "Developer ID Application: …" "$APP"
#   xcrun notarytool submit … && xcrun stapler staple "$APP"
codesign --force --sign - "$APP"

# Make Finder/Spotlight pick up the (new) icon instead of a cached blank one.
touch "$APP"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP" || true
echo "Built $APP"
