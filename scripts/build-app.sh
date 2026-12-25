#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

APP_NAME="CastDock"
DISPLAY_NAME="CastDock"
BUNDLE_ID="com.castdock.app"
VERSION="${VERSION:-0.1.0}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"

cd "$PROJECT_ROOT"

echo "==> Building $APP_NAME (release)..."
swift build -c release --product "$APP_NAME"

BIN_DIR="$(swift build -c release --show-bin-path)"
BINARY="$BIN_DIR/$APP_NAME"
if [[ ! -f "$BINARY" ]]; then
    echo "Error: release binary not found at $BINARY" >&2
    exit 1
fi

UXPLAY_HELPER="$PROJECT_ROOT/build/uxplay/uxplay"
if [[ ! -f "$UXPLAY_HELPER" ]]; then
    echo "Error: UxPlay helper not found at $UXPLAY_HELPER (run scripts/build-uxplay.sh)" >&2
    exit 1
fi

GST_FRAMEWORK="$PROJECT_ROOT/build/gstreamer/framework/Versions/1.0"
if [[ ! -d "$GST_FRAMEWORK/lib" ]]; then
    echo "Error: local GStreamer framework not found at $GST_FRAMEWORK" >&2
    exit 1
fi

APP_BUNDLE="$PROJECT_ROOT/dist/$APP_NAME.app"
echo "==> Creating $APP_BUNDLE..."
rm -rf "$PROJECT_ROOT/dist"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources" "$APP_BUNDLE/Contents/Helpers"

cp "$BINARY" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
chmod +x "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
strip "$APP_BUNDLE/Contents/MacOS/$APP_NAME" 2>/dev/null || true

PLIST_SRC="$PROJECT_ROOT/Sources/CastDock/Info.plist"
PLIST_DST="$APP_BUNDLE/Contents/Info.plist"
cp "$PLIST_SRC" "$PLIST_DST"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$PLIST_DST"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$PLIST_DST"
plutil -lint "$PLIST_DST" >/dev/null

echo "==> Bundling UxPlay helper..."
cp "$UXPLAY_HELPER" "$APP_BUNDLE/Contents/Helpers/uxplay"
chmod +x "$APP_BUNDLE/Contents/Helpers/uxplay"

echo "==> Packaging minimal self-contained GStreamer runtime..."
/usr/bin/python3 "$SCRIPT_DIR/package-gstreamer.py" \
    --framework "$GST_FRAMEWORK" \
    --helper "$APP_BUNDLE/Contents/Helpers/uxplay" \
    --output "$APP_BUNDLE/Contents/Resources/gstreamer"

# GPLv3 license, third-party notices and GStreamer license collection.
cp "$PROJECT_ROOT/LICENSE" "$APP_BUNDLE/Contents/Resources/LICENSE"
cp "$PROJECT_ROOT/THIRD_PARTY_NOTICES.md" "$APP_BUNDLE/Contents/Resources/THIRD_PARTY_NOTICES.md"
cp "$PROJECT_ROOT/Sources/CastDock/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
mkdir -p "$APP_BUNDLE/Contents/Resources/Licenses/GStreamer"
if [[ -d "$GST_FRAMEWORK/share/licenses" ]]; then
    cp -R "$GST_FRAMEWORK/share/licenses/." "$APP_BUNDLE/Contents/Resources/Licenses/GStreamer/"
fi
if [[ -f "$GST_FRAMEWORK/share/versions.txt" ]]; then
    cp "$GST_FRAMEWORK/share/versions.txt" "$APP_BUNDLE/Contents/Resources/Licenses/GStreamer/VERSIONS.txt"
fi

echo "==> Building complete GPL source archive..."
SOURCE_ARCHIVE="$PROJECT_ROOT/dist/$APP_NAME-$VERSION-source.tar.gz"
"$SCRIPT_DIR/build-source-archive.sh" "$VERSION" "$SOURCE_ARCHIVE" >/dev/null

echo "==> Building third-party source archive (GStreamer/FFmpeg/GLib/...)..."
"$SCRIPT_DIR/build-third-party-source-archive.sh" "$VERSION" >/dev/null

mkdir -p "$APP_BUNDLE/Contents/Resources/OpenSource"
cp "$SOURCE_ARCHIVE" "$APP_BUNDLE/Contents/Resources/OpenSource/"
cp "$PROJECT_ROOT/docs/GStreamer-SOURCES.md" "$APP_BUNDLE/Contents/Resources/OpenSource/GStreamer-SOURCES.md"
if [[ -f "$PROJECT_ROOT/build/third-party-sources/SOURCES.md" ]]; then
    cp "$PROJECT_ROOT/build/third-party-sources/SOURCES.md" "$APP_BUNDLE/Contents/Resources/OpenSource/ThirdParty-Sources-Manifest.md"
fi

sign_code() {
    local path="$1"
    if [[ "$SIGN_IDENTITY" == "-" ]]; then
        codesign --force --sign - "$path" >/dev/null
    else
        codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$path" >/dev/null
    fi
}

if [[ "$SIGN_IDENTITY" == "-" ]]; then
    echo "==> Signing helper, GStreamer runtime and app (ad-hoc)..."
else
    echo "==> Signing helper, GStreamer runtime and app with Developer ID..."
fi
sign_code "$APP_BUNDLE/Contents/Helpers/uxplay"
while IFS= read -r -d '' file; do
    sign_code "$file"
done < <(find "$APP_BUNDLE/Contents/Resources/gstreamer" -type f \( -name '*.dylib' -o -name 'gst-plugin-scanner' \) -print0)
sign_code "$APP_BUNDLE"
codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE" 2>&1 | tail -3

if [[ -n "$NOTARY_PROFILE" && "$SIGN_IDENTITY" != "-" ]]; then
    echo "==> Notarizing app bundle..."
    NOTARY_PROFILE="$NOTARY_PROFILE" "$SCRIPT_DIR/notarize.sh" "$APP_BUNDLE"
elif [[ -n "$NOTARY_PROFILE" ]]; then
    echo "Error: NOTARY_PROFILE requires a Developer ID SIGN_IDENTITY (not ad-hoc)." >&2
    exit 1
fi

echo "==> Creating signed DMG..."
VERSION="$VERSION" SIGN_IDENTITY="$SIGN_IDENTITY" "$SCRIPT_DIR/build-dmg.sh"

if [[ -n "$NOTARY_PROFILE" && "$SIGN_IDENTITY" != "-" ]]; then
    echo "==> Notarizing DMG..."
    NOTARY_PROFILE="$NOTARY_PROFILE" "$SCRIPT_DIR/notarize.sh" "$PROJECT_ROOT/dist/CastDock-$VERSION.dmg"
fi

echo "==> Done: $APP_BUNDLE"
du -sh "$APP_BUNDLE"

INSTALL_APP="/Applications/$APP_NAME.app"
echo "==> Publishing to $INSTALL_APP (overwrite if exists)..."
if [[ -e "$INSTALL_APP" ]]; then
    rm -rf "$INSTALL_APP"
fi
ditto "$APP_BUNDLE" "$INSTALL_APP"
plutil -lint "$INSTALL_APP/Contents/Info.plist" >/dev/null
codesign --verify --deep --strict "$INSTALL_APP"
echo "==> Installed: $INSTALL_APP"
du -sh "$INSTALL_APP"
