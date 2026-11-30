#!/bin/bash
# Sign Cinch.app with a Developer ID application cert + Hardened Runtime.
#
# Usage: codesign.sh <path/to/Cinch.app> "Developer ID Application: Your Name (TEAMID)"
set -euo pipefail

APP="${1:-}"
IDENTITY="${2:-}"

if [ -z "$APP" ] || [ -z "$IDENTITY" ]; then
    echo "Usage: $0 <path/to/Cinch.app> <signing identity>" >&2
    echo "Example: $0 build/Cinch.app \"Developer ID Application: Alice (XXXXXX)\"" >&2
    exit 1
fi

ENTITLEMENTS="$(cd "$(dirname "$0")/.." && pwd)/Cinch/App/Cinch.entitlements"

# Sign embedded ffmpeg / ffprobe first (inner-out order matters).
for inner in \
    "$APP/Contents/Resources/ffmpeg" \
    "$APP/Contents/Resources/ffprobe"; do
    if [ -f "$inner" ]; then
        codesign --force --sign "$IDENTITY" \
            --options runtime --timestamp \
            --entitlements "$ENTITLEMENTS" \
            "$inner"
    fi
done

# Sign the app itself last.
codesign --force --sign "$IDENTITY" \
    --options runtime --timestamp \
    --entitlements "$ENTITLEMENTS" \
    --deep \
    "$APP"

echo "Verification:"
codesign --verify --deep --strict --verbose=2 "$APP"
spctl --assess --type execute --verbose=4 "$APP" || true
