#!/bin/bash
# Builds the Release app and signs it.
#
#   scripts/release.sh             build and sign into build/release/
#   scripts/release.sh --install   also copy it to /Applications
#
# Set GENIE_MAGICCLEAN_SIGN_IDENTITY to a "Developer ID Application: ..." identity from your
# keychain. Without it the app is signed ad hoc, which runs on this Mac only.
set -euo pipefail
cd "$(dirname "$0")/.."

IDENTITY="${GENIE_MAGICCLEAN_SIGN_IDENTITY:--}"
command -v xcodegen >/dev/null || { echo "xcodegen missing: brew install xcodegen"; exit 1; }
xcodegen generate >/dev/null

xcodebuild -project GenieMagicClean.xcodeproj -scheme GenieMagicClean -configuration Release \
  -derivedDataPath build CODE_SIGN_IDENTITY="-" build | grep -E "error:|BUILD" || true

APP="build/Build/Products/Release/Genie MagicClean.app"
[ -d "$APP" ] || { echo "build failed"; exit 1; }
rm -rf build/release && mkdir -p build/release
cp -R "$APP" build/release/
APP="build/release/Genie MagicClean.app"

codesign --force --deep --options runtime --timestamp=none --sign "$IDENTITY" "$APP"
codesign --verify --deep --strict "$APP"
echo "signed: $(codesign -dv "$APP" 2>&1 | grep -E "^Authority|^Signature" | head -1)"

if [ "${1:-}" = "--install" ]; then
  rm -rf "/Applications/Genie MagicClean.app"
  cp -R "$APP" /Applications/
  echo "installed: /Applications/Genie MagicClean.app"
fi
