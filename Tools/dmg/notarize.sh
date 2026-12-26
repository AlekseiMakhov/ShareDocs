#!/bin/bash
# Sends the newest disk image to Apple's notary service, attaches the ticket and checks the result as Gatekeeper does.
# The access is kept in the keychain under the name in NOTARY_PROFILE; this script never sees the password.
set -euo pipefail
cd "$(dirname "$0")/../.."

PROFILE=${NOTARY_PROFILE:-sharedocs}
DMG=$(ls -t build/ShareDocs-*.dmg 2> /dev/null | head -1)
[ -n "$DMG" ] || { echo "No disk image: run make dmg first" >&2; exit 1; }

if ! xcrun notarytool history --keychain-profile "$PROFILE" > /dev/null 2>&1; then
	echo "No access to the notary service under the name \"$PROFILE\". Save it once:" >&2
	echo "  xcrun notarytool store-credentials $PROFILE --team-id 6S43T3N4UL" >&2
	exit 1
fi

echo "Sending $DMG to Apple…"
RESULT=$(xcrun notarytool submit "$DMG" --keychain-profile "$PROFILE" --wait --timeout 30m --output-format json)
ID=$(plutil -extract id raw - <<< "$RESULT")
STATUS=$(plutil -extract status raw - <<< "$RESULT")
if [ "$STATUS" != Accepted ]; then
	echo "Apple's answer: $STATUS" >&2
	xcrun notarytool log "$ID" --keychain-profile "$PROFILE" >&2
	exit 1
fi
xcrun stapler staple -q "$DMG"
xcrun stapler validate -q "$DMG"
spctl --assess --type open --context context:primary-signature --verbose "$DMG"
echo "$DMG is ready to be given to others."
