Keep an eye on how hot your hosts run.

- CPU temperature now shows on Overview and as a Temp reading on every Fleet card, read from each host's existing node exporter.
- A Resource alert is raised when the CPU reaches 75°C and clears at 73°C. A host with no thermal sensor shows a dash and never alerts.
- Overview shows NVMe drive temperatures on hosts that report them, currently Heimdal. Drive temperatures are display only; there is no drive alert.
- If the drive temperatures cannot be read, Overview says so and the rest of the host's metrics are unaffected.

Requires macOS 26. Choose arm64 for Apple silicon or x86_64 for Intel.
Replace the app in Applications and restart it to apply this update. Preferences are preserved.
Ad-hoc signatures only; no Developer ID signing or notarization. Updates are manual.
