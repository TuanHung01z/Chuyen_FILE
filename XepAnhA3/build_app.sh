#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="${0:A:h}"
OUTPUT_DIR="${1:-${SCRIPT_DIR:h}}"
APP_DIR="$OUTPUT_DIR/XepAnhA3.app"
MACOS_DIR="$APP_DIR/Contents/MacOS"
MODULE_CACHE_DIR="$SCRIPT_DIR/.build/module-cache"

mkdir -p "$MACOS_DIR" "$MODULE_CACHE_DIR"
cp "$SCRIPT_DIR/Info.plist" "$APP_DIR/Contents/Info.plist"

swiftc \
  -parse-as-library \
  -O \
  -module-cache-path "$MODULE_CACHE_DIR" \
  -Xcc -fmodules-cache-path="$MODULE_CACHE_DIR" \
  -framework Cocoa \
  -framework ImageIO \
  -framework UniformTypeIdentifiers \
  "$SCRIPT_DIR"/Sources/*.swift \
  -o "$MACOS_DIR/XepAnhA3"

codesign --force --deep --sign - "$APP_DIR" >/dev/null
echo "$APP_DIR"
