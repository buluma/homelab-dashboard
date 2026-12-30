#!/bin/bash
set -euo pipefail
# Builds an optimized app for this Mac, installs it and starts it. It is signed with the same identity as the releases,
# so macOS keeps its permissions. A local build is never quarantined, so there is nothing to clear with xattr.
# INSTALL_DIR defaults to /Applications.
cd "$(dirname "$0")/.."
name="Homelab Dashboard.app"
installed="${INSTALL_DIR:-/Applications}/$name"
executable="$installed/Contents/MacOS/HomelabDashboard"

if [[ -z "${SIGN_IDENTITY:-}" ]]; then
    if security find-certificate -c "Homelab Dashboard Signing" > /dev/null 2>&1; then
        SIGN_IDENTITY="Homelab Dashboard Signing"
    else
        echo "Warning: no \"Homelab Dashboard Signing\" identity, so macOS will ask for permissions again." >&2
        SIGN_IDENTITY="-"
    fi
fi
export SIGN_IDENTITY

./scripts/build-app.sh release
codesign --verify --deep --strict "dist/$name"

pkill -f "$executable" || true
for _ in {1..40}; do pgrep -f "$executable" > /dev/null || break; sleep 0.25; done
if pgrep -f "$executable" > /dev/null; then echo "Homelab Dashboard did not quit. Nothing was replaced." >&2; exit 1; fi

mkdir -p "$(dirname "$installed")"
rm -rf "$installed"
ditto "dist/$name" "$installed"
codesign --verify --deep --strict "$installed"
if [[ "${LAUNCH:-1}" == "1" ]]; then open "$installed"; fi
echo "Installed: $installed"
