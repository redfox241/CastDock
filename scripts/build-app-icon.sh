#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

SOURCE="${1:-$PROJECT_ROOT/design/icon/AppIcon-source.webp}"
OUTPUT="${2:-$PROJECT_ROOT/Sources/CastDock/Resources/AppIcon.icns}"
PREVIEW="${3:-$PROJECT_ROOT/design/icon/AppIcon-1024.png}"

if [[ ! -f "$SOURCE" ]]; then
    echo "Error: icon source artwork not found at $SOURCE" >&2
    exit 1
fi

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/castdock-icon.XXXXXX")"
trap 'rm -rf "$WORK_DIR"' EXIT
ICONSET="$WORK_DIR/AppIcon.iconset"

echo "==> Rendering macOS iconset from $(basename "$SOURCE")..."
swift "$SCRIPT_DIR/render-app-icon.swift" "$SOURCE" "$ICONSET"

echo "==> Packing AppIcon.icns..."
mkdir -p "$(dirname "$OUTPUT")" "$(dirname "$PREVIEW")"
iconutil -c icns "$ICONSET" -o "$OUTPUT"
cp "$ICONSET/icon_512x512@2x.png" "$PREVIEW"
echo "==> App icon ready: $OUTPUT"
sips -g pixelWidth -g pixelHeight "$OUTPUT" | tail -2
