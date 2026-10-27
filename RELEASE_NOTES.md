Improve dashboard responsiveness when monitoring many unhealthy scrape targets.

- Alert reconciliation now uses indexed alert IDs, avoiding quadratic work on the main thread when many alerts are present.
- Existing alert retention and recovery behavior is unchanged.

Requires macOS 26. Choose arm64 for Apple silicon or x86_64 for Intel.
Replace the app in Applications and restart it to apply this update. Preferences are preserved.
Ad-hoc signatures only; no Developer ID signing or notarization. Updates are manual.
