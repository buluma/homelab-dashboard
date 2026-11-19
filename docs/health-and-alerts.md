# What health means

A target marked **Up** means Prometheus recently scraped its metrics successfully. It does not mean every feature of that application is healthy. A container marked **Observed** means cAdvisor reported it in the last 90 seconds; Docker health-check status is shown only for containers that define one, and only while the Services page has read the Docker list over SSH; it is not an alert. Container CPU percentage is relative to one CPU core and can exceed 100%.

CPU and network rates use five-minute averages. Network rates sum interfaces excluding loopback, Docker bridges, and veth devices; traffic may include both physical and Tailscale interfaces. Disk usage is computed from space available to ordinary processes, so it includes reserved filesystem space and may differ slightly from `df`.

After a failed refresh the app retains the last snapshot and marks it unavailable. Each host also remembers when it last answered successfully, and shows it as "Last seen …" on its Fleet card, in the menu bar panel and in the Overview header; the time is stored per host and survives relaunches, so a host that is already down when the app starts still shows when it was last reachable ("Never seen" if it never has been). A failed refresh never advances it. Missing metrics render as `—`; stale targets render as Unknown. No successful snapshot is reported as healthy when the configured host or container exporter is unavailable. History refreshes every two minutes, separately from current readings. Activity is kept in memory for this session (up to 50 events); the chart's history comes from Prometheus.

Alerts are categorized as Connection, Monitoring, Scrape, Resource, DNS, Container, or Service. CPU and memory alert at 90% and CPU temperature at 75°C; disk uses the selected threshold. Resource alerts clear two percentage points below their threshold to reduce flapping. Stable alert IDs prevent changing percentages from producing repeated activity or notifications. An unavailable source cannot establish resource/DNS recovery. The first snapshot is a notification baseline, not a notification burst.

System notifications are off by default. Enable them in Settings and allow the macOS permission prompt. New and resolved alerts then produce one notification per host change batch; unchanged alerts are quiet. Failed delivery/denied permission is shown in Settings. Notifications from the bare Swift executable are disabled; use the built app bundle. The app restarts a container only when you press Restart and confirm. Scrape URLs and scrape error text are deliberately excluded from the decoded target model because they can contain access tokens.

## Service checks

Every dashboard link on a host (the built-in application shortcuts or your custom links) is checked with a plain HTTP GET at each poll. The app reads only the response headers, waits at most five seconds, sends no credentials, and ignores cached responses. A service is **up** when it answers with any status below 500, because a login page (401/403) or a moved path (301/404) still shows something is listening. A 5xx response, a refused or timed-out connection, an untrusted certificate, or a name that does not resolve counts as down. One failed check is not an alert: a **Service** alert is raised after two in a row and resolves on the next success. Service alerts are only raised while the host's metrics snapshot is fresh, so a Mac that has lost its network does not report every service as down. An outage never resolves an existing Service alert. Use **Retire service** on an alert to stop checking a retired service; this choice persists across launches and can be reversed under **Retired services** in Settings. Retiring a service does not report it as recovered.

This is a reachability check from this Mac, not proof that every feature works. HTTPS certificates are validated normally, so a service with a self-signed certificate shows as down with "certificate not trusted". Plain HTTP is only allowed to Tailscale addresses (see Hosts & connection).

## Container uptime

The Containers table shows each container's uptime, read from cAdvisor's `container_start_time_seconds`. A container whose uptime keeps resetting is restarting. Stopped containers show no uptime.

## Temperatures

CPU temperature comes from the node exporter's `node_thermal_zone_temp` for the `cpu-thermal` zone, selected with the same exact job and instance labels as the other host metrics. A host whose exporter reports no thermal zone shows `—` and never alerts. The alert is a Resource alert at 75°C (Raspberry Pi firmware starts throttling at 80°C) and clears at 73°C, like the other resource alerts. A missing reading neither raises nor resolves it.

Drive temperatures come from `node_hwmon_temp_celsius` for chips whose name starts with `nvme`, using the hottest sensor of each drive. Only Heimdal reports any today. They are shown on Overview and are display only: there is no drive temperature alert. If that query fails, Overview says the drive temperatures could not be read; the rest of the snapshot is unaffected.
