#!/bin/bash

# Build script for WindowResizer

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

echo "========================================"
echo "Building WindowResizer"
echo "========================================"

# Build unified main app
echo ""
echo "[1/2] Building WindowResizer.app..."
clang++ -std=c++11 -framework Foundation -framework Cocoa \
    -framework ApplicationServices -framework IOKit \
    -o WindowResizer WindowResizerUnified.mm WindowResizer.mm

APP_DIR="$SCRIPT_DIR/WindowResizer.app"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS"
mkdir -p "$APP_DIR/Contents/Resources"

mv WindowResizer "$APP_DIR/Contents/MacOS/"

cat > "$APP_DIR/Contents/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>WindowResizer</string>
    <key>CFBundleDisplayName</key>
    <string>WindowResizer</string>
    <key>CFBundleIdentifier</key>
    <string>com.windowresizer.app</string>
    <key>CFBundleVersion</key>
    <string>1.0</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleExecutable</key>
    <string>WindowResizer</string>
    <key>LSMinimumSystemVersion</key>
    <string>11.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

echo "  ✓ WindowResizer.app built"

# Build SwiftUI Settings App
echo ""
echo "[2/2] Building WindowResizerSettings.app..."

SETTINGS_APP_DIR="$SCRIPT_DIR/WindowResizerSettings.app"
rm -rf "$SETTINGS_APP_DIR"
mkdir -p "$SETTINGS_APP_DIR/Contents/MacOS"
mkdir -p "$SETTINGS_APP_DIR/Contents/Resources"

cp WindowResizerSettings/Info.plist "$SETTINGS_APP_DIR/Contents/"

SWIFT_FILES=(
    "WindowResizerSettings/KeybindingConfig.swift"
    "WindowResizerSettings/KeybindingRecorder.swift"
    "WindowResizerSettings/KeybindingSettingsView.swift"
    "WindowResizerSettings/WindowResizerSettingsApp.swift"
)

swiftc -o "$SETTINGS_APP_DIR/Contents/MacOS/WindowResizerSettings" \
    -target arm64-apple-macos13.0 \
    -sdk "$(xcrun --show-sdk-path)" \
    -framework AppKit \
    -framework SwiftUI \
    -framework Carbon \
    "${SWIFT_FILES[@]}"

echo "  ✓ WindowResizerSettings.app built"

echo ""
echo "========================================"
echo "Build complete!"
echo "========================================"
echo ""
echo "To run:  open WindowResizer.app"
echo ""
echo "To auto-start on login:"
echo "  System Settings > General > Login Items > Add WindowResizer.app"
echo ""
