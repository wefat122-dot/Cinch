#!/bin/bash
# Submit the signed Cinch.app to Apple for notarization, then staple the ticket.
#
# Requires an Apple ID with an app-specific password or an API key saved in
# the keychain under `--keychain-profile cinch-notary`:
#
#   xcrun notarytool store-credentials cinch-notary \
#       --apple-id you@example.com --team-id TEAMID --password app-specific-password
#
# Usage: notarize.sh <path/to/Cinch.app>
set -euo pipefail

APP="${1:-}"
PROFILE="${2:-cinch-notary}"

if [ -z "$APP" ]; then
    echo "Usage: $0 <path/to/Cinch.app> [keychain-profile]" >&2
    exit 1
fi

ZIP="$(dirname "$APP")/$(basename "$APP" .app).zip"

echo "Packaging for upload: $ZIP"
/usr/bin/ditto -c -k --keepParent "$APP" "$ZIP"

echo "Submitting to Apple notary service…"
xcrun notarytool submit "$ZIP" \
    --keychain-profile "$PROFILE" \
    --wait

echo "Stapling notarization ticket…"
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"

rm -f "$ZIP"
echo "Done. $APP is now notarized."
