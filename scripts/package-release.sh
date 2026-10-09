#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
version="$(cat VERSION)"
architecture="$(uname -m)"
if [[ -n "${RELEASE_TAG:-}" && "$RELEASE_TAG" != "v$version" ]]; then
    echo "Tag must match VERSION (v$version)." >&2
    exit 1
fi
./scripts/build-app.sh release
app="dist/Homelab Dashboard.app"
codesign --verify --deep --strict "$app"
actual_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"
[[ "$actual_version" == "$version" ]]
[[ "$(lipo -archs "$app/Contents/MacOS/HomelabDashboard")" == "$architecture" ]]
artifact="Homelab-Dashboard-$version-macos-$architecture.zip"
mkdir -p dist/releases
ditto -c -k --sequesterRsrc --keepParent "$app" "dist/releases/$artifact"
unzip -tq "dist/releases/$artifact"
(cd dist/releases && shasum -a 256 "$artifact" > "$artifact.sha256")
echo "Packaged: dist/releases/$artifact (no Developer ID signing or notarization)"
