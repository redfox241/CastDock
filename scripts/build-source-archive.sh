#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
VERSION="${1:-0.1.0}"
OUTPUT="${2:-$PROJECT_ROOT/dist/CastDock-$VERSION-source.tar.gz}"

cd "$PROJECT_ROOT"
mkdir -p "$(dirname "$OUTPUT")"

export COPYFILE_DISABLE=1
tar -czf "$OUTPUT" \
    --exclude='./build' \
    --exclude='./dist' \
    --exclude='./.build' \
    --exclude='./.swiftpm' \
    --exclude='.DS_Store' \
    Package.swift Makefile README.md LICENSE THIRD_PARTY_NOTICES.md agent.md .gitignore \
    Sources Tests scripts docs third_party design

echo "==> Source archive ready: $OUTPUT"
du -h "$OUTPUT" | tail -1
