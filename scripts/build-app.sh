#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
configuration="${1:-debug}"
version="$(cat VERSION)"
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then echo "Invalid VERSION" >&2; exit 1; fi
case "$configuration" in debug|release) ;; *) echo "Usage: $0 [debug|release]" >&2; exit 1 ;; esac
swift build -c "$configuration"
binary_dir="$(swift build -c "$configuration" --show-bin-path)"
app="dist/Homelab Dashboard.app"
# Start from an empty bundle so nothing from an earlier build is signed and shipped with this one.
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
mkdir -p "$app/Contents/Resources"
cp "$binary_dir/HomelabDashboard" "$app/Contents/MacOS/HomelabDashboard"
cp Assets/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>HomelabDashboard</string>
<key>CFBundleIdentifier</key><string>space.opsio.heimdal-dashboard</string>
<key>CFBundleName</key><string>Homelab Dashboard</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
<key>NSLocalNetworkUsageDescription</key><string>Read homelab monitoring metrics over your private network.</string>
<key>NSAppTransportSecurity</key><dict>
<key>NSAllowsLocalNetworking</key><true/>
<key>NSExceptionDomains</key><dict>
<key>100.64.0.0/10</key><dict>
<key>NSExceptionAllowsInsecureHTTPLoads</key><true/>
</dict>
<key>fd7a:115c:a1e0::/48</key><dict>
<key>NSExceptionAllowsInsecureHTTPLoads</key><true/>
</dict>
<key>tailb95e.ts.net</key><dict>
<key>NSIncludesSubdomains</key><true/>
<key>NSExceptionAllowsInsecureHTTPLoads</key><true/>
</dict>
</dict>
</dict>
</dict></plist>
PLIST
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $version" "$app/Contents/Info.plist"
# Ad-hoc signing allows execution on Apple silicon; there is no Developer ID or notarization. An ad-hoc signature
# differs for every build, so macOS forgets granted permissions on each update. A named identity keeps them, and uses
# the hardened runtime so another process cannot inject code and borrow them.
identity="${SIGN_IDENTITY:--}"
sign_flags=(--force)
if [[ "$identity" != "-" ]]; then sign_flags+=(--options runtime); fi
codesign "${sign_flags[@]}" --sign "$identity" "$app"
echo "Built: $app (signed by $identity)"
