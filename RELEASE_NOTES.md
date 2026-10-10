Mute stopped-container alerts during planned maintenance.

- In Services, use a container's alert menu to mute for one hour, until it stops and is observed running again, or indefinitely. Unmute from the same menu.
- Mutes persist per host and container, suppress the stopped alert from fleet health and notifications, and update immediately in the interface.
- Muting records a mute action rather than reporting a false recovery. Timed mutes expire after a successful fresh container check.
- Containers that stop reporting remain in Services, so mute controls stay available even without SSH inventory.

Requires macOS 26. Choose arm64 for Apple silicon or x86_64 for Intel.
Replace the app in Applications and restart it to apply this update. Preferences are preserved.
Ad-hoc signatures only; no Developer ID signing or notarization. Updates are manual.
