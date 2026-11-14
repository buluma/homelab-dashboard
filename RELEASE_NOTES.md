Protect saved host profiles, keep a host's history when it is edited, and read slow scrape intervals correctly.

- Saved host profiles that cannot be read are copied to the `hostProfilesBackup` preference before anything is overwritten, and Settings says so.
- Removing a host asks first, and also deletes that host's last seen time and container alert mutes.
- Editing a host's name, links or SSH target keeps its history, activity and alerts. Changing its Prometheus URL or exporter selectors starts it fresh.
- The Services page keeps reading Docker state after a host is edited.
- Pi-hole and drive temperature queries run alongside the host query, so a slow exporter delays alerts less.
- Scrape intervals such as `1m30s` and `500ms` are read correctly, so those targets no longer show as Unknown between scrapes.
- Checking target freshness costs far less, which makes redraws lighter on hosts with many targets.
- Dashboard links: blank rows and exact repeats are dropped on save, and a half-filled row is refused with its own message.
- Host editor: the title no longer changes while a name is typed, and a note appears when custom links replace the Heimdal shortcuts.
- App builds start from an empty bundle, so nothing from an earlier build is shipped.

Requires macOS 26. Choose arm64 for Apple silicon or x86_64 for Intel.
Replace the app in Applications and restart it to apply this update. Preferences are preserved.
Ad-hoc signatures only; no Developer ID signing or notarization. Updates are manual.
