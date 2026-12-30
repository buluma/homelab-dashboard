# Homelab Dashboard

A native Swift 6 macOS homelab dashboard with a collapsible sidebar, Fleet, Overview and Services sections, Settings, and a health panel in the menu bar. It runs as a menu bar app without a Dock icon; use Fleet, Overview or Services in the menu bar panel to open the main window. Built with SwiftUI and Apple's native Liquid Glass. No third-party dependencies.

Developed from the [Liquid Glass demo](https://github.com/buluma/liquid-glass), which remains a separate, minimal UI example.

## Run

Requires macOS 26 or newer and Xcode 26 or newer with its command-line tools selected. Join your tailnet first.

```sh
./scripts/build-app.sh
open "dist/Homelab Dashboard.app"
```

For an optimized build: `./scripts/build-app.sh release`. Open `Package.swift` in Xcode to edit and run the HomelabDashboard executable scheme. The script produces an ad-hoc signed app bundle, which permits execution on Apple silicon. `./scripts/install-local.sh` builds, signs and installs the app in Applications. Releases are self-signed, without Developer ID signing or notarization, as requested. See [Signing](docs/releases.md#signing).

## Validate

```sh
swift test
# Includes read-only smoke tests against all four built-in hosts:
HOMELAB_LIVE_TEST=1 swift test
```

The live run also reads a few log lines from `node-exporter` on each host over SSH. It never restarts anything. To exercise a real restart, name one container explicitly: `HOMELAB_LIVE_RESTART="Heimdal:container-name" swift test --filter liveRestartOfNamedContainer`.

## Documentation

- [Hosts & connection](docs/hosts.md): built-in hosts, adding profiles, targets and network permissions
- [Features](docs/features.md): fleet, overview, services, settings, menu bar and keyboard shortcuts
- [Container logs & restart](docs/container-logs-restart.md): SSH setup, shared connections and recommended `~/.ssh/config`
- [Container stopped alert](docs/container-stopped-alert.md)
- [What health means](docs/health-and-alerts.md): metric definitions and alert behavior
- [Tests](docs/testing.md)
- [Releases and updates](docs/releases.md)
- [Pi-hole exporter repair](docs/pihole-exporter.md)

## License

Homelab Dashboard is available under the [MIT License](LICENSE).
