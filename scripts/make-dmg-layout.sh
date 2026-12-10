#!/bin/bash
# Lays out the installer window once in Finder and saves its .DS_Store to
# resources/dmg/DS_Store. package.sh reuses it, so CI never needs Finder.
# Run after changing resources/dmg/background.png or the icon positions.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

VOLUME="WindowResizer"
WORK="$(mktemp -d)"
trap 'hdiutil detach "/Volumes/$VOLUME" -quiet 2>/dev/null || true' EXIT

mkdir -p "$WORK/stage/.background"
cp -R WindowResizer.app "$WORK/stage/"
ln -s /Applications "$WORK/stage/Applications"
cp resources/dmg/background.png "$WORK/stage/.background/background.png"

hdiutil create -volname "$VOLUME" -srcfolder "$WORK/stage" -ov -format UDRW "$WORK/layout.dmg" >/dev/null
hdiutil attach "$WORK/layout.dmg" -noautoopen -quiet

osascript <<OSA
tell application "Finder"
    tell disk "$VOLUME"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {200, 120, 860, 548}
        set opts to the icon view options of container window
        set arrangement of opts to not arranged
        set icon size of opts to 128
        set text size of opts to 13
        set background picture of opts to file ".background:background.png"
        set position of item "WindowResizer.app" of container window to {170, 215}
        set position of item "Applications" of container window to {490, 215}
        close
        open
        update without registering applications
        delay 2
        close
    end tell
end tell
OSA

sync
sleep 2
cp "/Volumes/$VOLUME/.DS_Store" resources/dmg/DS_Store
echo "Saved resources/dmg/DS_Store"
