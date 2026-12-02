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

# App icon
ICONSET="build/AppIcon.iconset"
rm -rf "$ICONSET"
swift scripts/make-icon.swift "$ICONSET"
# Compile an asset catalog (Assets.car + AppIcon.icns). Recent macOS versions look up the
# icon by CFBundleIconName in Assets.car; the .icns covers older Finder paths.
XCASSETS="build/Assets.xcassets"
rm -rf "$XCASSETS"
mkdir -p "$XCASSETS/AppIcon.appiconset"
cp "$ICONSET"/*.png "$XCASSETS/AppIcon.appiconset/"
echo '{"info":{"version":1,"author":"xcode"}}' > "$XCASSETS/Contents.json"
{
  echo '{"images":['
  sep=""
  for s in 16 32 128 256 512; do
    for sc in 1 2; do
      suffix=""; [ "$sc" = 2 ] && suffix="@2x"
      printf '%s{"idiom":"mac","size":"%sx%s","scale":"%sx","filename":"icon_%sx%s%s.png"}' "$sep" "$s" "$s" "$sc" "$s" "$s" "$suffix"
      sep=","
    done
  done
  echo '],"info":{"version":1,"author":"xcode"}}'
} > "$XCASSETS/AppIcon.appiconset/Contents.json"
if ! xcrun actool --compile "$APP/Contents/Resources" --platform macosx --minimum-deployment-target 14.2 \
      --app-icon AppIcon --output-partial-info-plist build/actool-partial.plist "$XCASSETS" > build/actool.log 2>&1; then
  echo "actool failed (see build/actool.log); falling back to iconutil"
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
