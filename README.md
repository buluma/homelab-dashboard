# Homelab Dashboard

A native Swift 6 macOS homelab dashboard with a collapsible sidebar, Fleet, Overview and Services sections, Settings, and a health panel in the menu bar. Built with SwiftUI and Apple's native Liquid Glass. No third-party dependencies.

Developed from the [Liquid Glass demo](https://github.com/buluma/liquid-glass), which remains a separate, minimal UI example.

## Run

Requires macOS 26 or newer and Xcode 26 or newer with its command-line tools selected. Join your tailnet first.

```sh
./scripts/build-app.sh
open "dist/Homelab Dashboard.app"
```

For an optimized build: `./scripts/build-app.sh release`. Open `Package.swift` in Xcode to edit and run the HomelabDashboard executable scheme. The script produces an ad-hoc signed app bundle. Releases are distributed without Developer ID signing or notarization, as requested; the ad-hoc signature permits execution on Apple silicon.

## Hosts & connection

Heimdal remains the initial selected host, using `http://100.110.136.4:9091`, node instance `node-exporter:9100`, and container instance `cadvisor:8080`. Existing single-host connection settings are migrated automatically into this profile. Controller and Pi-hole both display their own Pi-hole statistics through their local exporters and are also included, using their existing Prometheus servers:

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

Monitoring only reads the Prometheus API; no server agent is required. Container logs and restart are optional and need an SSH target on the host profile (see Container logs & restart). HTTP permissions are limited to Tailscale's IPv4/IPv6 ranges and this tailnet's MagicDNS domain (`tailb95e.ts.net`). Use HTTPS outside the tailnet, or add a deliberate host-specific exception in the build script. TLS certificate validation remains enabled. See Apple's [ATS domain exception documentation](https://developer.apple.com/documentation/bundleresources/information-property-list/nsapptransportsecurity/nsexceptiondomains).

## Features

- **Navigation:** toolbar Back/Forward arrows and ⌘[ / ⌘] restore both page and host. History lasts for the current session; a new selection after going back clears forward history.
- **Fleet:** all hosts on one page, with CPU/memory/disk readings, explicit freshness, categorized alerts, and a shortcut to each host. Fleet Refresh refreshes all hosts concurrently.
- **Pi-hole:** query totals, blocked queries and percentage, plus API-reported blocking status from the `pihole` exporter. Missing or stale statistics stay unknown and do not imply DNS is down. Configure exact Pi-hole exporter job/instance labels in the host editor; the existing Pi-hole profile is migrated once.
- **Disk trends:** seven days of retained root-disk history, an alert threshold line, growth/recovery rate, and approximate time to capacity. At least one hour and three samples are required for estimates. History refreshes every ten minutes and never replaces current readings after a failed history request.

- **Container logs & restart:** on hosts with an SSH target, each container row in Services has Logs and Restart buttons. Logs open a live, filterable `docker logs --follow` view of the newest 500 lines (5000 kept in memory), resumable after a dropped connection without repeating lines. Restart runs `docker restart` after a confirmation naming the host and container, with an extra warning for containers whose restart is disruptive (reverse proxies, Pi-hole, Portainer, Vaultwarden, Tailscale, databases; exporters are exempt). A restart that gets no answer within 60 seconds is stopped and reported as timed out; the command may still have run. With an SSH target, Services also lists stopped containers from `docker ps -a` (state shown instead of Observed/Stale, and Restart starts them). That list refreshes over SSH only while the Services page is open (and on ⌘R there), and cAdvisor supplies CPU and memory. If Docker's list cannot be read, the page falls back to cAdvisor only and says why. Per-container stopped alerts can be muted for one hour, until it stops and a newer fresh observation confirms it is running again, or indefinitely; mutes are saved per host and container, hide that alert from fleet health and notifications, and can be lifted from the row.
- **Overview:** CPU, memory, root disk, network rates, uptime, one hour of CPU/memory history, active alerts, and connection/alert changes during this app session.
- **Services:** Prometheus target scrape health, cAdvisor container observations with CPU/memory usage, search, and quick links to Grafana, Portainer, Immich, Rollcall, TGDL, Redmine Dashboard, and Ollama Web UI.
- **Container sorting:** click Name, CPU, Memory, or State to sort; click the same header again to reverse. CPU and memory start highest first, missing readings stay last, and State starts with stopped/stale containers. The selected order continues through searches, refreshes, and host changes while Services remains open.
- **Collapsible sections:** Prometheus targets and Containers start collapsed on entering Services. Their summaries stay visible while collapsed or expanded; use each disclosure arrow to show or hide its details independently.
- **Settings:** add/edit/remove host profiles and exporter selectors, polling every 15–120 seconds, disk warning threshold, optional change notifications, appearance, accent, clear glass for the Overview dashboard link, and tray visibility. Profiles, selected host, and global display/update preferences are saved locally using UserDefaults.
- **Menu bar:** fleet health, individual host status, selected-host metrics and alerts, navigation, refresh, Settings, and Quit. Polling continues when the main window is closed.
- **Frosted window:** the main dashboard uses a native translucent backdrop with lightly tinted cards in light and dark mode. macOS Reduce Transparency replaces the backdrop and card fills with solid surfaces.
- **Native controls:** sidebar collapse, glass buttons, and an animated Grafana link revealed by the Dashboards button. The animation respects Reduce Motion; SwiftUI handles the material's accessibility behavior.
- **Keyboard:** ⌘0 Fleet, ⌘1 Overview, ⌘2 Services, ⌘R refresh, ⌘, Settings.

## Container logs & restart

Set **SSH target** in the host editor (`host`, `user@host`, or an alias from `~/.ssh/config`). The app runs your system `/usr/bin/ssh` non-interactively (`BatchMode`, 8 second connect timeout), so keys, `ProxyCommand` and `known_hosts` come from your own setup and the app stores no credentials. The remote user needs access to the Docker socket. Built-in targets are `heimdal` (an alias), `pi@100.117.132.92` (Controller), and `pi@100.75.249.92` (Pi-hole). Existing saved profiles receive these once, unless you already set one. Leave the field blank to keep a host read-only.

Connections are shared: the first ssh call to a host opens a connection (OpenSSH ControlMaster) and later calls reuse it for 120 seconds after their last use, so polling skips the handshake. On a LAN a reused call took about 0.05 seconds against 0.3 seconds cold; over a slower link the saving is larger. Control sockets live in `~/.ssh/homelab-dashboard`, which is created private to you (`0700`). If that directory cannot be made safe (a symlink, owned by someone else, or a path too long for a unix socket) the app silently opens a fresh connection each time. A reused connection keeps the route it was opened on, so after you change networks the next call may fail once, until ssh notices the dead link (about 45 seconds) and the app reconnects. Turn sharing off with `defaults write space.opsio.heimdal-dashboard shareSSHConnections -bool NO`.

### Recommended `~/.ssh/config`

Giving each host an alias keeps its address in one place and lets you set the SSH target to the alias instead of `user@ip`. The Heimdal entry is the existing LAN-first route with a Tailscale fallback.

```
Host heimdal
    User heimdal
    IdentityFile ~/.ssh/id_rsa
    IdentitiesOnly yes
    ServerAliveInterval 60
    ServerAliveCountMax 3
    ProxyCommand bash -c 'nc -z -w2 10.0.0.211 22 2>/dev/null && exec nc 10.0.0.211 22 || exec nc 100.110.136.4 22'

Host controller
    HostName 100.117.132.92
    User pi
    IdentityFile ~/.ssh/id_rsa
    IdentitiesOnly yes
    ServerAliveInterval 60
    ServerAliveCountMax 3

Host pi-hole
    HostName 100.75.249.92
    User pi
    IdentityFile ~/.ssh/id_rsa
    IdentitiesOnly yes
    ServerAliveInterval 60
    ServerAliveCountMax 3

Host *
    HashKnownHosts yes
```

- `IdentitiesOnly yes` stops ssh from offering every key in the agent first, which servers count against a small attempt limit ("Too many authentication failures"). It still uses `~/.ssh/id_rsa`.
- `HashKnownHosts yes` stores new `known_hosts` entries hashed, so the file no longer lists your hostnames in plain text. `ssh-keygen -F <host>` still finds them.
- A key with no passphrase is what makes the app's non-interactive mode work today. If you add a passphrase, also set `AddKeysToAgent yes` and `UseKeychain yes`, or the app will report that the key was rejected.
- Choose a `Host` pattern with care: the first matching block wins for each option, so keep specific hosts above `Host *`.

The host key must already be trusted. If it is not, the app reports it instead of connecting: run `ssh <target>` once in Terminal, check the fingerprint, and retry. Container names and SSH targets are validated before they reach a command line (a target cannot start with `-`; a name must match Docker's own alphabet). Remote Docker 20.10 and newer are supported.

## Container stopped alert

A container that cAdvisor saw running and then stops reporting raises a **Container** alert (`grafana stopped unexpectedly, last seen 4 minutes ago`) once it has been missing for 90 seconds, so a restart or one missed scrape stays quiet. It uses cAdvisor over Prometheus, so it works in the background with no SSH and no Services page open. It resolves when the container reports again and uses the same alert, tray and notification paths as the others.

- Only containers seen running during this session count. One that was already down when the app started is not an alert, and the first snapshot is a baseline.
- Restarting through the app suppresses new stop alerts while restarting and for 3 minutes from the attempt. A failed attempt removes that exemption. An existing stopped-container alert stays active until cAdvisor observes the container running again.
- Without fresh cAdvisor data the alert is neither raised nor cleared, since nothing can show whether the container is back.
- A container you stop on purpose, for example in Portainer, alerts until it returns or you mute its alert. Expired mutes can alert again after fresh container data confirms it is still stopped. Muting does not report a recovery. Containers that stop reporting remain in Services so their mute controls stay available even without SSH inventory.
- A container removed and recreated under a new name leaves the old name alerting until the app restarts.

## What health means

A target marked **Up** means Prometheus recently scraped its metrics successfully. It does not mean every feature of that application is healthy. A container marked **Observed** means cAdvisor reported it in the last 90 seconds; Docker health check status is not available here. Container CPU percentage is relative to one CPU core and can exceed 100%.

CPU and network rates use five-minute averages. Network rates sum interfaces excluding loopback, Docker bridges, and veth devices; traffic may include both physical and Tailscale interfaces. Disk usage is computed from space available to ordinary processes, so it includes reserved filesystem space and may differ slightly from `df`.

After a failed refresh the app retains the last snapshot and marks it unavailable. Missing metrics render as `—`; stale targets render as Unknown. No successful snapshot is reported as healthy when the configured host or container exporter is unavailable. History refreshes every two minutes, separately from current readings. Activity is kept in memory for this session (up to 50 events); the chart's history comes from Prometheus.

Alerts are categorized as Connection, Monitoring, Scrape, Resource, DNS, or Container. CPU and memory alert at 90%; disk uses the selected threshold. Resource alerts clear two percentage points below their threshold to reduce flapping. Stable alert IDs prevent changing percentages from producing repeated activity or notifications. An unavailable source cannot establish resource/DNS recovery. The first snapshot is a notification baseline, not a notification burst.

System notifications are off by default. Enable them in Settings and allow the macOS permission prompt. New and resolved alerts then produce one notification per host change batch; unchanged alerts are quiet. Failed delivery/denied permission is shown in Settings. Notifications from the bare Swift executable are disabled; use the built app bundle. The app restarts a container only when you press Restart and confirm. Scrape URLs and scrape error text are deliberately excluded from the decoded target model because they can contain access tokens.

## Validate

```sh
swift test
# Includes read-only smoke tests against all three built-in hosts:
HOMELAB_LIVE_TEST=1 swift test
```

The live run also reads a few log lines from `node-exporter` on each host over SSH. It never restarts anything. To exercise a real restart, name one container explicitly: `HOMELAB_LIVE_RESTART="Heimdal:container-name" swift test --filter liveRestartOfNamedContainer`.

Tests cover SSH target and container name validation, exact `ssh` command lines, error mapping, log buffering and resume, restart state, profile migration/persistence, host isolation, shared-server exporter scoping, unselected-host failures in fleet status, decoding, non-finite samples, ambiguous hosts, container resource joins, stale target status, endpoint validation, API errors, and retaining a snapshot after an HTTP failure while marking it unavailable.

## Unsigned releases and updates

`VERSION` is the source of bundle/release version metadata. `./scripts/package-release.sh` builds an optimized bundle, checks the icon and signature, and produces `dist/releases/Homelab-Dashboard-<version>-macos-<architecture>.zip` plus its SHA-256 checksum. The build workflow tests and packages both Apple silicon and Intel on macOS 26. A `v<VERSION>` tag publishes both ZIPs and checksums to GitHub Releases after both builds pass; mismatched tags fail.

Extract the matching ZIP and drag the app into Applications. These releases have no Developer ID signature or notarization (only an ad-hoc signature). Downloaded builds may require allowing the app in macOS Privacy & Security. Use Settings → Releases & updates to check and install a newer release manually. Automatic installation is not included. Repository visibility remains private; downloads require your GitHub access.

## Pi-hole exporter repair

The Pi-hole host had a commented-out exporter service targeting a retired LAN address. Its Compose file was backed up and only `pihole-exporter` was restored, pinned to `ekofr/pihole-exporter:v1.2.0`, pointed at the existing Pi-hole API, and attached to the existing Compose network. No exporter port was published; the existing Prometheus target `pihole-exporter:9617` now scrapes internally. Pi-hole and DNS were not restarted. The app reads aggregate Prometheus metrics and does not collect domain or client histories.
