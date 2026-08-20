#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="${0:A:h}"
DOTNET_BIN="${DOTNET_BIN:-dotnet}"
PUBLISH_DIR="$SCRIPT_DIR/dist/win-x64"

mkdir -p "$PUBLISH_DIR"
"$DOTNET_BIN" publish "$SCRIPT_DIR/XepAnhA3.Windows.csproj" \
  --configuration Release \
  --runtime win-x64 \
  --self-contained true \
  -p:PublishSingleFile=true \
  -p:IncludeNativeLibrariesForSelfExtract=true \
  -p:PublishTrimmed=false \
  --output "$PUBLISH_DIR"

cp "$PUBLISH_DIR/XepAnhA3.exe" "$SCRIPT_DIR/dist/XepAnhA3-Windows-x64.exe"
echo "$SCRIPT_DIR/dist/XepAnhA3-Windows-x64.exe"
