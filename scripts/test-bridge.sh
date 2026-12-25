#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
OUT_DIR="$PROJECT_ROOT/build/c-tests"
mkdir -p "$OUT_DIR"

clang -std=c11 -Wall -Wextra -Werror \
    -I "$PROJECT_ROOT/third_party/UxPlay/renderers" \
    "$PROJECT_ROOT/Tests/CBridgeTests/test_bridge_output.c" \
    "$PROJECT_ROOT/third_party/UxPlay/renderers/bridge_output.c" \
    -pthread -o "$OUT_DIR/test_bridge_output"

# Ad-hoc signing satisfies macOS code-signing validation even when the
# toolchain emits unsigned x86_64 test binaries.
codesign --force --sign - "$OUT_DIR/test_bridge_output" >/dev/null

"$OUT_DIR/test_bridge_output"
