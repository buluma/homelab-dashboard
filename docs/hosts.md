# Hosts & connection

Heimdal remains the initial selected host, using `http://100.110.136.4:9091`, node instance `node-exporter:9100`, and container instance `cadvisor:8080`. Existing single-host connection settings are migrated automatically into this profile. Controller and Pi-hole both display their own Pi-hole statistics through their local exporters and are also included, using their existing Prometheus servers. Huginn, the Pi 5 that runs hp, is included with its own Prometheus server and has no Pi-hole statistics:

| Host | Prometheus | Node exporter job | cAdvisor job / instance |
| --- | --- | --- | --- |
| Heimdal | `http://100.110.136.4:9091` | `node-exporter` | `cadvisor` / `cadvisor:8080` |
| Controller | `http://100.117.132.92:9091` | `ctrl-node-exporter` | `ctrl-cadvisor` / `cadvisor:8080` |
| Pi-hole (raspi4) | `http://100.75.249.92:9091` | `node-exporter` | `cadvisor` / `10.0.0.198:8080` |
| Huginn | `http://100.105.155.121:9090` | `raspberrypi` | `cadvisor` / `cadvisor:8080` |

All four use node instance `node-exporter:9100` on their respective servers. These labels were verified against the live APIs. Controller, Pi-hole and Huginn are seeded once into existing saved settings; deleting them later does not make them reappear. Existing selection and preferences are preserved. The bundle identifier remains stable across the app rename for preference continuity.

Each built-in profile shows its endpoint's full scrape-target list. A down Pi-hole metrics exporter is reported as a scrape alert; it does not imply that DNS service itself is down. Host and container metrics remain separate from that target.

In **Settings → Add host**, enter a name, Prometheus URL, and the exact node exporter job/instance labels from Prometheus targets. Add a cAdvisor job/instance if available; leave its instance empty for a host without container monitoring. Profiles can share one Prometheus endpoint while selecting distinct exporters, or use separate servers.

Switch hosts using the sidebar or toolbar. Each host polls independently and retains its own snapshot, history, errors, and activity while you view another host. The menu bar icon reflects the worst host status, and its panel lists every host. Editing a profile reconnects only that host. Remove is disabled when only one profile remains.

New profiles show only their configured node and container scrape targets. Enable **Show all targets on this Prometheus server** if you want the endpoint's complete target list (as on the built-in profiles). Health then includes every displayed target. Queries always select exact job/instance labels, including cAdvisor, so identically named containers on different hosts are not merged.

Controller has links for Grafana, Portainer, Pi-hole Admin, and Uptime Kuma. Pi-hole has its own admin link. Huginn has links for Grafana and hp. Per-host custom dashboard links can be added, edited, and removed in the host editor. Heimdal's application shortcuts are enabled on its profile. Other profiles can opt into these ports and specify a separate dashboard host when using a shared Prometheus server; otherwise the dashboard address defaults to the Prometheus host. The app also checks each of these addresses over HTTP (see [What health means](health-and-alerts.md)). A link whose service has been retired from its alert is not checked and is hidden from the shortcuts until it is restored in Settings.

Monitoring only reads the Prometheus API; no server agent is required. Container logs and restart are optional and need an SSH target on the host profile (see [Container logs & restart](container-logs-restart.md)). HTTP permissions are limited to Tailscale's IPv4/IPv6 ranges and this tailnet's MagicDNS domain (`tailb95e.ts.net`). Use HTTPS outside the tailnet, or add a deliberate host-specific exception in the build script. TLS certificate validation remains enabled. See Apple's [ATS domain exception documentation](https://developer.apple.com/documentation/bundleresources/information-property-list/nsapptransportsecurity/nsexceptiondomains).
