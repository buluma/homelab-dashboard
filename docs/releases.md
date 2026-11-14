# Unsigned releases and updates

`VERSION` is the source of bundle/release version metadata. `./scripts/package-release.sh` builds an optimized bundle, checks the icon and signature, and produces `dist/releases/Homelab-Dashboard-<version>-macos-<architecture>.zip` plus its SHA-256 checksum. The build workflow tests and packages both Apple silicon and Intel on macOS 26. A `v<VERSION>` tag publishes both ZIPs and checksums to GitHub Releases after both builds pass; mismatched tags fail. If a release for that tag already exists, for example one created in the GitHub UI, the workflow adds the files to it and sets its title and notes from `RELEASE_NOTES.md` instead of failing.

Extract the matching ZIP and drag the app into Applications. These releases have no Developer ID signature or notarization (only an ad-hoc signature). Downloaded builds may require allowing the app in macOS Privacy & Security. Use Settings → Releases & updates to check and install a newer release manually. Automatic installation is not included. Repository visibility remains private; downloads require your GitHub access.

## Opening a downloaded build

macOS marks files downloaded from the internet with a quarantine attribute. Because these releases are not notarized, Gatekeeper may refuse to open the app, or report it as damaged. You can allow it once in System Settings → Privacy & Security, or clear the attributes from Terminal after moving the app into Applications:

```sh
xattr -cr "/Applications/Homelab Dashboard.app"
```

`xattr -cr` recursively removes every extended attribute from the app bundle, including `com.apple.quarantine`, so Gatekeeper stops checking it. It does not change the app's code or its ad-hoc signature. Run it only on a build you downloaded from this repository's releases, and verify the download first. In the folder holding the ZIP and its `.sha256` file:

```sh
shasum -a 256 -c Homelab-Dashboard-<version>-macos-<architecture>.zip.sha256
```

To clear only the quarantine flag and leave other attributes alone, use `xattr -dr com.apple.quarantine "/Applications/Homelab Dashboard.app"` instead.
