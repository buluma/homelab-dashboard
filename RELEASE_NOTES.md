See and manage containers over SSH: stopped containers, live logs, and restart, with shared SSH connections and stopped-container alerts.

- Services lists every container Docker knows, including stopped ones, with their state. CPU and memory still come from cAdvisor.
- Logs opens a live, filterable view of a container's output and resumes after a dropped connection without repeating lines.
- Restart asks for confirmation naming the host and container, with an extra warning for proxies, DNS, databases and similar.
- Each host has an optional SSH target (Settings, Edit host). It uses your own ssh, keys and known_hosts; the app stores no credentials. Leave it blank to keep a host read-only.
- Built-in hosts get their SSH targets once. Existing settings are preserved.
- The SSH host key must already be trusted. If it is not, the app says so and asks you to connect once in Terminal.
- SSH connections are reused between polls and log sessions to reduce connection overhead. Sharing falls back to a fresh connection when a private control socket is unavailable.
- Alerts flag containers observed running in this session when their cAdvisor observations disappear or freeze for at least 90 seconds. Monitoring outages do not falsely resolve an existing alert.
- Restart grace suppresses new stopped-container alerts while a restart is in progress. An existing alert clears only after a fresh running observation; failed restarts retain the alert.
- Cancelled SSH operations cannot launch after cancellation, and live log updates are batched to keep the interface responsive.
- SSH configuration documentation covers connection sharing, routing, and troubleshooting. Intentional external container stops still alert; never-observed containers are not inferred to have stopped.

Requires macOS 26. Choose arm64 for Apple silicon or x86_64 for Intel.
Replace the app in Applications and restart it to apply this update. Preferences are preserved.
Ad-hoc signatures only; no Developer ID signing or notarization. Updates are manual.
