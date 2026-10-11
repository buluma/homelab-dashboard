# Pi-hole exporter repair

The Pi-hole host had a commented-out exporter service targeting a retired LAN address. Its Compose file was backed up and only `pihole-exporter` was restored, pinned to `ekofr/pihole-exporter:v1.2.0`, pointed at the existing Pi-hole API, and attached to the existing Compose network. No exporter port was published; the existing Prometheus target `pihole-exporter:9617` now scrapes internally. Pi-hole and DNS were not restarted. The app reads aggregate Prometheus metrics and does not collect domain or client histories.
