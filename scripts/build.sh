#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

SIGNING_IDENTITY="${SIGNING_IDENTITY:-WindowResizer Local Signing}"
BUNDLE_ID="com.windowresizer.app"
MIN_MACOS="13.0"
VERSION="${VERSION:-}"
APP_DIR="${APP_DIR:-$ROOT_DIR/WindowResizer.app}"
BUILD_DIR="$ROOT_DIR/build"
SDK="$(xcrun --show-sdk-path)"

OBJC_SOURCES=(
    src/core/WindowResizer.mm
    src/core/Snapshot.mm
    src/core/Config.mm
    src/core/WindowActions.mm
    src/core/WindowCarousel.mm
    src/core/WindowResizerService.mm
)

SWIFT_SOURCES=(
    src/app/main.swift
    src/app/WindowResizerApp.swift
    src/app/KeybindingConfig.swift
    src/app/KeybindingConfigManager.swift
    src/app/KeybindingRecorder.swift
    src/app/KeybindingSettingsView.swift
)

FRAMEWORKS=(
    -framework Foundation
    -framework AppKit
    -framework ApplicationServices
    -framework CoreServices
    -framework QuartzCore
    -framework ScreenCaptureKit
    -framework ServiceManagement
    -framework SwiftUI
    -framework Carbon
)

sign_app() {
    local app="$1"
    if [[ "$SIGNING_IDENTITY" != "-" ]] && security find-certificate -c "$SIGNING_IDENTITY" >/dev/null 2>&1; then
        local flags=(--force --options runtime)
        if [[ "$SIGNING_IDENTITY" == "Developer ID Application"* ]]; then
            flags+=(--timestamp)
        fi
        codesign "${flags[@]}" --sign "$SIGNING_IDENTITY" --identifier "$BUNDLE_ID" "$app"
        echo "Signed with \"$SIGNING_IDENTITY\""
    else
        codesign --force --options runtime --sign - --identifier "$BUNDLE_ID" "$app"
        echo "Ad-hoc signed. Run 'make sign-identity' once to keep Accessibility permission across rebuilds."
    fi
}

build_arch() {
    local arch="$1" out="$2"
    local obj_dir="$BUILD_DIR/$arch"
    mkdir -p "$obj_dir"

    local objects=()
    for src in "${OBJC_SOURCES[@]}"; do
        local name
        name="$(basename "$src" .mm)"
        local obj="$obj_dir/$name.o"
        clang++ -std=c++17 -fobjc-arc -Os -Wall -Wextra \
            -I src/core \
            -arch "$arch" -mmacosx-version-min="$MIN_MACOS" -isysroot "$SDK" \
            -c "$src" -o "$obj"
        objects+=("$obj")
    done

    swiftc -Osize -target "$arch-apple-macos$MIN_MACOS" -sdk "$SDK" \
        -import-objc-header src/core/WindowResizerService.h \
        -module-cache-path "$obj_dir/module-cache" \
        "${SWIFT_SOURCES[@]}" "${objects[@]}" \
        -lc++ "${FRAMEWORKS[@]}" -Xlinker -dead_strip \
        -o "$out"
}

ARCHS=(arm64 x86_64)
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

slices=()
for arch in "${ARCHS[@]}"; do
    echo "Compiling ($arch)..."
    build_arch "$arch" "$BUILD_DIR/$arch/WindowResizer"
    slices+=("$BUILD_DIR/$arch/WindowResizer")
done

lipo -create "${slices[@]}" -output "$APP_DIR/Contents/MacOS/WindowResizer"
strip -x "$APP_DIR/Contents/MacOS/WindowResizer"
cp resources/Info.plist "$APP_DIR/Contents/Info.plist"
if [[ -n "$VERSION" ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP_DIR/Contents/Info.plist"
fi

sign_app "$APP_DIR"
echo "Built $APP_DIR ($(lipo -archs "$APP_DIR/Contents/MacOS/WindowResizer"))"
