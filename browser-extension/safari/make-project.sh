#!/usr/bin/env bash
# Wraps the extension in the small Mac app that Safari requires, in build/safari-extension.
# The code is the Chromium version's; only the manifest differs.
set -euo pipefail
cd "$(dirname "$0")/../.."
stage=build/safari-extension
rm -rf "$stage"
mkdir -p "$stage/source"
cp -R browser-extension/chromium/. "$stage/source/"
cp browser-extension/safari/manifest.json "$stage/source/manifest.json"
xcrun safari-web-extension-converter "$stage/source" --project-location "$stage" --app-name "Haulen for Safari" \
  --bundle-identifier io.github.dbarobin.haulen.safari --macos-only --copy-resources --no-open --no-prompt
# The converter names the app after its title, but Safari needs the extension's identifier to start with the app's.
find "$stage" -path "*.xcodeproj/project.*" -type f -exec perl -pi -e 's/io\.github\.dbarobin\.haulen\.Haulen-for-Safari/io.github.dbarobin.haulen.safari/g' {} +
echo "Open the project in $stage"
