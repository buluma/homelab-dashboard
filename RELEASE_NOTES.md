Controller now includes its own Pi-hole statistics in Overview. Existing Controller profiles migrate automatically while preserving custom exporter settings.

Fleet overview, Pi-hole statistics, stable alerts, and disk trends.

- Fleet cards show CPU, memory, disk, monitoring health, and alerts for every host.
- Pi-hole aggregate query totals, blocked queries, blocked percentage, and API-reported DNS blocking status. Missing or stale exporter data stays explicitly unknown.
- Connection, monitoring, scrape, resource, and DNS alerts have stable identities. Optional macOS notifications announce changes, not every poll. CPU/memory warn at 90%; resource alerts use 2-point recovery hysteresis.
- Seven-day root-disk history (where retained), growth/recovery estimates, and approximate time to capacity. Estimates require at least an hour of samples.
- Versioned macOS app bundles with icon, architecture-specific ZIPs, and SHA-256 checksums. Settings links to releases for manual updates.

Requires macOS 26+. Choose `arm64` for Apple silicon or `x86_64` for Intel. Extract and drag Homelab Dashboard.app into Applications.

These builds have no Developer ID signature or notarization. Apple silicon executables carry only an ad-hoc signature. macOS may require allowing the app in System Settings → Privacy & Security after attempting to open it. Updates are installed manually; there is no automatic updater.
