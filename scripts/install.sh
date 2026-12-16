#!/bin/bash
# Installs build/MeiSound.app into /Applications and starts it from there.
# Usage: scripts/install.sh   (run after scripts/build-app.sh)
set -euo pipefail
cd "$(dirname "$0")/.."
APP="build/MeiSound.app"
DEST="/Applications/MeiSound.app"
[ -d "$APP" ] || { echo "No $APP; run scripts/build-app.sh first"; exit 1; }
osascript -e 'quit app id "com.meisound.app"' 2>/dev/null || true
for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x MeiSound >/dev/null || break; sleep 0.5; done
rm -rf "$DEST"
ditto "$APP" "$DEST"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST" || true
open "$DEST"
echo "Installed and started $DEST ($(defaults read "$PWD/$APP/Contents/Info.plist" CFBundleShortVersionString))"
