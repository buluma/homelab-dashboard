import Foundation
import UserNotifications
import Observation

struct MonitorAlert: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable { case connection = "Connection", monitoring = "Monitoring", scrape = "Scrape", resource = "Resource", dns = "DNS", container = "Container", service = "Service" }
    let id: String
    let kind: Kind
    let message: String
    var stoppedContainerName: String? {
        guard kind == .container, id.hasPrefix("container-stopped-") else { return nil }
        return String(id.dropFirst("container-stopped-".count))
    }
}

struct AlertChanges: Sendable {
    let raised: [MonitorAlert]
    let resolved: [MonitorAlert]
    let isBaseline: Bool
    var isEmpty: Bool { raised.isEmpty && resolved.isEmpty }
}

struct AlertTracker {
    private var previous: [String: MonitorAlert]?
    /// Acknowledging an occurrence is not evidence of recovery.
    mutating func dismiss(_ id: String) { previous?.removeValue(forKey: id) }
    mutating func update(_ alerts: [MonitorAlert]) -> AlertChanges {
        let current = Dictionary(alerts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let old = previous ?? [:]
        let changes = AlertChanges(raised: current.values.filter { old[$0.id] == nil }.sorted { $0.id < $1.id },
                                   resolved: old.values.filter { current[$0.id] == nil }.sorted { $0.id < $1.id },
                                   isBaseline: previous == nil)
        previous = current
        return changes
    }
}

struct DiskTrend: Sendable {
    let points: [HistoryPoint]
    let change: Double?
    let bytesPerDay: Double?
    let daysUntilFull: Double?
    var summary: String {
        guard let change else { return "Collecting at least one hour of disk history." }
        let direction = abs(change) < 0.1 ? "Stable" : change > 0 ? "Growing" : "Declining"
        let delta = String(format: "%+.2f", change)
        return "\(direction) · \(delta) percentage points across available history"
    }
    static func calculate(_ samples: [HistoryPoint], capacity: Double?, available: Double?) -> Self {
        let points = samples.filter { $0.metric == "disk" && $0.value.isFinite && (0...100).contains($0.value) }.sorted { $0.date < $1.date }
        guard let first = points.first, let last = points.last,
              points.count >= 3, last.date.timeIntervalSince(first.date) >= 3600 else {
            return Self(points: points, change: nil, bytesPerDay: nil, daysUntilFull: nil)
        }
        // Least squares over actual timestamps, rather than a noisy last-sample difference.
        let xs = points.map { $0.date.timeIntervalSince(first.date) / 86400 }
        let meanX = xs.reduce(0, +) / Double(xs.count)
        let meanY = points.map(\.value).reduce(0, +) / Double(points.count)
        let denominator = xs.reduce(0) { $0 + pow($1 - meanX, 2) }
        let slope = zip(xs, points).reduce(0) { $0 + ($1.0 - meanX) * ($1.1.value - meanY) } / denominator
        let rate = capacity.flatMap { $0 > 0 ? slope / 100 * $0 : nil }
        let days = rate.flatMap { rate in available.flatMap { rate > 0 && slope > 0.1 && $0 > 0 ? $0 / rate : nil } }
        return Self(points: points, change: last.value - first.value, bytesPerDay: rate, daysUntilFull: days)
    }
}

struct PiHoleMetrics: Sendable {
    var queries: Double?
    var blocked: Double?
    var blockedPercent: Double?
    var blocking: Bool?
    static func decode(_ series: [Series]) throws -> Self {
        var values: [String: Double] = [:]
        for series in series {
            guard let metric = series.metric["dashboard_metric"], let value = series.value?.value else { continue }
            guard values[metric] == nil else { throw MonitorError.ambiguousHost }
            values[metric] = value
        }
        return Self(queries: values["queries"], blocked: values["blocked"], blockedPercent: values["blocked_percent"],
                    blocking: values["blocking"].flatMap { $0 == 1 ? true : $0 == 0 ? false : nil })
    }
    var isComplete: Bool { queries != nil && blocked != nil && blockedPercent != nil && blocking != nil }
}

@MainActor @Observable
final class AlertNotifications {
    var enabled: Bool { didSet { defaults.set(enabled, forKey: "notificationsEnabled"); if !enabled { status = "Off" } } }
    private(set) var status = "Off"
    private let defaults: UserDefaults
    init(defaults: UserDefaults) {
        self.defaults = defaults
        enabled = defaults.bool(forKey: "notificationsEnabled")
        if enabled { status = "Enabled; macOS permission required" }
    }
    private var isBundled: Bool { Bundle.main.bundleURL.pathExtension == "app" }
    func requestPermission() async {
        guard isBundled else { status = "Notifications require the built app bundle."; enabled = false; return }
        do {
            enabled = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            status = enabled ? "Enabled for alert changes" : "Denied in macOS Settings → Notifications"
        } catch { enabled = false; status = "Could not enable notifications." }
    }
    func send(host: String, changes: AlertChanges) async {
        guard enabled, isBundled, !changes.isBaseline, !changes.isEmpty else { return }
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
            status = "Allow notifications in macOS Settings → Notifications"; return
        }
        let content = UNMutableNotificationContent()
        content.title = "\(host) · \(changes.raised.isEmpty ? "Alert resolved" : "Needs attention")"
        content.body = (changes.raised.map(\.message) + changes.resolved.map { "Resolved: \($0.message)" }).joined(separator: "\n")
        content.sound = .default
        do {
            try await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
            status = "Enabled for alert changes"
        } catch { status = "macOS could not deliver the notification." }
    }
}
