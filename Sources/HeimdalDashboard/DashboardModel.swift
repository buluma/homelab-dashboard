import Foundation
import Observation
import SwiftUI

enum Page: String, CaseIterable, Identifiable {
    case overview = "Overview", services = "Services", settings = "Settings"
    var id: Self { self }
    var symbol: String {
        switch self {
        case .overview: "square.grid.2x2"
        case .services: "server.rack"
        case .settings: "gearshape"
        }
    }
}

enum Accent: String, CaseIterable, Identifiable {
    case blue = "Ocean", purple = "Iris", orange = "Sunset"
    var id: Self { self }
    var color: Color {
        switch self {
        case .blue: .blue
        case .purple: .purple
        case .orange: .orange
        }
    }
}

enum HealthLevel: String {
    case waiting = "Connecting", good = "All clear", warning = "Needs attention", offline = "Unavailable"
    var color: Color {
        switch self {
        case .waiting: .secondary
        case .good: .green
        case .warning: .orange
        case .offline: .red
        }
    }
    var symbol: String {
        switch self {
        case .waiting: "circle.dotted"
        case .good: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .offline: "wifi.slash"
        }
    }
}

struct ActivityEvent: Identifiable {
    let id = UUID()
    let date = Date()
    let text: String
    let warning: Bool
}

@MainActor @Observable
final class HostMonitor {
    let profile: HostProfile
    private(set) var endpoint: String
    private(set) var nodeInstance: String
    var interval: Double { didSet { defaults.set(interval, forKey: "pollInterval"); startPolling() } }
    var diskThreshold: Double { didSet { defaults.set(diskThreshold, forKey: "diskThreshold") } }
    var accent: Accent { didSet { defaults.set(accent.rawValue, forKey: "accent") } }
    var appearance: String { didSet { defaults.set(appearance, forKey: "appearance") } }
    var clearGlass: Bool { didSet { defaults.set(clearGlass, forKey: "clearGlass") } }
    var showTray: Bool { didSet { defaults.set(showTray, forKey: "showTray") } }

    private(set) var metrics = HostMetrics()
    private(set) var targets: [MonitoredTarget] = []
    private(set) var containers: [ContainerObservation] = []
    private(set) var history: [HistoryPoint] = []
    private(set) var activity: [ActivityEvent] = []
    private(set) var lastUpdated: Date?
    private(set) var error: String?
    private(set) var historyError: String?
    private(set) var isRefreshing = false
    var now = Date()

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let session: URLSession
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var clockTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var historyFetched: Date?
    @ObservationIgnored private var previousAlerts: Set<String> = []

    var colorScheme: ColorScheme? {
        appearance == "Light" ? .light : appearance == "Dark" ? .dark : nil
    }
    var glass: Glass { clearGlass ? .clear : .regular }
    var isStale: Bool {
        guard let lastUpdated else { return true }
        return error != nil || now.timeIntervalSince(lastUpdated) > max(90, interval * 3)
    }
    var nodeIsFresh: Bool {
        !isStale && targets.contains { $0.job == profile.nodeJob && $0.instance == nodeInstance && $0.state(at: now) == .up }
    }
    var containerIsFresh: Bool {
        !isStale && targets.contains { $0.job == profile.containerJob && $0.instance == profile.containerInstance && $0.state(at: now) == .up }
    }
    var upCount: Int { targets.filter { $0.state(at: now) == .up }.count }
    var observedCount: Int { containers.filter { $0.isRecent(at: now) }.count }
    var alerts: [String] {
        if let error { return [error] }
        guard lastUpdated != nil else { return ["Waiting for the first snapshot."] }
        if isStale { return ["Metrics are stale. Check the tailnet connection."] }
        var messages: [String] = []
        if let disk = metrics.diskPercent, nodeIsFresh, disk >= diskThreshold {
            messages.append("Root disk is \(Int(disk.rounded()))% used (threshold \(Int(diskThreshold))%).")
        }
        for target in targets where target.state(at: now) != .up {
            messages.append("\(ServiceLinks.title(for: target.job)): scrape \(target.state(at: now).rawValue.lowercased()).")
        }
        if targets.isEmpty { messages.append(profile.showAllTargets ? "Prometheus has no active scrape targets." : "No scrape targets match this host profile.") }
        if !nodeIsFresh { messages.append("Selected host metrics are unavailable or stale.") }
        if metrics.cpu == nil || metrics.memoryPercent == nil || metrics.diskPercent == nil {
            messages.append("Some host metrics are missing. Check the node instance.")
        }
        if !profile.containerInstance.isEmpty && !containerIsFresh {
            messages.append("Container observations are unavailable or stale.")
        }
        return messages
    }
    var health: HealthLevel {
        if error != nil || (lastUpdated != nil && isStale) { return .offline }
        guard lastUpdated != nil else { return .waiting }
        return alerts.isEmpty ? .good : .warning
    }
    var statusDetail: String {
        if lastUpdated == nil { return error == nil ? "Connecting over your tailnet…" : "No snapshot yet" }
        return isStale ? "Last known data · \(lastUpdated!.formatted(date: .omitted, time: .shortened))" : "\(upCount)/\(targets.count) scrape targets up · \(observedCount) containers observed"
    }
    var host: String { profile.linkHost.isEmpty ? (URLComponents(string: endpoint)?.host ?? profile.name) : profile.linkHost }

