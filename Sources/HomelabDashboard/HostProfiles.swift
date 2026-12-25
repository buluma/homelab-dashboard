import Foundation
import Observation
import SwiftUI

struct DashboardLink: Codable, Identifiable, Equatable, Sendable {
    var title: String
    var address: String
    var id: String { title + "|" + address }
    var url: URL? { URL(string: address) }
}

struct HostProfile: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var endpoint: String
    var nodeJob = "node-exporter"
    var nodeInstance: String
    var containerJob = "cadvisor"
    var containerInstance = ""
    var linkHost = ""
    var showServiceLinks = false
    var showAllTargets = false
    var customLinks: [DashboardLink]?
    var piHoleJob: String?
    var piHoleInstance: String?
    /// `host` or `user@host` for the system ssh client. Enables container logs and restart; nil keeps the host read-only.
    var sshTarget: String?

    static var heimdal: Self {
        Self(name: "Heimdal", endpoint: "http://100.110.136.4:9091", nodeInstance: "node-exporter:9100",
             containerInstance: "cadvisor:8080", showServiceLinks: true, showAllTargets: true, sshTarget: "heimdal")
    }
    static var controller: Self {
        Self(name: "Controller", endpoint: "http://100.117.132.92:9091", nodeJob: "ctrl-node-exporter",
             nodeInstance: "node-exporter:9100", containerJob: "ctrl-cadvisor", containerInstance: "cadvisor:8080",
             showAllTargets: true, customLinks: [
                DashboardLink(title: "Grafana", address: "http://100.117.132.92:3000/"),
                DashboardLink(title: "Portainer", address: "http://100.117.132.92:9000/"),
                DashboardLink(title: "Pi-hole", address: "http://100.117.132.92:8082/admin/"),
                DashboardLink(title: "Uptime Kuma", address: "http://100.117.132.92:3001/")
             ], piHoleJob: "pihole", piHoleInstance: "pihole-exporter:9617", sshTarget: "pi@100.117.132.92")
    }
    static var piHole: Self {
        Self(name: "Pi-hole", endpoint: "http://100.75.249.92:9091", nodeInstance: "node-exporter:9100",
             containerInstance: "10.0.0.198:8080", showAllTargets: true,
             customLinks: [DashboardLink(title: "Pi-hole Admin", address: "http://100.75.249.92/admin/")],
             piHoleJob: "pihole", piHoleInstance: "pihole-exporter:9617", sshTarget: "pi@100.75.249.92")
    }
    static var huginn: Self {
        Self(name: "Huginn", endpoint: "http://100.105.155.121:9090", nodeJob: "raspberrypi", nodeInstance: "node-exporter:9100",
             containerInstance: "cadvisor:8080", showAllTargets: true, customLinks: [
                DashboardLink(title: "Grafana", address: "http://100.105.155.121:3000/"),
                DashboardLink(title: "hp", address: "https://hp.opsio.space/")
             ], sshTarget: "shadowwalker@100.105.155.121")
    }
    var dashboardLinks: [DashboardLink] {
        if let customLinks, !customLinks.isEmpty { return customLinks }
        guard showServiceLinks else { return [] }
        let host = linkHost.isEmpty ? (URLComponents(string: endpoint)?.host ?? "") : linkHost
        return ServiceLinks.destinations.compactMap { name, port, path in
            ServiceLinks.url(host: host, port: port, path: path).map { DashboardLink(title: name, address: $0.absoluteString) }
        }
    }
    /// True when both profiles read the same Prometheus series, so what was collected for one still holds for the other.
    func hasSameMetricSource(as other: Self) -> Bool {
        endpoint == other.endpoint && nodeJob == other.nodeJob && nodeInstance == other.nodeInstance
            && containerJob == other.containerJob && containerInstance == other.containerInstance
            && piHoleJob == other.piHoleJob && piHoleInstance == other.piHoleInstance && showAllTargets == other.showAllTargets
    }
    func validated() throws -> Self {
        var copy = self
        copy.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.nodeInstance = nodeInstance.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.nodeJob = nodeJob.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.containerJob = containerJob.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.containerInstance = containerInstance.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.linkHost = linkHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !copy.name.isEmpty, !copy.nodeInstance.isEmpty, !copy.nodeJob.isEmpty else {
            throw ProfileError.requiredFields
        }
        guard copy.containerInstance.isEmpty || !copy.containerJob.isEmpty else { throw ProfileError.requiredFields }
        copy.endpoint = try PrometheusClient.endpoint(endpoint).absoluteString
        if !copy.linkHost.isEmpty {
            guard let parts = URLComponents(string: "http://" + copy.linkHost),
                  parts.host == copy.linkHost, parts.user == nil, parts.password == nil,
                  parts.port == nil, parts.path.isEmpty, parts.query == nil, parts.fragment == nil else {
                throw ProfileError.invalidLinkHost
            }
        }
        copy.piHoleJob = piHoleJob?.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.piHoleInstance = piHoleInstance?.trimmingCharacters(in: .whitespacesAndNewlines)
        if (copy.piHoleJob?.isEmpty == false) != (copy.piHoleInstance?.isEmpty == false) { throw ProfileError.requiredFields }
        if let target = sshTarget?.trimmingCharacters(in: .whitespacesAndNewlines), !target.isEmpty {
            do { copy.sshTarget = try DockerSSH.validate(target: target) } catch { throw ProfileError.invalidSSHTarget }
        } else { copy.sshTarget = nil }
        if let links = copy.customLinks {
            var cleaned: [DashboardLink] = []
            for link in links {
                let title = link.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let address = link.address.trimmingCharacters(in: .whitespacesAndNewlines)
                // A row added in the editor and never filled in is not a mistake worth refusing the save for.
                if title.isEmpty && address.isEmpty { continue }
                guard !title.isEmpty, let url = try? PrometheusClient.endpoint(address) else { throw ProfileError.invalidLink }
                let entry = DashboardLink(title: title, address: url.absoluteString)
                // Title and address are a link's identity, so an exact repeat cannot be told apart from the first.
                if !cleaned.contains(entry) { cleaned.append(entry) }
            }
            copy.customLinks = cleaned
        }
        return copy
    }
}

