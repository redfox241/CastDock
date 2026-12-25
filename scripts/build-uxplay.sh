#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

SRC="$PROJECT_ROOT/third_party/UxPlay"
BUILD_DIR="$PROJECT_ROOT/build/uxplay-build"
OUT_DIR="$PROJECT_ROOT/build/uxplay"

LOCAL_ROOT="$PROJECT_ROOT/build/deps/local"
LOCAL_LIBPLIST_PC="$LOCAL_ROOT/lib/pkgconfig/libplist-2.0.pc"
LOCAL_CMAKE="$PROJECT_ROOT/build/deps/local/cmake-root/bin/cmake"
LOCAL_PKGCONF="$PROJECT_ROOT/build/deps/local/bin/pkgconf"

GST_DEVEL_PAYLOAD="$PROJECT_ROOT/build/gstreamer/extracted-devel"
GST_RUNTIME_PAYLOAD="$PROJECT_ROOT/build/gstreamer/extracted-runtime"
GST_LOCAL_FRAMEWORK="$PROJECT_ROOT/build/gstreamer/framework/Versions/1.0"
GST_LOCAL_PKGCONFIG="$GST_LOCAL_FRAMEWORK/lib/pkgconfig/gstreamer-1.0.pc"

# GStreamer 1.28 / libplist 2.6 local dev layout (see docs/STATUS.md).
# If it is present, prefer it; otherwise fall back to a system GStreamer install.
USE_LOCAL_GST=0
if [[ -f "$GST_LOCAL_PKGCONFIG" && -f "$LOCAL_LIBPLIST_PC" && -d "$GST_LOCAL_FRAMEWORK/lib/gstreamer-1.0" ]]; then
    USE_LOCAL_GST=1
fi

CMAKE_BIN="$(command -v cmake || true)"
if [[ -x "$LOCAL_CMAKE" ]]; then
    CMAKE_BIN="$LOCAL_CMAKE"
fi
if [[ -z "$CMAKE_BIN" ]]; then
    echo "Error: cmake is required." >&2
    exit 1
fi

if [[ "$USE_LOCAL_GST" == "1" ]]; then
    echo "==> Using local GStreamer framework ($GST_LOCAL_FRAMEWORK)"
    mkdir -p "$LOCAL_ROOT/bin"
    PKG_CONFIG_BIN="/usr/local/bin/pkg-config"
    if [[ -x "$LOCAL_PKGCONF" ]]; then
        PKG_CONFIG_BIN="$LOCAL_PKGCONF"
    fi
    cat > "$LOCAL_ROOT/bin/pkg-config-local" <<EOF
#!/bin/bash
export PKG_CONFIG_PATH="$LOCAL_ROOT/lib/pkgconfig:/usr/local/opt/openssl@3/lib/pkgconfig:$GST_LOCAL_FRAMEWORK/lib/pkgconfig\${PKG_CONFIG_PATH:+:\$PKG_CONFIG_PATH}"
exec "$PKG_CONFIG_BIN" "\$@"
EOF
    chmod +x "$LOCAL_ROOT/bin/pkg-config-local"
    PKG_CONFIG="$LOCAL_ROOT/bin/pkg-config-local"
    LIBRARY_PATH="$LOCAL_ROOT/lib;/usr/local/opt/openssl@3/lib"
    PREFIX_PATH="$LOCAL_ROOT"
else
    PKG_CONFIG="$(command -v pkg-config || true)"
    if [[ -z "$PKG_CONFIG" ]] || ! "$PKG_CONFIG" --exists gstreamer-1.0; then
        cat >&2 <<'EOF'
Error: GStreamer development packages are not installed.
Install on macOS (e.g. `brew install pkg-config cmake gstreamer`), or extract the
official GStreamer framework into build/gstreamer/framework and build libplist
into build/deps/local (see docs/STATUS.md), then rerun ./scripts/build-uxplay.sh.
EOF
        exit 1
    fi
    LIBRARY_PATH=""
    PREFIX_PATH=""
fi

mkdir -p "$BUILD_DIR" "$OUT_DIR"
echo "==> Configuring UxPlay (CastDock bridge patch)..."
CMAKE_ARGS=(
    -S "$SRC"
    -B "$BUILD_DIR"
    -DCMAKE_BUILD_TYPE=Release
    -DNO_MARCH_NATIVE=ON
    -DCMAKE_INSTALL_PREFIX="$OUT_DIR/install"
)
if [[ "$USE_LOCAL_GST" == "1" ]]; then
    CMAKE_ARGS+=(
        -DPKG_CONFIG_EXECUTABLE="$PKG_CONFIG"
        -DCMAKE_LIBRARY_PATH="$LIBRARY_PATH"
        -DCMAKE_PREFIX_PATH="$PREFIX_PATH"
    )
fi
"$CMAKE_BIN" "${CMAKE_ARGS[@]}"

echo "==> Building UxPlay..."
"$CMAKE_BIN" --build "$BUILD_DIR" --parallel

UXPLAY_BIN="$BUILD_DIR/uxplay"
if [[ ! -x "$UXPLAY_BIN" ]]; then
    echo "Error: UxPlay binary not found at $UXPLAY_BIN" >&2
    exit 1
fi

cp "$UXPLAY_BIN" "$OUT_DIR/uxplay"
chmod +x "$OUT_DIR/uxplay"
# Ad-hoc signing satisfies macOS code-signing validation on local builds; the
# app bundle re-signs the helper as part of build-app.sh.
codesign --force --sign - "$OUT_DIR/uxplay" >/dev/null
echo "==> UxPlay helper ready: $OUT_DIR/uxplay"

if [[ -d "$GST_LOCAL_FRAMEWORK/lib/gstreamer-1.0" ]]; then
    RUNTIME_DIR="$PROJECT_ROOT/build/gstreamer/runtime"
    mkdir -p "$RUNTIME_DIR/lib/gstreamer-1.0" "$RUNTIME_DIR/libexec/gstreamer-1.0"
    # Keep only the plugins required by the helper bridge: app/libav/playback/
    # autodetect/videoparsersbad (UxPlay checks) plus the basic pipeline elements.
    for plugin in coreelements playback app audioconvert audioresample volume level \
                  autodetect libav videoparsersbad videoconvertscale typefindfunctions; do
        src_plugin="$GST_LOCAL_FRAMEWORK/lib/gstreamer-1.0/libgst${plugin}.dylib"
        if [[ -f "$src_plugin" ]]; then
            ln -sf "$src_plugin" "$RUNTIME_DIR/lib/gstreamer-1.0/libgst${plugin}.dylib"
        fi
    done
    scanner="$GST_LOCAL_FRAMEWORK/libexec/gstreamer-1.0/gst-plugin-scanner"
    if [[ -f "$scanner" ]]; then
        ln -sf "$scanner" "$RUNTIME_DIR/libexec/gstreamer-1.0/gst-plugin-scanner"
    fi
    echo "==> Local minimal GStreamer runtime ready: $RUNTIME_DIR"
fi
