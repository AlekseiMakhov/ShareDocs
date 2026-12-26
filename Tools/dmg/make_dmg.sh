#!/bin/bash
# Archives ShareDocs, signs it with Developer ID and packs it into a disk image: make_dmg.sh <build number>.
# The first time codesign asks for access to the key: "Always Allow" ends the questions.
set -euo pipefail
cd "$(dirname "$0")/../.."

IDENTITY="Developer ID Application"
ARCHIVE=build/ShareDocs.xcarchive
APP=$ARCHIVE/Products/Applications/ShareDocs.app
LOG=build/archive.log

rm -rf "$ARCHIVE" build/dmg
mkdir -p build/dmg

echo "Archiving…"
xcodebuild archive -project ShareDocs.xcodeproj -scheme ShareDocs -configuration Release \
	-destination 'generic/platform=macOS' -archivePath "$ARCHIVE" -derivedDataPath build/DerivedData \
	CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$IDENTITY" PROVISIONING_PROFILE_SPECIFIER= \
	OTHER_CODE_SIGN_FLAGS=--timestamp CURRENT_PROJECT_VERSION="${1:-1}" > "$LOG" 2>&1 \
	|| { grep -E "error:" "$LOG" | sort -u >&2; echo "The archive failed: $LOG" >&2; exit 1; }

# What Apple's check would refuse is found here, without waiting for the answer.
codesign --verify --deep --strict "$APP"
for code in "$APP" "$APP/Contents/PlugIns/FinderExtension.appex"; do
	info=$(codesign -dvv "$code" 2>&1)
	grep -q "Authority=Developer ID Application" <<< "$info" || { echo "$code: not signed with Developer ID" >&2; exit 1; }
	grep -q "flags=.*runtime" <<< "$info" || { echo "$code: no hardened runtime" >&2; exit 1; }
	grep -q "^Timestamp=" <<< "$info" || { echo "$code: no secure timestamp" >&2; exit 1; }
	if codesign -d --entitlements - --xml "$code" 2> /dev/null | grep -q get-task-allow; then
		echo "$code: signed for debugging" >&2; exit 1
	fi
done
[ "$(lipo -archs "$APP/Contents/MacOS/ShareDocs" | wc -w)" -eq 2 ] || { echo "Not a universal build" >&2; exit 1; }

VERSION=$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")
DMG=build/ShareDocs-$VERSION.dmg
echo "Packing $DMG…"
ditto "$APP" build/dmg/ShareDocs.app
ln -s /Applications build/dmg/Applications
rm -f "$DMG"
hdiutil create -quiet -volname "ShareDocs $VERSION" -srcfolder build/dmg -fs HFS+ -format UDZO -ov "$DMG"
codesign --sign "$IDENTITY" --timestamp --identifier inco.sharedocs.dmg "$DMG"
rm -rf build/dmg
echo "$DMG is signed. Next: make notarize"