enum ProfileError: LocalizedError {
    case requiredFields, invalidLinkHost, lastHost, invalidSSHTarget, invalidLink
    var errorDescription: String? {
        switch self {
        case .requiredFields: "Enter a host name, node job, and node instance. Set a container job if you enable containers."
        case .invalidLinkHost: "Dashboard host must be a hostname or IPv4 address, without a scheme, port, or path."
        case .lastHost: "Keep at least one host profile."
        case .invalidSSHTarget: DockerError.invalidTarget.localizedDescription
        case .invalidLink: "Each dashboard link needs a title and an HTTP or HTTPS URL with a host, without credentials or query parameters."
        }
    }
}

@MainActor @Observable
final class AppModel {
    private struct Destination: Equatable {
        var page: Page
        var hostID: UUID
    }
    private var destination = Destination(page: .fleet, hostID: UUID())
    private var backHistory: [Destination] = []
    private var forwardHistory: [Destination] = []
    var page: Page {
        get { destination.page }
        set { navigate(to: newValue, hostID: selectedID) }
    }
    var canGoBack: Bool { !backHistory.isEmpty }
    var canGoForward: Bool { !forwardHistory.isEmpty }
    let notifications: AlertNotifications
    private(set) var monitors: [HostMonitor]
    /// Saved hosts existed at launch but some or all could not be loaded. The stored data is kept under `hostProfilesBackup`.
    private(set) var savedProfilesWereUnreadable = false
    var selectedID: UUID {
        get { destination.hostID }
        set { navigate(to: page, hostID: newValue) }
    }
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let session: URLSession
    @ObservationIgnored private let targetRequests = TargetRequests()
    @ObservationIgnored private let runner: any SSHRunner
    @ObservationIgnored private let autoStart: Bool

