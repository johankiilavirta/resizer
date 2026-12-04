#!/bin/bash

# Build script for WindowResizer: one app with the menu bar settings panel
# (SwiftUI) and the shortcut handling (Objective-C++).

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

SIGNING_IDENTITY="WindowResizer Local Signing"
BUNDLE_ID="com.windowresizer.app"
MIN_MACOS="13.0"
APP_DIR="$SCRIPT_DIR/WindowResizer.app"
BUILD_DIR="$SCRIPT_DIR/build"
SDK="$(xcrun --show-sdk-path)"

OBJC_SOURCES=(
    WindowResizerUnified.mm
    WindowResizer.mm
    WindowCarousel.mm
    Snapshot.mm
)
SWIFT_SOURCES=(
    WindowResizerSettings/KeybindingConfig.swift
    WindowResizerSettings/KeybindingRecorder.swift
    WindowResizerSettings/KeybindingSettingsView.swift
    WindowResizerSettings/WindowResizerApp.swift
)
FRAMEWORKS=(
    -framework Foundation -framework AppKit -framework ApplicationServices -framework CoreServices
    -framework QuartzCore -framework ScreenCaptureKit -framework SwiftUI -framework Carbon
)

sign_app() {
    local app="$1"
    if security find-certificate -c "$SIGNING_IDENTITY" >/dev/null 2>&1; then
        codesign --force --options runtime --sign "$SIGNING_IDENTITY" --identifier "$BUNDLE_ID" "$app"
        echo "  ✓ Signed with \"$SIGNING_IDENTITY\""
    else
        codesign --force --options runtime --sign - --identifier "$BUNDLE_ID" "$app"
        echo "  ! Ad-hoc signed. macOS will forget the Accessibility permission on every"
        echo "    rebuild. Run ./create-signing-identity.sh once to fix that."
    fi
}

# Compile the Objective-C++ part, then the Swift part, and link them into one
# executable for the given architecture.
build_arch() {
    local arch="$1" out="$2"
    local obj_dir="$BUILD_DIR/$arch"
    mkdir -p "$obj_dir"

    local objects=()
    for src in "${OBJC_SOURCES[@]}"; do
        local obj="$obj_dir/${src%.mm}.o"
        clang++ -std=c++17 -fobjc-arc -Os -Wall \
            -arch "$arch" -mmacosx-version-min="$MIN_MACOS" -isysroot "$SDK" \
            -c "$src" -o "$obj"
        objects+=("$obj")
    done

    swiftc -Osize -target "$arch-apple-macos$MIN_MACOS" -sdk "$SDK" \
        -import-objc-header WindowResizerService.h \
        -module-cache-path "$obj_dir/module-cache" \
        "${SWIFT_SOURCES[@]}" "${objects[@]}" \
        -lc++ "${FRAMEWORKS[@]}" -Xlinker -dead_strip \
        -o "$out"
}

echo "========================================"
echo "Building WindowResizer"
echo "========================================"

# A universal binary: Apple silicon and Intel Macs.
ARCHS=(arm64 x86_64)
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
slices=()
for arch in "${ARCHS[@]}"; do
    echo ""
    echo "Compiling ($arch)..."
    build_arch "$arch" "$BUILD_DIR/$arch/WindowResizer"
    slices+=("$BUILD_DIR/$arch/WindowResizer")
done
lipo -create "${slices[@]}" -output "$APP_DIR/Contents/MacOS/WindowResizer"
strip -x "$APP_DIR/Contents/MacOS/WindowResizer"  # local symbols: nearly half the file
echo "  ✓ Universal binary: $(lipo -archs "$APP_DIR/Contents/MacOS/WindowResizer")"
cp Info.plist "$APP_DIR/Contents/Info.plist"

sign_app "$APP_DIR"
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
