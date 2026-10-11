# Unsigned releases and updates

`VERSION` is the source of bundle/release version metadata. `./scripts/package-release.sh` builds an optimized bundle, checks the icon and signature, and produces `dist/releases/Homelab-Dashboard-<version>-macos-<architecture>.zip` plus its SHA-256 checksum. The build workflow tests and packages both Apple silicon and Intel on macOS 26. A `v<VERSION>` tag publishes both ZIPs and checksums to GitHub Releases after both builds pass; mismatched tags fail.

Extract the matching ZIP and drag the app into Applications. These releases have no Developer ID signature or notarization (only an ad-hoc signature). Downloaded builds may require allowing the app in macOS Privacy & Security. Use Settings → Releases & updates to check and install a newer release manually. Automatic installation is not included. Repository visibility remains private; downloads require your GitHub access.
