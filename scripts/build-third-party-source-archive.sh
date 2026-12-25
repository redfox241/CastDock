#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
VERSION="${1:-0.1.0}"

CACHE_DIR="$PROJECT_ROOT/build/third-party-sources"
OUTPUT_DIR="$PROJECT_ROOT/dist"
OUTPUT="$OUTPUT_DIR/CastDock-$VERSION-third-party-sources.tar.gz"

mkdir -p "$CACHE_DIR" "$OUTPUT_DIR"

# Exact versions for GStreamer 1.28.10 runtime closure components (see
# Contents/Resources/Licenses/GStreamer/VERSIONS.txt in the packaged app).
SOURCES=(
    "gstreamer-1.28.10.tar.xz|https://origin.gstreamer.freedesktop.org/src/gstreamer/gstreamer-1.28.10.tar.xz"
    "gst-plugins-base-1.28.10.tar.xz|https://origin.gstreamer.freedesktop.org/src/gst-plugins-base/gst-plugins-base-1.28.10.tar.xz"
    "gst-plugins-good-1.28.10.tar.xz|https://origin.gstreamer.freedesktop.org/src/gst-plugins-good/gst-plugins-good-1.28.10.tar.xz"
    "gst-plugins-bad-1.28.10.tar.xz|https://origin.gstreamer.freedesktop.org/src/gst-plugins-bad/gst-plugins-bad-1.28.10.tar.xz"
    "gst-plugins-ugly-1.28.10.tar.xz|https://origin.gstreamer.freedesktop.org/src/gst-plugins-ugly/gst-plugins-ugly-1.28.10.tar.xz"
    "gst-libav-1.28.10.tar.xz|https://origin.gstreamer.freedesktop.org/src/gst-libav/gst-libav-1.28.10.tar.xz"
    "ffmpeg-7.1.tar.xz|https://ffmpeg.org/releases/ffmpeg-7.1.tar.xz"
    "glib-2.82.4.tar.gz|https://codeload.github.com/GNOME/glib/tar.gz/refs/tags/2.82.4"
    "pcre2-10.42.tar.gz|https://codeload.github.com/PCRE2Project/pcre2/tar.gz/refs/tags/pcre2-10.42"
    "orc-0.4.42.tar.gz|https://codeload.github.com/GStreamer/orc/tar.gz/refs/tags/0.4.42"
    "zlib-1.3.1.tar.gz|https://codeload.github.com/madler/zlib/tar.gz/refs/tags/v1.3.1"
    "bzip2-1.0.8.tar.gz|https://sourceware.org/pub/bzip2/bzip2-1.0.8.tar.gz"
    "libffi-meson-3.2.9999.5.tar.bz2|https://origin.gstreamer.freedesktop.org/data/src/mirror/libffi/libffi-meson-3.2.9999.5.tar.bz2"
    "proxy-libintl-0.5.tar.gz|https://codeload.github.com/frida/proxy-libintl/tar.gz/refs/tags/0.5"
    "proxy-libintl-0.5-cerbero.patch|https://raw.githubusercontent.com/GStreamer/cerbero/1.28.10/recipes/proxy-libintl/0001-Rename-symbols-for-compatibility-with-gettext.patch"
)

PIDS=()
for entry in "${SOURCES[@]}"; do
    IFS='|' read -r name url <<< "$entry"
    target="$CACHE_DIR/$name"
    if [[ -s "$target" ]]; then
        echo "==> Using cached $name"
        continue
    fi
    echo "==> Downloading $name"
    curl -4 -fL --retry 5 --retry-all-errors --connect-timeout 15 --max-time 900 \
        -o "$target.part" "$url" &
    PIDS+=("$!|$name|$url")
    # Bound concurrency to 5 parallel downloads.
    while [[ "$(jobs -rp | wc -l | tr -d ' ')" -ge 5 ]]; do
        sleep 0.5
    done
done

for item in ${PIDS[@]+"${PIDS[@]}"}; do
    IFS='|' read -r pid name url <<< "$item"
    if ! wait "$pid"; then
        echo "Error: failed to download $name from $url" >&2
        exit 1
    fi
done

for entry in "${SOURCES[@]}"; do
    IFS='|' read -r name url <<< "$entry"
    target="$CACHE_DIR/$name"
    mv -f "$target.part" "$target" 2>/dev/null || true
    if [[ ! -s "$target" ]]; then
        echo "Error: missing downloaded source $target" >&2
        exit 1
    fi
done

MANIFEST="$CACHE_DIR/SOURCES.md"
{
    echo "# Third-Party Source Archive"
    echo
    echo "Companion source archive for CastDock $VERSION (GPLv3)."
    echo "These archives correspond to the bundled GStreamer 1.28.10 runtime"
    echo "libraries/plugins and their direct source dependencies."
    echo
    echo "All archives below are the exact versions recorded by the official"
    echo "GStreamer 1.28.10 Cerbero package manifest. libffi is the exact"
    echo "libffi-meson-3.2.9999.5 archive from the GStreamer mirror; proxy-libintl"
    echo "0.5 includes the GStreamer Cerbero compatibility patch used by that build."
    echo
    echo "| File | Upstream URL | SHA-256 |"
    echo "|---|---|---|"
    for entry in "${SOURCES[@]}"; do
        IFS='|' read -r name url <<< "$entry"
        sha="$(shasum -a 256 "$CACHE_DIR/$name" | awk '{print $1}')"
        echo "| \`$name\` | $url | \`$sha\` |"
    done
} > "$MANIFEST"

echo "==> Creating third-party source archive $OUTPUT"
tar -czf "$OUTPUT" -C "$CACHE_DIR" SOURCES.md "${SOURCES[@]%%|*}"
du -h "$OUTPUT" | tail -1
echo "==> Third-party source archive ready: $OUTPUT"
