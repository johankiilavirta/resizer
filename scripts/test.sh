#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

MIN_MACOS="13.0"
ARCH="$(uname -m)"
SDK="$(xcrun --show-sdk-path)"
TEST_DIR="$ROOT_DIR/build/tests"
mkdir -p "$TEST_DIR"

clang++ -std=c++17 -fobjc-arc -Wall -Wextra \
    -I src/core \
    -arch "$ARCH" -mmacosx-version-min="$MIN_MACOS" -isysroot "$SDK" \
    tests/CoreTests.mm src/core/WindowResizer.mm src/core/Snapshot.mm src/core/Config.mm \
    -framework Foundation -framework AppKit -framework ApplicationServices -framework CoreServices -framework Carbon \
    -o "$TEST_DIR/CoreTests"

"$TEST_DIR/CoreTests"

cat > "$TEST_DIR/service_stub.c" <<'EOF'
#include <stddef.h>
char *WindowResizerServiceCaptureSnapshot(void) { return NULL; }
EOF

clang -Wall -Wextra -arch "$ARCH" -mmacosx-version-min="$MIN_MACOS" -isysroot "$SDK" \
    -c "$TEST_DIR/service_stub.c" -o "$TEST_DIR/service_stub.o"

swiftc -target "$ARCH-apple-macos$MIN_MACOS" -sdk "$SDK" \
    -import-objc-header src/core/WindowResizerService.h \
    -module-cache-path "$TEST_DIR/module-cache" \
    tests/AppTests.swift src/app/KeybindingConfig.swift "$TEST_DIR/service_stub.o" \
    -framework Foundation -framework AppKit -framework Carbon \
    -o "$TEST_DIR/AppTests"

"$TEST_DIR/AppTests"
