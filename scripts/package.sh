#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

APP_DIR="${APP_DIR:-$ROOT_DIR/WindowResizer.app}"
DMG_PATH="${DMG_PATH:-$ROOT_DIR/build/WindowResizer.dmg}"

if [[ ! -d "$APP_DIR" ]]; then
    echo "App bundle not found at $APP_DIR; run 'make build' first." >&2
    exit 1
fi

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

cp -R "$APP_DIR" "$STAGE/WindowResizer.app"
ln -s /Applications "$STAGE/Applications"
mkdir "$STAGE/.background"
cp resources/dmg/background.png "$STAGE/.background/background.png"
cp resources/dmg/DS_Store "$STAGE/.DS_Store"

mkdir -p "$(dirname "$DMG_PATH")"
hdiutil create -volname "WindowResizer" -srcfolder "$STAGE" -ov -format UDZO "$DMG_PATH" >/dev/null
echo "Packaged $DMG_PATH"
