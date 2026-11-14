import Foundation
import Observation
import SwiftUI

enum Page: String, CaseIterable, Identifiable {
    case fleet = "Fleet", overview = "Overview", services = "Services", settings = "Settings"
    var id: Self { self }
    var symbol: String {
        switch self {
        case .fleet: "square.grid.3x2"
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
    private(set) var stoppedContainers: [ContainerWatch.Stopped] = []
    private(set) var history: [HistoryPoint] = []
    private(set) var diskHistory: [HistoryPoint] = []
    private(set) var diskHistoryError: String?
    private(set) var piHoleMetrics = PiHoleMetrics()
    private(set) var piHoleError: String?
    private(set) var piHoleUpdated: Date?
    private(set) var activeAlerts: [MonitorAlert] = []
    @ObservationIgnored var onAlertChanges: ((AlertChanges) -> Void)?
    private(set) var activity: [ActivityEvent] = []
    private(set) var lastUpdated: Date?
    /// Last successful snapshot, kept across launches so a host that is already down when the app starts still shows when it was last reachable.
    private(set) var lastSeen: Date?
    private(set) var error: String?
    private(set) var historyError: String?
    private(set) var isRefreshing = false
    private(set) var restarting: Set<String> = []
    private(set) var inventory: [DockerContainer] = []
    private(set) var inventoryError: String?
    private(set) var probeResults: [String: ProbeResult] = [:]
    private(set) var driveTemperatures: [DriveTemperature] = []
    private(set) var driveTemperatureError: String?
    var actionError: String?
    var now = Date()

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let session: URLSession
    @ObservationIgnored private let runner: any SSHRunner
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var clockTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var historyFetched: Date?
    @ObservationIgnored private var alertTracker = AlertTracker()
    @ObservationIgnored private var diskHistoryFetched: Date?
    @ObservationIgnored private var connectionFailure = false
    @ObservationIgnored private var resourceActive: Set<String> = []
    @ObservationIgnored private var lastLiveAlerts: [MonitorAlert] = []
    @ObservationIgnored private var containerWatch = ContainerWatch()
    @ObservationIgnored private var probeTracker = ProbeTracker()
    private var containerAlertMutes: ContainerAlertMutes

    /// Raspberry Pi firmware starts throttling at 80°C, so warn a little earlier.
    static let cpuTemperatureLimit = 75.0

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
    var piHoleConfigured: Bool { profile.piHoleJob?.isEmpty == false && profile.piHoleInstance?.isEmpty == false }
    var piHoleIsFresh: Bool {
        guard !isStale, piHoleError == nil, let date = piHoleUpdated else { return false }
        return now.timeIntervalSince(date) < max(90, interval * 3) && targets.contains {
            $0.job == profile.piHoleJob && $0.instance == profile.piHoleInstance && $0.state(at: now) == .up
        }
    }
    var diskTrend: DiskTrend { .calculate(diskHistory, capacity: metrics.diskTotal, available: metrics.diskAvailable) }
    var alerts: [String] {
        if lastUpdated == nil && error == nil { return ["Waiting for the first snapshot."] }
        return activeAlerts.map(\.message)
    }
    private func evaluateAlerts() {
        guard lastUpdated != nil || error != nil else { return }
        var result: [MonitorAlert] = []
        func add(_ id: String, _ kind: MonitorAlert.Kind, _ message: String) {
            result.append(MonitorAlert(id: id, kind: kind, message: message))
        }
        if let error {
            add(connectionFailure ? "connection" : "monitoring", connectionFailure ? .connection : .monitoring, error)
        } else if isStale {
            add("stale", .monitoring, "Metrics are stale. Check the monitoring connection.")
        } else {
            for (key, value, threshold, title) in [("disk", metrics.diskPercent, diskThreshold, "Root disk"),
                                                     ("cpu", metrics.cpu, 90.0, "CPU"),
                                                     ("memory", metrics.memoryPercent, 90.0, "Memory")] {
                guard nodeIsFresh, let value else { continue }
                let trigger = resourceActive.contains(key) ? threshold - 2 : threshold
                if value >= trigger {
                    resourceActive.insert(key)
                    add("resource-" + key, .resource, "\(title) is \(Int(value.rounded()))% used (threshold \(Int(threshold))%).")
                } else { resourceActive.remove(key) }
            }
            for target in targets where target.state(at: now) != .up {
                add("scrape-" + target.id, .scrape, "\(ServiceLinks.title(for: target.job)): scrape \(target.state(at: now).rawValue.lowercased()).")
            }
            if nodeIsFresh, let temperature = metrics.cpuTemperature {
                let trigger = resourceActive.contains("cputemp") ? Self.cpuTemperatureLimit - 2 : Self.cpuTemperatureLimit
                if temperature >= trigger {
                    resourceActive.insert("cputemp")
                    add("resource-cputemp", .resource, "CPU temperature is \(Int(temperature.rounded()))°C (threshold \(Int(Self.cpuTemperatureLimit))°C).")
                } else { resourceActive.remove("cputemp") }
            }
            if targets.isEmpty { add("no-targets", .monitoring, profile.showAllTargets ? "Prometheus has no active scrape targets." : "No scrape targets match this host profile.") }
            if !nodeIsFresh { add("node-missing", .monitoring, "Selected host metrics are unavailable or stale.") }
            if metrics.cpu == nil || metrics.memoryPercent == nil || metrics.diskPercent == nil {
                add("metrics-missing", .monitoring, "Some host metrics are missing. Check the node instance.")
            }
            if !profile.containerInstance.isEmpty && !containerIsFresh { add("containers-missing", .monitoring, "Container observations are unavailable or stale.") }
            if !profile.containerInstance.isEmpty && containerIsFresh {
                stoppedContainers = containerWatch.update(observed: containers, now: now, restarting: restarting)
                let formatter = RelativeDateTimeFormatter()
                for stopped in stoppedContainers {
                    guard !containerAlertMutes.isMuted(stopped.name, at: now) else { continue }
                    add("container-stopped-" + stopped.name, .container,
                        "\(stopped.name) stopped unexpectedly, last seen \(formatter.localizedString(for: stopped.lastSeen, relativeTo: now)).")
                }
            }
            for link in profile.dashboardLinks where probeTracker.isDown(link.id) {
                let detail = probeTracker.result(for: link.id)?.detail
                add("service-" + link.id, .service, "\(link.title) is not responding" + (detail.map { ": \($0)." } ?? "."))
            }
            if piHoleConfigured {
                if !piHoleIsFresh { add("pihole-missing", .monitoring, piHoleError ?? "Pi-hole statistics are unavailable or stale; DNS health is unknown.") }
                else if piHoleMetrics.blocking == false { add("pihole-blocking", .dns, "Pi-hole reports DNS blocking disabled.") }
            }
        }
        // An outage cannot prove that a resource or scrape alert has recovered.
        let currentAlertIDs = Set(result.map(\.id))
        let retained = lastLiveAlerts.filter { alert in
            guard !currentAlertIDs.contains(alert.id) else { return false }
            if alert.kind == .container, alert.id.hasPrefix("container-stopped-") {
                let name = String(alert.id.dropFirst("container-stopped-".count))
                if containerAlertMutes.isMuted(name, at: now) { return false }
            }
            if error != nil || isStale { return !["connection", "monitoring", "stale"].contains(alert.id) }
            if alert.kind == .dns { return !piHoleIsFresh }
            // Without fresh container data nothing can show that the container is back.
            if alert.kind == .container { return !containerIsFresh }
            if alert.kind == .resource {
                let value = alert.id == "resource-disk" ? metrics.diskPercent : alert.id == "resource-cpu" ? metrics.cpu
                    : alert.id == "resource-cputemp" ? metrics.cpuTemperature : metrics.memoryPercent
                return !nodeIsFresh || value == nil
            }
            return false
        }
        let tracked = result + retained
        lastLiveAlerts = tracked
        activeAlerts = result
        let rawChanges = alertTracker.update(tracked)
        let changes = AlertChanges(raised: rawChanges.raised, resolved: rawChanges.resolved.filter { alert in
            guard alert.id.hasPrefix("container-stopped-") else { return true }
            return !isContainerAlertMuted(String(alert.id.dropFirst("container-stopped-".count)))
        }, isBaseline: rawChanges.isBaseline)
        for alert in changes.resolved { record("Resolved: \(alert.message)") }
        for alert in changes.raised { record("\(alert.kind.rawValue): \(alert.message)", warning: true) }
        if !changes.isEmpty { onAlertChanges?(changes) }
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
    var lastSeenText: String { DisplayFormat.lastSeen(lastSeen, now: now) }
    private static func lastSeenKey(_ id: UUID) -> String { "lastSeen." + id.uuidString }
    var docker: DockerSSH? { profile.sshTarget.map { DockerSSH(target: $0, runner: runner) } }
    var host: String { profile.linkHost.isEmpty ? (URLComponents(string: endpoint)?.host ?? profile.name) : profile.linkHost }

    init(profile: HostProfile, defaults: UserDefaults = .standard, startImmediately: Bool = true, session: URLSession = .shared,
         runner: any SSHRunner = ProcessSSHRunner.standard) {
        self.profile = profile
        self.defaults = defaults
        self.session = session
        self.runner = runner
        containerAlertMutes = ContainerAlertMutes(defaults: defaults, hostID: profile.id)
        endpoint = profile.endpoint
        nodeInstance = profile.nodeInstance
        lastSeen = defaults.object(forKey: Self.lastSeenKey(profile.id)) as? Date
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
                self?.advanceClock()
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
    }
    func advanceClock(to date: Date = Date()) {
        now = date
        if !isRefreshing { evaluateAlerts() }
    }
    func dismissStoppedContainer(_ name: String) {
        guard stoppedContainers.contains(where: { $0.name == name }) else { return }
        containerWatch.dismiss(name, at: max(now, Date()))
        stoppedContainers.removeAll { $0.name == name }
        let id = "container-stopped-" + name
        lastLiveAlerts.removeAll { $0.id == id }
        alertTracker.dismiss(id)
        record("Dismissed stopped alert for \(name).")
        evaluateAlerts()
    }
    func muteContainerAlert(_ name: String, duration: ContainerAlertMutes.Duration) {
        let isStopped = stoppedContainers.contains { $0.name == name }
            || inventory.contains { $0.name == name && $0.state != "running" }
        containerAlertMutes.mute(name, duration: duration, at: max(now, Date()), isStopped: isStopped)
        record("Muted stopped alert for \(name).")
        evaluateAlerts()
    }
    func unmuteContainerAlert(_ name: String) {
        containerAlertMutes.unmute(name)
        evaluateAlerts()
    }
    func isContainerAlertMuted(_ name: String) -> Bool { containerAlertMutes.isMuted(name, at: now) }
    var containerRows: [ContainerRow] {
        let observedNames = Set(containers.map(\.name))
        let missing = stoppedContainers.filter { !observedNames.contains($0.name) }.map {
            ContainerObservation(name: $0.name, lastSeen: $0.lastSeen, cpu: nil, memory: nil)
        }
        return ContainerRow.merge(inventory: inventory, observed: containers + missing)
    }
    func startPolling() {
        pollTask?.cancel()
        generation += 1
        isRefreshing = false
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshAll()
                do { try await Task.sleep(for: .seconds(self?.interval ?? 30)) } catch { return }
            }
        }
    }
    func stopPolling() {
        pollTask?.cancel(); clockTask?.cancel()
    }
    /// Deletes what this host keeps in preferences. Only for a host that is being removed, not one being edited.
    func forgetStoredState() {
        defaults.removeObject(forKey: Self.lastSeenKey(profile.id))
        containerAlertMutes.removeAll()
    }

    /// Metrics and service probes together. Probes use plain HTTP to the linked services, so they run beside the
    /// Prometheus query rather than after it and are not lost when Prometheus is unreachable.
    func refreshAll() async {
        async let probes: Void = refreshProbes()
        await refresh()
        await probes
    }

    /// Checks every linked service over HTTP. Results are shown even before the first snapshot; alerts need a fresh one.
    func refreshProbes() async {
        let targets = profile.dashboardLinks.compactMap { link in link.url.map { (link.id, $0) } }
        guard !targets.isEmpty else { return }
        let prober = ServiceProber(session: session)
        let results = await withTaskGroup(of: (String, ProbeResult).self) { group in
            for (id, url) in targets { group.addTask { (id, await prober.probe(url)) } }
            var collected: [String: ProbeResult] = [:]
            for await (id, result) in group { collected[id] = result }
            return collected
        }
        guard !Task.isCancelled else { return }
        for (id, result) in results { probeTracker.record(result, for: id) }
        probeResults = results
        if !isRefreshing { evaluateAlerts() }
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
            targets = newTargets.filter { profile.showAllTargets || ($0.job == profile.nodeJob && $0.instance == profile.nodeInstance) || ($0.job == profile.piHoleJob && $0.instance == profile.piHoleInstance) || (!profile.containerInstance.isEmpty && $0.job == profile.containerJob && $0.instance == profile.containerInstance) }
            containers = MetricsQueries.decodeContainers(containerSeries)
            now = Date(); lastUpdated = now; error = nil
            lastSeen = now
            defaults.set(now, forKey: Self.lastSeenKey(profile.id))
            if first { record("Connected to \(profile.name) monitoring.") }
            if recovered { record("Connection restored.") }
            if piHoleConfigured {
                do {
                    let stats = try await client.piHole(job: profile.piHoleJob!, instance: profile.piHoleInstance!)
                    try Task.checkCancellation()
                    guard revision == generation else { return }
                    piHoleMetrics = stats; piHoleUpdated = Date()
                    piHoleError = stats.isComplete ? nil : "Pi-hole metrics are missing; check its exporter. DNS health is unknown."
                } catch {
                    guard !Task.isCancelled, revision == generation else { return }
                    piHoleError = "Pi-hole statistics could not be read; DNS health is unknown."
                }
            }
            do {
                let series = try await client.query(MetricsQueries.driveTemperatures(instance: instance, job: profile.nodeJob))
                try Task.checkCancellation()
                guard revision == generation else { return }
                driveTemperatures = MetricsQueries.decodeDriveTemperatures(series); driveTemperatureError = nil
            } catch {
                guard !Task.isCancelled, revision == generation else { return }
                driveTemperatures = []
                driveTemperatureError = "Drive temperatures could not be read."
            }
            if containerIsFresh { containerAlertMutes.updateRunning(containers, at: now) }
            evaluateAlerts()
            if diskHistoryFetched == nil || now.timeIntervalSince(diskHistoryFetched!) >= 600 {
                do {
                    let points = try await client.diskHistory(instance: instance, now: now, job: profile.nodeJob)
                    try Task.checkCancellation()
                    guard revision == generation else { return }
                    diskHistory = points; diskHistoryFetched = Date(); diskHistoryError = nil
                } catch {
                    guard !Task.isCancelled, revision == generation else { return }
                    diskHistoryError = "Disk history unavailable. Current disk metrics remain live."
                }
            }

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
            connectionFailure = error is URLError
            self.error = message
            now = Date()
            evaluateAlerts()
        }
    }
    /// Lists every container Docker knows, stopped ones included. A failure drops the list, since stale states would be
    /// shown as current, and surfaces the reason; the page falls back to cAdvisor only.
    func refreshInventory() async {
        guard let docker else { return }
        do {
            let containers = try await docker.list()
            try Task.checkCancellation()
            inventory = containers
            inventoryError = nil
        } catch {
            guard !Task.isCancelled else { return }
            inventory = []
            inventoryError = error.localizedDescription
        }
    }
    /// Restarts a container over SSH. The next poll picks up its new state; nothing is assumed about success beyond docker's exit status.
    func restartContainer(_ name: String) async {
        guard let docker else { actionError = DockerError.notConfigured.localizedDescription; return }
        guard !restarting.contains(name) else { return }
        restarting.insert(name)
        containerWatch.noteRestart(name, at: Date())
        actionError = nil
        defer { restarting.remove(name) }
        do {
            try await docker.restart(name)
            record("Restarted \(name).")
            await refreshInventory()
        } catch {
            containerWatch.cancelRestart(name)
            actionError = "\(name): \(error.localizedDescription)"
            record("Restart failed for \(name): \(error.localizedDescription)", warning: true)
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
    static func count(_ value: Double?) -> String {
        guard let value, value.isFinite, value >= 0, value < Double(Int64.max) else { return "—" }
        return Int64(value).formatted()
    }
    static func percent(_ value: Double?) -> String {
        value.map { String(format: "%.1f%%", $0) } ?? "—"
    }
    static func bytes(_ value: Double?) -> String {
        guard let value, value >= 0, value < Double(Int64.max) else { return "—" }
        return ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .binary)
    }
    static func temperature(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        return String(format: "%.1f°C", value)
    }
    static func lastSeen(_ date: Date?, now: Date) -> String {
        guard let date else { return "Never seen" }
        return "Last seen " + RelativeDateTimeFormatter().localizedString(for: date, relativeTo: now)
    }
    static func uptime(boot: Double?, now: Date) -> String {
        guard let boot, boot > 0, boot <= now.timeIntervalSince1970 else { return "—" }
        let seconds = Int(now.timeIntervalSince1970 - boot)
        let days = seconds / 86400
        let hours = (seconds % 86400) / 3600
        return days > 0 ? "\(days)d \(hours)h" : "\(hours)h \((seconds % 3600) / 60)m"
    }
}
