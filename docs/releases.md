# Releases and updates

`VERSION` is the source of bundle/release version metadata. `./scripts/package-release.sh` builds an optimized bundle, checks the icon and signature, and produces `dist/releases/Homelab-Dashboard-<version>-macos-<architecture>.zip` plus its SHA-256 checksum. The build workflow tests and packages both Apple silicon and Intel on macOS 26. A `v<VERSION>` tag publishes both ZIPs and checksums to GitHub Releases after both builds pass; mismatched tags fail. If a release for that tag already exists, for example one created in the GitHub UI, the workflow adds the files to it and sets its title and notes from `RELEASE_NOTES.md` instead of failing.

Extract the matching ZIP and drag the app into Applications. These releases are self-signed, with no Developer ID signature or notarization. Downloaded builds may require allowing the app in macOS Privacy & Security. Use Settings → Releases & updates to check and install a newer release manually. Automatic installation is not included. Repository visibility remains private; downloads require your GitHub access.

## Opening a downloaded build

macOS marks files downloaded from the internet with a quarantine attribute. Because these releases are not notarized, Gatekeeper may refuse to open the app, or report it as damaged. You can allow it once in System Settings → Privacy & Security, or clear the attributes from Terminal after moving the app into Applications:

```sh
xattr -cr "/Applications/Homelab Dashboard.app"
```

`xattr -cr` recursively removes every extended attribute from the app bundle, including `com.apple.quarantine`, so Gatekeeper stops checking it. It does not change the app's code or its signature. Run it only on a build you downloaded from this repository's releases, and verify the download first. In the folder holding the ZIP and its `.sha256` file:

```sh
shasum -a 256 -c Homelab-Dashboard-<version>-macos-<architecture>.zip.sha256
```

To clear only the quarantine flag and leave other attributes alone, use `xattr -dr com.apple.quarantine "/Applications/Homelab Dashboard.app"` instead.

## Signing

macOS ties permissions such as local network access to an app's signature. Releases and local installs are signed with the same self-signed "Homelab Dashboard Signing" identity, so updates keep the permissions you granted. Moving from an ad-hoc signed version (1.8.2 or earlier) changes the signature, so macOS may ask one more time.

`./scripts/create-signing-identity.sh` creates the identity once, in the login keychain, and stores the same one in the `SIGNING_IDENTITY_P12` and `SIGNING_IDENTITY_PASSWORD` Actions secrets. Tag builds fail without them. Other builds use a throwaway identity through the same `scripts/import-signing-identity.sh`. The identity belongs to this app only, so a leak from another repository cannot be used to sign it.

`./scripts/install-local.sh` builds, signs, installs and starts the app from a checkout. Local builds are not quarantined, so they need no `xattr` step.
