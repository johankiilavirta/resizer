#!/bin/bash

# Build script for WindowResizer

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

SIGNING_IDENTITY="WindowResizer Local Signing"

sign_app() {
    local app="$1" identifier="$2"
    if security find-certificate -c "$SIGNING_IDENTITY" >/dev/null 2>&1; then
        codesign --force --options runtime --sign "$SIGNING_IDENTITY" --identifier "$identifier" "$app"
        echo "  ✓ Signed with \"$SIGNING_IDENTITY\""
    else
        codesign --force --options runtime --sign - --identifier "$identifier" "$app"
        echo "  ! Ad-hoc signed. macOS will forget the Accessibility permission on every"
        echo "    rebuild. Run ./create-signing-identity.sh once to fix that."
    fi
}

echo "========================================"
echo "Building WindowResizer"
echo "========================================"

# Background service
echo ""
echo "[1/2] Building WindowResizer.app..."

APP_DIR="$SCRIPT_DIR/WindowResizer.app"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

clang++ -std=c++17 -fobjc-arc -O2 -Wall \
    -framework Foundation -framework Cocoa -framework ApplicationServices -framework CoreServices -framework QuartzCore -framework ScreenCaptureKit \
    -o "$APP_DIR/Contents/MacOS/WindowResizer" \
    WindowResizerUnified.mm WindowResizer.mm WindowPicker.mm WindowCarousel.mm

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
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

sign_app "$APP_DIR" com.windowresizer.app
echo "  ✓ WindowResizer.app built"

# SwiftUI settings app
echo ""
echo "[2/2] Building WindowResizerSettings.app..."

SETTINGS_APP_DIR="$SCRIPT_DIR/WindowResizerSettings.app"
mkdir -p "$SETTINGS_APP_DIR/Contents/MacOS" "$SETTINGS_APP_DIR/Contents/Resources"

cp WindowResizerSettings/Info.plist "$SETTINGS_APP_DIR/Contents/"

SWIFT_FILES=(
    "WindowResizerSettings/KeybindingConfig.swift"
    "WindowResizerSettings/KeybindingRecorder.swift"
    "WindowResizerSettings/KeybindingSettingsView.swift"
    "WindowResizerSettings/WindowResizerSettingsApp.swift"
)

swiftc -O -o "$SETTINGS_APP_DIR/Contents/MacOS/WindowResizerSettings" \
    -target arm64-apple-macos13.0 \
    -sdk "$(xcrun --show-sdk-path)" \
    -framework AppKit \
    -framework SwiftUI \
    -framework Carbon \
    "${SWIFT_FILES[@]}"

sign_app "$SETTINGS_APP_DIR" com.windowresizer.settings
echo "  ✓ WindowResizerSettings.app built"

echo ""
echo "========================================"
echo "Build complete!"
echo "========================================"
echo ""
echo "To run:  open WindowResizerSettings.app"
echo "         (it starts WindowResizer.app, the background service, by itself)"
echo ""
echo "To auto-start on login:"
echo "  System Settings > General > Login Items > Add WindowResizerSettings.app"
echo ""