    var selected: HostMonitor { monitors.first { $0.profile.id == selectedID } ?? monitors[0] }
    var fleetHealth: HealthLevel {
        let levels = monitors.map(\.health)
        if levels.contains(.offline) { return .offline }
        if levels.contains(.warning) { return .warning }
        if levels.contains(.waiting) { return .waiting }
        return .good
    }
    var attentionCount: Int { monitors.filter { $0.health != .good }.count }
    var fleetSummary: String {
        let hosts = "\(monitors.count) " + (monitors.count == 1 ? "host" : "hosts")
        let attention = attentionCount == 0 ? "all clear" : "\(attentionCount) " + (attentionCount == 1 ? "needs attention" : "need attention")
        return hosts + " · " + attention
    }
    let settings: AppSettings
    var interval: Double {
        get { settings.interval }
        set {
            settings.interval = newValue
            // A new interval takes effect now rather than after the current wait.
            if autoStart { for monitor in monitors { monitor.startPolling() } }
        }
    }
    var diskThreshold: Double {
        get { settings.diskThreshold }
        set { settings.diskThreshold = newValue }
    }
    var accent: Accent {
        get { settings.accent }
        set { settings.accent = newValue }
    }
    var appearance: String {
        get { settings.appearance }
        set { settings.appearance = newValue }
    }
    var clearGlass: Bool {
        get { settings.clearGlass }
        set { settings.clearGlass = newValue }
    }
    var showTray: Bool {
        get { settings.showTray }
        set { settings.showTray = newValue }
    }
    var colorScheme: ColorScheme? { settings.colorScheme }

