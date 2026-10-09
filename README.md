# Homelab Dashboard

A native Swift 6 macOS homelab dashboard with a collapsible sidebar, Overview and Services sections, Settings, and a health panel in the menu bar. Built with SwiftUI and Apple's native Liquid Glass. No third-party dependencies.

Developed from the [Liquid Glass demo](https://github.com/buluma/liquid-glass), which remains a separate, minimal UI example.

## Run

Requires macOS 26 or newer and Xcode 26 or newer with its command-line tools selected. Join your tailnet first.

```sh
./scripts/build-app.sh
open "dist/Homelab Dashboard.app"
```

For an optimized build: `./scripts/build-app.sh release`. Open `Package.swift` in Xcode to edit and run the HomelabDashboard executable scheme. The script produces an ad-hoc signed local app bundle; distribution requires Developer ID signing and notarization.

## Hosts & connection

Heimdal remains the initial selected host, using `http://100.110.136.4:9091`, node instance `node-exporter:9100`, and container instance `cadvisor:8080`. Existing single-host connection settings are migrated automatically into this profile. Controller and Pi-hole are also included, using their existing Prometheus servers:

| Host | Prometheus | Node exporter job | cAdvisor job / instance |
| --- | --- | --- | --- |
| Heimdal | `http://100.110.136.4:9091` | `node-exporter` | `cadvisor` / `cadvisor:8080` |
| Controller | `http://100.117.132.92:9091` | `ctrl-node-exporter` | `ctrl-cadvisor` / `cadvisor:8080` |
| Pi-hole (raspi4) | `http://100.75.249.92:9091` | `node-exporter` | `cadvisor` / `10.0.0.198:8080` |

All three use node instance `node-exporter:9100` on their respective servers. These labels were verified against the live APIs. Controller and Pi-hole are seeded once into existing saved settings; deleting them later does not make them reappear. Existing selection and preferences are preserved. The bundle identifier remains stable across the app rename for preference continuity.

Each built-in profile shows its endpoint's full scrape-target list. A down Pi-hole metrics exporter is reported as a scrape alert; it does not imply that DNS service itself is down. Host and container metrics remain separate from that target.

In **Settings → Add host**, enter a name, Prometheus URL, and the exact node exporter job/instance labels from Prometheus targets. Add a cAdvisor job/instance if available; leave its instance empty for a host without container monitoring. Profiles can share one Prometheus endpoint while selecting distinct exporters, or use separate servers.

Switch hosts using the sidebar or toolbar. Each host polls independently and retains its own snapshot, history, errors, and activity while you view another host. The menu bar icon reflects the worst host status, and its panel lists every host. Editing a profile reconnects only that host. Remove is disabled when only one profile remains.

New profiles show only their configured node and container scrape targets. Enable **Show all targets on this Prometheus server** if you want the endpoint's complete target list (as on the built-in profiles). Health then includes every displayed target. Queries always select exact job/instance labels, including cAdvisor, so identically named containers on different hosts are not merged.

Controller has links for Grafana, Portainer, Pi-hole Admin, and Uptime Kuma. Pi-hole has its own admin link. Per-host custom dashboard links can be added, edited, and removed in the host editor. Heimdal's application shortcuts are enabled on its profile. Other profiles can opt into these ports and specify a separate dashboard host when using a shared Prometheus server; otherwise the dashboard address defaults to the Prometheus host. These are links, not health probes.

The app only reads the Prometheus API; no server agent, SSH credentials, or Docker privileges are required. HTTP permissions are limited to Tailscale's IPv4/IPv6 ranges and this tailnet's MagicDNS domain (`tailb95e.ts.net`). Use HTTPS outside the tailnet, or add a deliberate host-specific exception in the build script. TLS certificate validation remains enabled. See Apple's [ATS domain exception documentation](https://developer.apple.com/documentation/bundleresources/information-property-list/nsapptransportsecurity/nsexceptiondomains).

## Features

- **Overview:** CPU, memory, root disk, network rates, uptime, one hour of CPU/memory history, active alerts, and connection/alert changes during this app session.
- **Services:** Prometheus target scrape health, cAdvisor container observations with CPU/memory usage, search, and quick links to Grafana, Portainer, Immich, Rollcall, TGDL, Redmine Dashboard, and Ollama Web UI.
- **Settings:** add/edit/remove host profiles and exporter selectors, polling every 15–120 seconds, disk warning threshold, appearance, accent, clear glass for the Overview dashboard link, and tray visibility. Profiles, selected host, and global display/update preferences are saved locally using UserDefaults.
- **Menu bar:** fleet health, individual host status, selected-host metrics and alerts, navigation, refresh, Settings, and Quit. Polling continues when the main window is closed.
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
# Includes read-only smoke tests against all three built-in hosts:
HOMELAB_LIVE_TEST=1 swift test
```

Tests cover profile migration/persistence, host isolation, shared-server exporter scoping, unselected-host failures in fleet status, decoding, non-finite samples, ambiguous hosts, container resource joins, stale target status, endpoint validation, API errors, and retaining a snapshot after an HTTP failure while marking it unavailable.
