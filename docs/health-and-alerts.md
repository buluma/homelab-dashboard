# What health means

A target marked **Up** means Prometheus recently scraped its metrics successfully. It does not mean every feature of that application is healthy. A container marked **Observed** means cAdvisor reported it in the last 90 seconds; Docker health check status is not available here. Container CPU percentage is relative to one CPU core and can exceed 100%.

CPU and network rates use five-minute averages. Network rates sum interfaces excluding loopback, Docker bridges, and veth devices; traffic may include both physical and Tailscale interfaces. Disk usage is computed from space available to ordinary processes, so it includes reserved filesystem space and may differ slightly from `df`.

After a failed refresh the app retains the last snapshot and marks it unavailable. Missing metrics render as `—`; stale targets render as Unknown. No successful snapshot is reported as healthy when the configured host or container exporter is unavailable. History refreshes every two minutes, separately from current readings. Activity is kept in memory for this session (up to 50 events); the chart's history comes from Prometheus.

Alerts are categorized as Connection, Monitoring, Scrape, Resource, DNS, or Container. CPU and memory alert at 90%; disk uses the selected threshold. Resource alerts clear two percentage points below their threshold to reduce flapping. Stable alert IDs prevent changing percentages from producing repeated activity or notifications. An unavailable source cannot establish resource/DNS recovery. The first snapshot is a notification baseline, not a notification burst.

System notifications are off by default. Enable them in Settings and allow the macOS permission prompt. New and resolved alerts then produce one notification per host change batch; unchanged alerts are quiet. Failed delivery/denied permission is shown in Settings. Notifications from the bare Swift executable are disabled; use the built app bundle. The app restarts a container only when you press Restart and confirm. Scrape URLs and scrape error text are deliberately excluded from the decoded target model because they can contain access tokens.
