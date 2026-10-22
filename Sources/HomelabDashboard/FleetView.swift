import Charts
import SwiftUI

struct FleetView: View {
    var model: AppModel
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                PageIntro(eyebrow: "Every host, one view", title: "Your fleet", subtitle: model.fleetSummary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 16)], spacing: 16) {
                    ForEach(model.monitors, id: \.profile.id) { monitor in
                        Panel {
                            VStack(alignment: .leading, spacing: 16) {
                                HStack {
                                    Text(monitor.profile.name).font(.title2.weight(.semibold))
                                    Spacer()
                                    Image(systemName: monitor.health.symbol).foregroundStyle(monitor.health.color)
                                }
                                Text(monitor.health.rawValue).foregroundStyle(monitor.health.color)
                                HStack {
                                    reading("CPU", monitor.metrics.cpu)
                                    Spacer()
                                    reading("Memory", monitor.metrics.memoryPercent)
                                    Spacer()
                                    reading("Disk", monitor.metrics.diskPercent)
                                    Spacer()
                                    reading("Temp", text: DisplayFormat.temperature(monitor.metrics.cpuTemperature))
                                }
                                Text(monitor.nodeIsFresh ? "Live host metrics" : monitor.lastUpdated == nil ? "Waiting for metrics" : "Last known metrics")
                                    .font(.caption).foregroundStyle(.secondary)
                                Text(monitor.statusDetail).font(.caption).foregroundStyle(.secondary)
                                Text(monitor.lastSeenText).font(.caption).foregroundStyle(.secondary)
                                if monitor.activeAlerts.isEmpty {
                                    Label(monitor.health == .waiting ? "Connecting…" : "No active alerts", systemImage: monitor.health.symbol).font(.caption)
                                } else {
                                    ForEach(monitor.activeAlerts.prefix(3)) { alert in
                                        Text("\(alert.kind.rawValue) · \(alert.message)").font(.caption).foregroundStyle(.orange)
                                        DismissContainerStopButton(model: monitor, alert: alert)
                                    }
                                    if monitor.activeAlerts.count > 3 { Text("+\(monitor.activeAlerts.count - 3) more alerts").font(.caption) }
                                }
                                Button("Open host", systemImage: "arrow.up.right") {
                                    model.navigate(to: .overview, hostID: monitor.profile.id)
                                }.buttonStyle(.glass)
                            }
                        }
                    }
                }
                Text("Each card uses its host’s own exporter labels. Failed scrapes describe monitoring availability, not application availability.")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(30).frame(maxWidth: 1200).frame(maxWidth: .infinity)
        }
    }
    private func reading(_ title: String, _ value: Double?) -> some View {
        reading(title, text: DisplayFormat.percent(value))
    }
    private func reading(_ title: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(text).font(.title3.weight(.semibold)).monospacedDigit()
        }
    }
}

struct DiskTrendView: View {
    var model: HostMonitor
    var body: some View {
        Panel {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Disk trend").font(.headline)
                    Spacer()
                    Text("Last 7 days · available samples").font(.caption).foregroundStyle(.secondary)
                }
                Text(model.diskTrend.summary).font(.subheadline)
                if let error = model.diskHistoryError { Text(error).font(.caption).foregroundStyle(.secondary) }
                if !model.diskTrend.points.isEmpty {
                    Chart {
                        ForEach(model.diskTrend.points) { point in
                            LineMark(x: .value("Time", point.date), y: .value("Disk used", point.value)).foregroundStyle(.teal)
                        }
                        RuleMark(y: .value("Alert threshold", model.diskThreshold))
                            .foregroundStyle(.orange).lineStyle(StrokeStyle(dash: [5, 4]))
                    }
                    .chartYScale(domain: 0...100)
                    .frame(height: 150)
                    .accessibilityLabel("Root disk usage over available history, with alert threshold")
                }
                if let rate = model.diskTrend.bytesPerDay {
                    Text("Estimated \(rate >= 0 ? "growth" : "recovery"): \(DisplayFormat.bytes(abs(rate)))/day")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let days = model.diskTrend.daysUntilFull, days.isFinite, days < 3650 {
                    Text("At this pace: roughly \(Int(max(1, days.rounded()))) days until available space runs out.")
                        .font(.caption).foregroundStyle(.orange)
                }
                Text("Estimate follows the available history, not a capacity guarantee. \(model.nodeIsFresh ? "" : "Current readings are not live.")")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct PiHoleStatsView: View {
    var model: HostMonitor
    var body: some View {
        Panel {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Label("Pi-hole", systemImage: "shield.lefthalf.filled").font(.headline)
                    Spacer()
                    Text(model.piHoleIsFresh ? "Live exporter" : "Unavailable / last known").font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    stat("Queries", DisplayFormat.count(model.piHoleMetrics.queries))
                    Spacer()
                    stat("Blocked", DisplayFormat.count(model.piHoleMetrics.blocked))
                    Spacer()
                    stat("Blocked %", DisplayFormat.percent(model.piHoleMetrics.blockedPercent))
                }
                Label(model.piHoleIsFresh ? (model.piHoleMetrics.blocking == true ? "DNS blocking enabled" : "DNS blocking disabled") : "DNS blocking status unknown",
                      systemImage: model.piHoleIsFresh && model.piHoleMetrics.blocking == true ? "checkmark.shield" : "questionmark.circle")
                Text(model.piHoleError ?? "Aggregates reflect Pi-hole’s rolling statistics window. Blocking status is reported by its API; this is not an external DNS resolution probe.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    private func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title2.weight(.semibold)).monospacedDigit()
        }
    }
}
