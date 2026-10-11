Check that your linked services actually answer, and see more about each container.

- Services now has a Service checks panel. Every dashboard link is checked over HTTP at each poll, showing status, response time and the reason when it is down.
- A service counts as up for any response below 500, so a login page is fine. Two failed checks in a row raise a Service alert, which uses the same tray, Fleet and notification paths as other alerts and resolves when the service answers again.
- Service alerts are only raised while the host's metrics are fresh, and an outage never marks one as resolved.
- Containers show uptime from cAdvisor, so restart loops are visible.
- Containers with a Docker health check show Healthy, Unhealthy or Starting when the host has an SSH target. Unhealthy containers sort with the stopped ones. Health is display only, not an alert.

Requires macOS 26. Choose arm64 for Apple silicon or x86_64 for Intel.
Replace the app in Applications and restart it to apply this update. Preferences are preserved.
Ad-hoc signatures only; no Developer ID signing or notarization. Updates are manual.
