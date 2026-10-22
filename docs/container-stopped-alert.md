# Container stopped alert

A container that cAdvisor saw running and then stops reporting raises a **Container** alert (`grafana stopped unexpectedly, last seen 4 minutes ago`) once it has been missing for 90 seconds, so a restart or one missed scrape stays quiet. It uses cAdvisor over Prometheus, so it works in the background with no SSH and no Services page open. It resolves when the container reports again and uses the same alert, tray and notification paths as the others.

- Only containers seen running during this session count. One that was already down when the app started is not an alert, and the first snapshot is a baseline.
- Restarting through the app suppresses new stop alerts while restarting and for 3 minutes from the attempt. A failed attempt removes that exemption. An existing stopped-container alert stays active until cAdvisor observes the container running again, or you dismiss or mute it.
- Without fresh cAdvisor data the alert is neither raised nor cleared, since nothing can show whether the container is back.
- A container you stop on purpose, for example in Portainer, alerts until it returns or you mute its alert. Expired mutes can alert again after fresh container data confirms it is still stopped. Muting does not report a recovery. Containers that stop reporting remain in Services so their mute controls stay available even without SSH inventory.
- **Dismiss this stop** clears just that occurrence from host health, the menu bar and notifications without reporting a recovery or muting future stops. It is available beside stopped-container warnings in Overview, Fleet and the menu bar, and in the container row's alert menu in Services. Cached observations do not restore a dismissed warning; a newer fresh observation after dismissal arms monitoring for the next stop. Other alerts remain active.
- A container removed and recreated under a new name leaves the old name alerting until you dismiss that stop or mute its alert.