    init(profile: HostProfile, defaults: UserDefaults = .standard, startImmediately: Bool = true, session: URLSession = .shared) {
        self.profile = profile
        self.defaults = defaults
        self.session = session
        endpoint = profile.endpoint
        nodeInstance = profile.nodeInstance
        interval = max(15, min(120, defaults.object(forKey: "pollInterval") as? Double ?? 30))
        diskThreshold = max(50, min(99, defaults.object(forKey: "diskThreshold") as? Double ?? 80))
        accent = Accent(rawValue: defaults.string(forKey: "accent") ?? "") ?? .blue
        appearance = defaults.string(forKey: "appearance") ?? "System"
        clearGlass = defaults.bool(forKey: "clearGlass")
        showTray = defaults.object(forKey: "showTray") as? Bool ?? true
        if startImmediately { startPolling(); startClock() }
    }

    deinit {
        pollTask?.cancel()
        clockTask?.cancel()
    }

    private func startClock() {
        clockTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.now = Date()
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
    }
    func startPolling() {
        pollTask?.cancel()
        generation += 1
        isRefreshing = false
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                do { try await Task.sleep(for: .seconds(self?.interval ?? 30)) } catch { return }
            }
        }
    }
    func stopPolling() {
        pollTask?.cancel(); clockTask?.cancel()
    }

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        let revision = generation
        let instance = nodeInstance
        defer { if revision == generation { isRefreshing = false } }
        do {
            let client = PrometheusClient(baseURL: try PrometheusClient.endpoint(endpoint), session: session)
            async let hostResult = client.query(MetricsQueries.host(instance: instance, job: profile.nodeJob))
            async let targetResult = client.targets()
            async let containerResult: [Series] = profile.containerInstance.isEmpty ? [] : client.query(MetricsQueries.containers(instance: profile.containerInstance, job: profile.containerJob))
            let (hostSeries, newTargets, containerSeries) = try await (hostResult, targetResult, containerResult)
            try Task.checkCancellation()
            guard revision == generation else { return }
            let newMetrics = try HostMetrics.decode(hostSeries)
            let recovered = error != nil
            let first = lastUpdated == nil
            metrics = newMetrics
            targets = newTargets.filter { profile.showAllTargets || ($0.job == profile.nodeJob && $0.instance == profile.nodeInstance) || (!profile.containerInstance.isEmpty && $0.job == profile.containerJob && $0.instance == profile.containerInstance) }
            containers = MetricsQueries.decodeContainers(containerSeries)
            now = Date(); lastUpdated = now; error = nil
            if first { record("Connected to \(profile.name) monitoring.") }
            if recovered { record("Connection restored.") }
            let newAlerts = Set(alerts)
            for message in newAlerts.subtracting(previousAlerts).sorted() { record(message, warning: true) }
            for message in previousAlerts.subtracting(newAlerts).sorted() { record("Resolved: \(message)") }
            previousAlerts = newAlerts

            if historyFetched == nil || now.timeIntervalSince(historyFetched!) >= 120 {
                do {
                    let points = try await client.history(instance: instance, now: now, job: profile.nodeJob)
                    try Task.checkCancellation()
                    guard revision == generation else { return }
                    history = points; historyFetched = Date(); historyError = nil
                } catch {
                    guard !Task.isCancelled, revision == generation else { return }
                    historyError = "History unavailable. Current metrics remain live."
                }
            }
        } catch {
            guard !Task.isCancelled, revision == generation else { return }
            let message: String
            if let known = error as? MonitorError { message = known.localizedDescription }
            else if error is DecodingError { message = "Prometheus returned a response the app could not read." }
            else if let network = error as? URLError, network.code == .appTransportSecurityRequiresSecureConnection {
                message = "macOS blocked HTTP for this host. Use HTTPS; HTTP permission is scoped to your tailnet."
            }
            else { message = "Cannot reach Prometheus. Check Tailscale and the endpoint in Settings." }
            if self.error != message { record(message, warning: true) }
            self.error = message
            now = Date()
        }
    }
    private func record(_ text: String, warning: Bool = false) {
        activity.insert(ActivityEvent(text: text, warning: warning), at: 0)
        if activity.count > 50 { activity.removeLast(activity.count - 50) }
    }
}

enum ServiceLinks {
    static func title(for job: String) -> String {
        ["node-exporter": "Host metrics", "cadvisor": "Container metrics", "tgdl": "Telegram Downloader",
         "redmine-dashboard": "Redmine Dashboard", "adsb-feeder": "ADS-B feeder",
         "postgres": "PostgreSQL", "qdrant": "Qdrant", "grafana": "Grafana",
         "caddy": "Caddy", "prometheus": "Prometheus"][job] ?? job
    }
    static let destinations: [(String, Int, String)] = [
        ("Grafana", 3000, "/"), ("Portainer", 9000, "/"), ("Immich", 2283, "/"),
        ("Rollcall", 8012, "/"), ("Telegram Downloader", 3003, "/"),
        ("Redmine Dashboard", 3001, "/"), ("Ollama Web UI", 8087, "/")
    ]
    static func url(host: String, port: Int, path: String = "/") -> URL? {
        var components = URLComponents()
        components.scheme = "http"; components.host = host; components.port = port; components.path = path
        return components.url
    }
}

enum DisplayFormat {
    static func percent(_ value: Double?) -> String {
        value.map { String(format: "%.1f%%", $0) } ?? "—"
    }
    static func bytes(_ value: Double?) -> String {
        guard let value, value >= 0, value < Double(Int64.max) else { return "—" }
        return ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .binary)
    }
    static func uptime(boot: Double?, now: Date) -> String {
        guard let boot, boot > 0, boot <= now.timeIntervalSince1970 else { return "—" }
        let seconds = Int(now.timeIntervalSince1970 - boot)
        let days = seconds / 86400
        let hours = (seconds % 86400) / 3600
        return days > 0 ? "\(days)d \(hours)h" : "\(hours)h \((seconds % 3600) / 60)m"
    }
}
