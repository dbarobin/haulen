#!/usr/bin/env bash
# Builds the release installers in build/out:
#   Haulen-<version>.dmg, Haulen-<version>.zip and SHA256SUMS.txt
#
# Signs ad hoc unless APPLE_SIGNING_IDENTITY names a Developer ID certificate in the keychain.
# With APPLE_ID, APPLE_PASSWORD and APPLE_TEAM_ID set too, it also notarizes.
set -euo pipefail
cd "$(dirname "$0")/.."

version="$(scripts/version.sh)"
identity="${APPLE_SIGNING_IDENTITY:--}"
out=build/out
app=build/release/Build/Products/Release/Haulen.app
rm -rf "$out"
mkdir -p "$out"

xcodegen generate --quiet
xcodebuild -project Haulen.xcodeproj -scheme Haulen -configuration Release -derivedDataPath build/release \
  -destination "generic/platform=macOS" CODE_SIGNING_ALLOWED=NO -quiet build

archs=" $(lipo -archs "$app/Contents/MacOS/Haulen") "
[[ "$archs" == *" arm64 "* && "$archs" == *" x86_64 "* ]] || { echo "not universal: $archs" >&2; exit 1; }

options=(--force --options runtime --sign "$identity")
[[ "$identity" == - ]] || options+=(--timestamp)
codesign "${options[@]}" --entitlements App/Haulen.entitlements "$app"
codesign --verify --deep --strict "$app"

notarize() {
  xcrun notarytool submit "$1" --apple-id "$APPLE_ID" --password "$APPLE_PASSWORD" --team-id "$APPLE_TEAM_ID" --wait
}
notarizing=false
[[ "$identity" == - || -z "${APPLE_ID:-}" ]] || notarizing=true

if $notarizing; then
  ditto -c -k --keepParent "$app" build/notarize.zip
  notarize build/notarize.zip
  xcrun stapler staple "$app"
fi
ditto -c -k --keepParent "$app" "$out/Haulen-$version.zip"

stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
ditto "$app" "$stage/Haulen.app"
ln -s /Applications "$stage/Applications"
hdiutil create -volname "Haulen $version" -srcfolder "$stage" -fs HFS+ -format UDZO -ov -quiet "$out/Haulen-$version.dmg"
if $notarizing; then
  codesign --sign "$identity" --timestamp "$out/Haulen-$version.dmg"
  notarize "$out/Haulen-$version.dmg"
  xcrun stapler staple "$out/Haulen-$version.dmg"
fi

(cd "$out" && shasum -a 256 Haulen-* > SHA256SUMS.txt && cat SHA256SUMS.txt)
