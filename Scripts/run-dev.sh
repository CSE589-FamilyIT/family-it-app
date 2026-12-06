#!/bin/zsh
# Build and launch Mamo without Xcode (Command Line Tools only).
# For UI iteration. Release builds still go through Xcode / release.sh.
#
#   Scripts/run-dev.sh            build + launch
#   Scripts/run-dev.sh --no-open  build only
set -euo pipefail

ROOT="${0:A:h:h}"
OUT="$ROOT/.build/dev"
APP="$OUT/Mamo.app"
BIN_NAME="FamilyIT"

cd "$ROOT"

# Quit a running dev copy so the new build replaces it.
pkill -x "$BIN_NAME" 2>/dev/null || true

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "Compiling…"
swiftc -swift-version 6 -default-isolation MainActor \
  -target "$(uname -m)-apple-macosx14.0" -parse-as-library -Onone -g \
  $(find FamilyIT/App FamilyIT/Views FamilyIT/Models FamilyIT/Services -name '*.swift') \
  -o "$APP/Contents/MacOS/$BIN_NAME"

# Info.plist with Xcode's build variables filled in.
sed -e 's/$(DEVELOPMENT_LANGUAGE)/en/' \
    -e "s/\$(EXECUTABLE_NAME)/$BIN_NAME/" \
    -e 's/$(PRODUCT_BUNDLE_IDENTIFIER)/com.familyit.FamilyIT/' \
    -e 's/$(PRODUCT_BUNDLE_PACKAGE_TYPE)/APPL/' \
    -e 's/$(MARKETING_VERSION)/1.0/' \
    -e 's/$(CURRENT_PROJECT_VERSION)/1/' \
    FamilyIT/Resources/Info.plist > "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP/Contents/Info.plist" >/dev/null

cp FamilyIT/Resources/familyit_voice_server.py "$APP/Contents/Resources/"

# App icon: build an .icns from the asset catalog PNGs (actool needs Xcode).
ICONSET="$OUT/AppIcon.iconset"
SRC=FamilyIT/Resources/Assets.xcassets/AppIcon.appiconset
rm -rf "$ICONSET"; mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  cp "$SRC/Icon$s.png" "$ICONSET/icon_${s}x${s}.png"
  d=$((s * 2)); [[ -f "$SRC/Icon$d.png" ]] && cp "$SRC/Icon$d.png" "$ICONSET/icon_${s}x${s}@2x.png"
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns" 2>/dev/null || true

# Ad-hoc sign with the app's entitlements. Ad-hoc signatures change every
# build, so macOS may ask for mic/Accessibility permission again.
codesign --force --sign - --entitlements FamilyIT/Resources/FamilyIT.entitlements "$APP"

echo "Built $APP"
[[ "${1:-}" == "--no-open" ]] || open "$APP"
