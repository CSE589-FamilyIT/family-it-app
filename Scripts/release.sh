#!/usr/bin/env bash
# Builds a Developer ID–signed, notarized Family IT DMG and the update feed (M3).
#
# One-time setup on the release Mac:
#   1. Install a "Developer ID Application" certificate for your team in the login keychain.
#   2. Store notary credentials:  xcrun notarytool store-credentials familyit-notary \
#        --apple-id <apple-id> --team-id <TEAM_ID> --password <app-specific-password>
#
# Usage:
#   TEAM_ID=ABCDE12345 VERSION=1.1 BUILD=12 \
#   DOWNLOAD_BASE_URL=https://mamo.app/download Scripts/release.sh
#
# Output in build/release/: FamilyIT-<version>.dmg and appcast.json. Upload both to
# DOWNLOAD_BASE_URL (appcast.json also to the site root so the app's feed URL finds it).
# Every release MUST use the same team and bundle id, or macOS will drop granted permissions.
set -euo pipefail

: "${TEAM_ID:?Set TEAM_ID to your Apple Developer team id}"
: "${VERSION:?Set VERSION, for example 1.1}"
: "${BUILD:?Set BUILD to an increasing integer}"
: "${DOWNLOAD_BASE_URL:?Set DOWNLOAD_BASE_URL, for example https://mamo.app/download}"
NOTARY_PROFILE="${NOTARY_PROFILE:-familyit-notary}"
NOTES="${NOTES:-Improvements and fixes.}"
MIN_MACOS="${MIN_MACOS:-14.0}"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/build/release"
ARCHIVE="$OUT/FamilyIT.xcarchive"
EXPORT="$OUT/export"
DMG="$OUT/FamilyIT-$VERSION.dmg"
rm -rf "$OUT" && mkdir -p "$OUT"

echo "==> Archiving $VERSION ($BUILD)"
xcodebuild -project "$ROOT/FamilyIT.xcodeproj" -scheme FamilyIT -configuration Release \
  -archivePath "$ARCHIVE" -destination "generic/platform=macOS" \
  DEVELOPMENT_TEAM="$TEAM_ID" CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="Developer ID Application" \
  MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD" ENABLE_HARDENED_RUNTIME=YES \
  OTHER_CODE_SIGN_FLAGS="--timestamp" archive

cat > "$OUT/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>developer-id</string>
  <key>teamID</key><string>$TEAM_ID</string>
  <key>signingStyle</key><string>manual</string>
  <key>signingCertificate</key><string>Developer ID Application</string>
</dict></plist>
PLIST

echo "==> Exporting"
xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$EXPORT" -exportOptionsPlist "$OUT/ExportOptions.plist"
APP="$EXPORT/FamilyIT.app"
codesign --verify --deep --strict --verbose=2 "$APP"

echo "==> Notarizing app"
ditto -c -k --keepParent "$APP" "$OUT/FamilyIT.zip"
xcrun notarytool submit "$OUT/FamilyIT.zip" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$APP"

echo "==> Building DMG"
STAGE="$OUT/dmg"
mkdir -p "$STAGE" && cp -R "$APP" "$STAGE/" && ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "Family IT" -srcfolder "$STAGE" -ov -format UDZO "$DMG"
codesign --sign "Developer ID Application" --timestamp "$DMG"
xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$DMG"
spctl --assess --type open --context context:primary-signature --verbose "$DMG"

echo "==> Writing appcast.json"
cat > "$OUT/appcast.json" <<JSON
{
  "version": "$VERSION",
  "build": "$BUILD",
  "url": "$DOWNLOAD_BASE_URL/FamilyIT-$VERSION.dmg",
  "notes": $(printf '%s' "$NOTES" | python3 -c 'import json,sys; print(json.dumps(sys.stdin.read()))'),
  "minimumSystemVersion": "$MIN_MACOS"
}
JSON

echo "Done: $DMG"
echo "Upload $DMG and $OUT/appcast.json to $DOWNLOAD_BASE_URL, and appcast.json to the site root."
