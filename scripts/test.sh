#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

MIN_MACOS="13.0"
ARCH="$(uname -m)"
SDK="$(xcrun --show-sdk-path)"
TEST_DIR="$ROOT_DIR/build/tests"
mkdir -p "$TEST_DIR"

swiftc -target "$ARCH-apple-macos$MIN_MACOS" -sdk "$SDK" \
    -module-cache-path "$TEST_DIR/module-cache" \
    tests/WindowResizerTests.swift \
    src/core/WindowResizer.swift \
    src/core/Snapshot.swift \
    src/core/WindowDragSnap.swift \
    src/core/WindowActions.swift \
    src/app/KeybindingConfig.swift \
    -framework Foundation -framework AppKit -framework ApplicationServices -framework Carbon \
    -o "$TEST_DIR/WindowResizerTests"

"$TEST_DIR/WindowResizerTests"
