Improve dashboard responsiveness when monitoring many unhealthy scrape targets.

- Protect saved profiles, confirm host removal, share app settings - #9.
- Keep a host's history and alerts when it is edited - #10⁠.

Changed
- Formatter churn - Scrape time and staleness window now computed once at decode.
- Duration parsing - `1m30s`, `500ms`, `1h30m15s`, days, weeks all parse
- Dashboard link rows - Blank row dropped on save. Exact repeat dropped. Half-filled row refused with its own message instead of "Enter a host name…".
- Host editor - Title no longer flips to "Edit host" on first keystroke. Caption appears when custom links are overriding the Heimdal shortcuts.
- Alert code - Two hand-rolled `container-stopped-` parses now use `stoppedContainerName`. No behaviour change.
- Build script - Deletes the old `.app` first, so stale files can't get signed and shipped.
- CI - Newer push cancels the run in progress on the same branch or PR. Tag builds never cancelled.

Requires macOS 26. Choose arm64 for Apple silicon or x86_64 for Intel.
Replace the app in Applications and restart it to apply this update. Preferences are preserved.
Ad-hoc signatures only; no Developer ID signing or notarization. Updates are manual.
