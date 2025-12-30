#!/bin/bash

# Build script for WindowResizer (unified app)

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

echo "========================================"
echo "Building WindowResizer"
echo "========================================"

# Build unified app
echo ""
echo "Compiling WindowResizer..."
clang++ -std=c++11 -framework Foundation -framework Cocoa \
    -framework ApplicationServices -framework IOKit \
    -o WindowResizer WindowResizerUnified.mm WindowResizer.mm

# Create app bundle
APP_DIR="$SCRIPT_DIR/WindowResizer.app"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS"
mkdir -p "$APP_DIR/Contents/Resources"

mv WindowResizer "$APP_DIR/Contents/MacOS/"

# Create Info.plist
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
