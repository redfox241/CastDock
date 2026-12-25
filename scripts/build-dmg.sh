#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
VERSION="${VERSION:-0.1.0}"

APP_BUNDLE="$PROJECT_ROOT/dist/CastDock.app"
DMG_PATH="$PROJECT_ROOT/dist/CastDock-$VERSION.dmg"
STAGE_DIR="$PROJECT_ROOT/build/dmg-stage"

if [[ ! -d "$APP_BUNDLE" ]]; then
    echo "Error: app bundle not found at $APP_BUNDLE (run build-app.sh first)" >&2
    exit 1
fi

rm -rf "$STAGE_DIR"
mkdir -p "$STAGE_DIR"
ditto "$APP_BUNDLE" "$STAGE_DIR/CastDock.app"
ln -s /Applications "$STAGE_DIR/Applications"

echo "==> Creating DMG $DMG_PATH..."
rm -f "$DMG_PATH"
hdiutil create \
    -volname "CastDock" \
    -srcfolder "$STAGE_DIR" \
    -ov \
    -format UDZO \
    "$DMG_PATH" >/dev/null
hdiutil verify "$DMG_PATH" >/dev/null

SIGN_IDENTITY="${SIGN_IDENTITY:--}"
if [[ "$SIGN_IDENTITY" == "-" ]]; then
    echo "==> Signing DMG (ad-hoc)..."
    codesign --force --sign - "$DMG_PATH"
else
    echo "==> Signing DMG with Developer ID..."
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$DMG_PATH"
fi
codesign --verify --verbose=2 "$DMG_PATH"
du -h "$DMG_PATH" | tail -1
echo "==> DMG ready: $DMG_PATH"
