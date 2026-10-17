Show when each host was last seen.

- Every host now shows a "Last seen" time on its Fleet card, in the menu bar panel and in the Overview header. It is the last time the host answered successfully, and a failed refresh never advances it.
- The time is remembered across launches, so a host that is already down when the app starts still shows when it was last reachable. A host that has never answered shows "Never seen". Hosts start recording after this update, so a host that is currently down shows "Never seen" until it next answers.

Requires macOS 26. Choose arm64 for Apple silicon or x86_64 for Intel.
Replace the app in Applications and restart it to apply this update. Preferences are preserved.
Ad-hoc signatures only; no Developer ID signing or notarization. Updates are manual.
