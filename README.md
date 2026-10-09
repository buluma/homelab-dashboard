# Heimdal

A native Swift 6 macOS homelab dashboard with a collapsible sidebar, Overview and Services sections, Settings, and a health panel in the menu bar. Built with SwiftUI and Apple's native Liquid Glass. No third-party dependencies.

Developed from the [Liquid Glass demo](https://github.com/buluma/liquid-glass), which remains a separate, minimal UI example.

## Run

Requires macOS 26 or newer and Xcode 26 or newer with its command-line tools selected. Join the tailnet that can reach Heimdal first.

```sh
./scripts/build-app.sh
open dist/Heimdal.app
```

For an optimized build: `./scripts/build-app.sh release`. Open `Package.swift` in Xcode to edit and run the HeimdalDashboard executable scheme. The script produces an ad-hoc signed local app bundle; distribution requires Developer ID signing and notarization.

## Connection

Defaults to Heimdal's existing Prometheus endpoint, `http://100.110.136.4:9091`, and the node exporter instance `node-exporter:9100`. Both are editable in Settings. The app only reads the Prometheus API; no new server component, SSH credentials, or Docker privileges are required. This endpoint is reachable through the private tailnet.

The app bundle permits HTTP only for Heimdal's IP and MagicDNS name (`shadownet.tailb95e.ts.net`). Use HTTPS for other hosts, or add a deliberate host-specific exception in the build script. TLS certificate validation remains enabled. See Apple's [ATS domain exception documentation](https://developer.apple.com/documentation/bundleresources/information-property-list/nsapptransportsecurity/nsexceptiondomains).

Host queries are scoped to `job="node-exporter"` and the selected instance. Containers use `job="cadvisor"`. If your monitoring job names differ, adjust `MetricsQueries` in `PrometheusClient.swift`. Changing the endpoint clears the old snapshot before reconnecting. Dashboard quick links use the endpoint's host and Heimdal's existing application ports.

## Features

- **Overview:** CPU, memory, root disk, network rates, uptime, one hour of CPU/memory history, active alerts, and connection/alert changes during this app session.
- **Services:** Prometheus target scrape health, cAdvisor container observations with CPU/memory usage, search, and quick links to Grafana, Portainer, Immich, Rollcall, TGDL, Redmine Dashboard, and Ollama Web UI.
- **Settings:** endpoint, node instance, polling every 15–120 seconds, disk warning threshold, appearance, accent, clear glass for the Overview dashboard link, and tray visibility. Saved locally using UserDefaults.
- **Menu bar:** overall health, metrics, alerts, navigation, refresh, Settings, and Quit. Polling continues when the main window is closed.
- **Native controls:** sidebar collapse, glass buttons, and an animated Grafana link revealed by the Dashboards button. The animation respects Reduce Motion; SwiftUI handles the material's accessibility behavior.
- **Keyboard:** ⌘1 Overview, ⌘2 Services, ⌘R refresh, ⌘, Settings.

## What health means

A target marked **Up** means Prometheus recently scraped its metrics successfully. It does not mean every feature of that application is healthy. A container marked **Observed** means cAdvisor reported it in the last 90 seconds; Docker health check status is not available here. Container CPU percentage is relative to one CPU core and can exceed 100%.

CPU and network rates use five-minute averages. Network rates sum interfaces excluding loopback, Docker bridges, and veth devices; traffic may include both physical and Tailscale interfaces. Disk usage is computed from space available to ordinary processes, so it includes reserved filesystem space and may differ slightly from `df`.

After a failed refresh the app retains the last snapshot and marks it unavailable. Missing metrics render as `—`; stale targets render as Unknown. No successful snapshot is reported as healthy when the configured host or container exporter is unavailable. History refreshes every two minutes, separately from current readings. Activity is kept in memory for this session (up to 50 events); the chart's history comes from Prometheus.

This version displays alerts in the app and tray. It does not send system notifications or restart services. Scrape URLs and scrape error text are deliberately excluded from the decoded target model because they can contain access tokens.

## Validate

```sh
swift test
# Includes a read-only smoke test against Heimdal's live API:
HEIMDAL_LIVE_TEST=1 swift test
```

Tests cover decoding, non-finite samples, ambiguous hosts, container resource joins, stale target status, endpoint validation, API errors, and retaining a snapshot after an HTTP failure while marking it unavailable.