    init(defaults: UserDefaults = .standard, startImmediately: Bool = true, session: URLSession = .shared, seedBuiltIns: Bool = true,
         runner: any SSHRunner = ProcessSSHRunner.standard) {
        self.defaults = defaults; self.session = session; self.runner = runner; autoStart = startImmediately
        notifications = AlertNotifications(defaults: defaults)
        let settings = AppSettings(defaults: defaults)
        self.settings = settings
        let stored = defaults.data(forKey: "hostProfiles")
        let saved = stored.flatMap { try? JSONDecoder().decode([HostProfile].self, from: $0) }
        let valid = (saved ?? []).compactMap { try? $0.validated() }
        // Whatever cannot be read is about to be overwritten below, so keep the original bytes. An existing backup
        // is left alone: it holds the user's real hosts, and a later launch would only replace it with the fallback.
        if let stored, saved == nil || valid.count < saved!.count {
            savedProfilesWereUnreadable = true
            if defaults.data(forKey: "hostProfilesBackup") == nil { defaults.set(stored, forKey: "hostProfilesBackup") }
        }
        var seen: Set<UUID> = []
        var profiles = valid.filter { seen.insert($0.id).inserted }
        if profiles.isEmpty {
            var original = HostProfile.heimdal
            original.endpoint = defaults.string(forKey: "prometheusEndpoint") ?? original.endpoint
            original.nodeInstance = defaults.string(forKey: "nodeInstance") ?? original.nodeInstance
            profiles = [(try? original.validated()) ?? .heimdal]
        }
        let seededHosts = defaults.integer(forKey: "builtInHostsVersion")
        if seedBuiltIns && seededHosts < 2 {
            // Only the hosts this install has not been offered yet: a built-in the user removed stays removed.
            for preset in seededHosts < 1 ? [HostProfile.controller, .piHole, .huginn] : [.huginn] {
                if !profiles.contains(where: { ($0.endpoint == preset.endpoint && $0.nodeInstance == preset.nodeInstance && $0.nodeJob == preset.nodeJob) || $0.name.caseInsensitiveCompare(preset.name) == .orderedSame }) {
                    profiles.append(preset)
                }
            }
            defaults.set(2, forKey: "builtInHostsVersion")
        }
        if seedBuiltIns && defaults.integer(forKey: "piHoleProfilesVersion") < 2 {
            for preset in [HostProfile.controller, .piHole] {
                for index in profiles.indices where profiles[index].endpoint == preset.endpoint && profiles[index].nodeJob == preset.nodeJob && profiles[index].nodeInstance == preset.nodeInstance && profiles[index].piHoleJob == nil && profiles[index].piHoleInstance == nil {
                    profiles[index].piHoleJob = preset.piHoleJob
                    profiles[index].piHoleInstance = preset.piHoleInstance
                }
            }
            defaults.set(2, forKey: "piHoleProfilesVersion")
        }
        if seedBuiltIns && defaults.integer(forKey: "sshTargetsVersion") < 1 {
            for preset in [HostProfile.heimdal, .controller, .piHole] {
                for index in profiles.indices where profiles[index].endpoint == preset.endpoint && profiles[index].nodeJob == preset.nodeJob && profiles[index].nodeInstance == preset.nodeInstance && profiles[index].sshTarget == nil {
                    profiles[index].sshTarget = preset.sshTarget
                }
            }
            defaults.set(1, forKey: "sshTargetsVersion")
        }
        let targetRequests = self.targetRequests
        monitors = profiles.map { HostMonitor(profile: $0, defaults: defaults, startImmediately: startImmediately, session: session, runner: runner, settings: settings, targetRequests: targetRequests) }
        let initialID = defaults.string(forKey: "selectedHostID").flatMap(UUID.init(uuidString:))
            .flatMap { id in profiles.contains { $0.id == id } ? id : nil } ?? profiles[0].id
        destination = Destination(page: .fleet, hostID: initialID)
        for monitor in monitors { wireNotifications(monitor) }
        persist()
    }
    func navigate(to page: Page, hostID: UUID? = nil) {
        let next = Destination(page: page, hostID: hostID ?? selectedID)
        guard monitors.contains(where: { $0.profile.id == next.hostID }), next != destination else { return }
        backHistory.append(destination)
        if backHistory.count > 100 { backHistory.removeFirst() }
        forwardHistory.removeAll()
        restore(next)
    }
    private func restore(_ next: Destination) {
        destination = next
        defaults.set(next.hostID.uuidString, forKey: "selectedHostID")
    }
    func goBack() {
        guard let previous = backHistory.popLast() else { return }
        forwardHistory.append(destination)
        restore(previous)
    }
    func goForward() {
        guard let next = forwardHistory.popLast() else { return }
        backHistory.append(destination)
        restore(next)
    }
    func select(_ id: UUID) { navigate(to: page, hostID: id) }
    func save(_ profile: HostProfile) throws {
        let profile = try profile.validated()
        // Renaming a host or changing its links must not cost its history and alert state; only a different
        // metric source makes the collected data wrong.
        if let existing = monitors.first(where: { $0.profile.id == profile.id }), existing.profile.hasSameMetricSource(as: profile) {
            existing.apply(profile)
            selectedID = profile.id
            persist()
            return
        }
        // Written before the replacement is created, because it reads the retired services from preferences.
        monitors.first { $0.profile.id == profile.id }?.carryRetiredServices(to: profile)
        let monitor = HostMonitor(profile: profile, defaults: defaults, startImmediately: autoStart, session: session, runner: runner, settings: settings, targetRequests: targetRequests)
        wireNotifications(monitor)
        if let index = monitors.firstIndex(where: { $0.profile.id == profile.id }) {
            monitors[index].stopPolling()
            monitors[index] = monitor
        } else { monitors.append(monitor) }
        selectedID = profile.id
        persist()
    }
    func remove(_ id: UUID) throws {
        guard monitors.count > 1 else { throw ProfileError.lastHost }
        guard let index = monitors.firstIndex(where: { $0.profile.id == id }) else { return }
        monitors[index].stopPolling()
        monitors[index].forgetStoredState()
        monitors.remove(at: index)
        backHistory.removeAll { $0.hostID == id }
        forwardHistory.removeAll { $0.hostID == id }
        if selectedID == id { restore(Destination(page: page, hostID: monitors[0].profile.id)) }
        persist()
    }
    func refresh() async {
        if page == .fleet {
            await withTaskGroup(of: Void.self) { group in
                for monitor in monitors { group.addTask { await monitor.refreshAll() } }
            }
        } else if page == .services {
            // The container list comes over SSH, so only this page pays for it.
            let monitor = selected
            async let metrics: Void = monitor.refreshAll()
            async let containers: Void = monitor.refreshInventory()
            _ = await (metrics, containers)
        } else { await selected.refreshAll() }
    }
    private func wireNotifications(_ monitor: HostMonitor) {
        monitor.onAlertChanges = { [weak self, weak monitor] changes in
            guard let self, let monitor else { return }
            Task { await self.notifications.send(host: monitor.profile.name, changes: changes) }
        }
    }
    func stopPolling() { for monitor in monitors { monitor.stopPolling() } }
    private func persist() {
        defaults.set(try? JSONEncoder().encode(monitors.map(\.profile)), forKey: "hostProfiles")
        defaults.set(selectedID.uuidString, forKey: "selectedHostID")
    }
}
