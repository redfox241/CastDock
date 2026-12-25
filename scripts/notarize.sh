#!/bin/bash
set -euo pipefail

# Developer ID notarization helper. Requires an Apple Developer account and a
# stored notarytool keychain profile:
#   xcrun notarytool store-credentials "$NOTARY_PROFILE" --apple-id ... --team-id ... --password ...
# Usage:
#   NOTARY_PROFILE=castdock-notary ./scripts/notarize.sh dist/CastDock.app
#   NOTARY_PROFILE=castdock-notary ./scripts/notarize.sh dist/CastDock-0.1.0.dmg

TARGET="${1:-}"
if [[ -z "$TARGET" || ! -e "$TARGET" ]]; then
    echo "Usage: NOTARY_PROFILE=<keychain-profile> $0 <app-or-dmg-path>" >&2
    exit 1
fi

if ! command -v xcrun >/dev/null 2>&1 || ! xcrun --find notarytool >/dev/null 2>&1; then
    echo "Error: xcrun notarytool is not available (install full Xcode)." >&2
    exit 1
fi

if [[ "${NOTARY_DRY_RUN:-0}" == "1" ]]; then
    echo "[dry-run] would submit $TARGET with NOTARY_PROFILE=${NOTARY_PROFILE:-<unset>} and staple result"
    exit 0
fi

PROFILE="${NOTARY_PROFILE:-}"
if [[ -z "$PROFILE" ]]; then
    echo "Error: NOTARY_PROFILE is not set. Create one with 'xcrun notarytool store-credentials'." >&2
    exit 1
fi

submit_and_staple() {
    local path="$1"
    echo "==> Submitting $(basename "$path") for notarization with profile $PROFILE..."
    xcrun notarytool submit "$path" --keychain-profile "$PROFILE" --wait
    echo "==> Stapling notarization ticket to $(basename "$path")..."
    xcrun stapler staple "$path"
    xcrun stapler validate "$path"
}

case "$TARGET" in
    *.app)
        ZIP_PATH="$(mktemp -u /tmp/castdock-notarize-XXXXXX.zip)"
        trap 'rm -f "$ZIP_PATH"' EXIT
        echo "==> Zipping app for notarization..."
        ditto -c -k --keepParent "$TARGET" "$ZIP_PATH"
        submit_and_staple "$ZIP_PATH"
        echo "==> Stapling app bundle..."
        xcrun stapler staple "$TARGET"
        xcrun stapler validate "$TARGET"
        ;;
    *)
        submit_and_staple "$TARGET"
        ;;
esac

echo "==> Notarization complete: $TARGET"
