import Foundation
import Observation
import SwiftUI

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

    static var heimdal: Self {
        Self(name: "Heimdal", endpoint: "http://100.110.136.4:9091", nodeInstance: "node-exporter:9100",
             containerInstance: "cadvisor:8080", showServiceLinks: true, showAllTargets: true)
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
        return copy
    }
}

enum ProfileError: LocalizedError {
    case requiredFields, invalidLinkHost, lastHost
    var errorDescription: String? {
        switch self {
        case .requiredFields: "Enter a host name, node job, and node instance. Set a container job if you enable containers."
        case .invalidLinkHost: "Dashboard host must be a hostname or IPv4 address, without a scheme, port, or path."
        case .lastHost: "Keep at least one host profile."
        }
    }
}

@MainActor @Observable
final class AppModel {
    var page: Page = .overview
    private(set) var monitors: [HostMonitor]
    var selectedID: UUID { didSet { defaults.set(selectedID.uuidString, forKey: "selectedHostID") } }
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let session: URLSession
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
    var interval: Double {
        get { monitors[0].interval }
        set { for monitor in monitors { monitor.interval = newValue } }
    }
    var diskThreshold: Double {
        get { monitors[0].diskThreshold }
        set { for monitor in monitors { monitor.diskThreshold = newValue } }
    }
    var accent: Accent {
        get { monitors[0].accent }
        set { for monitor in monitors { monitor.accent = newValue } }
    }
    var appearance: String {
        get { monitors[0].appearance }
        set { for monitor in monitors { monitor.appearance = newValue } }
    }
    var clearGlass: Bool {
        get { monitors[0].clearGlass }
        set { for monitor in monitors { monitor.clearGlass = newValue } }
    }
    var showTray: Bool {
        get { monitors[0].showTray }
        set { for monitor in monitors { monitor.showTray = newValue } }
    }
    var colorScheme: ColorScheme? { monitors[0].colorScheme }

    init(defaults: UserDefaults = .standard, startImmediately: Bool = true, session: URLSession = .shared) {
        self.defaults = defaults; self.session = session; autoStart = startImmediately
        let saved = defaults.data(forKey: "hostProfiles").flatMap { try? JSONDecoder().decode([HostProfile].self, from: $0) }
        var seen: Set<UUID> = []
        var profiles = (saved ?? []).compactMap { try? $0.validated() }.filter { seen.insert($0.id).inserted }
        if profiles.isEmpty {
            var original = HostProfile.heimdal
            original.endpoint = defaults.string(forKey: "prometheusEndpoint") ?? original.endpoint
            original.nodeInstance = defaults.string(forKey: "nodeInstance") ?? original.nodeInstance
            profiles = [(try? original.validated()) ?? .heimdal]
        }
        monitors = profiles.map { HostMonitor(profile: $0, defaults: defaults, startImmediately: startImmediately, session: session) }
        selectedID = defaults.string(forKey: "selectedHostID").flatMap(UUID.init(uuidString:))
            .flatMap { id in profiles.contains { $0.id == id } ? id : nil } ?? profiles[0].id
        persist()
    }
    func select(_ id: UUID) {
        guard monitors.contains(where: { $0.profile.id == id }) else { return }
        selectedID = id
    }
    func save(_ profile: HostProfile) throws {
        let profile = try profile.validated()
        let monitor = HostMonitor(profile: profile, defaults: defaults, startImmediately: autoStart, session: session)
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
        monitors.remove(at: index)
        if selectedID == id { selectedID = monitors[0].profile.id }
        persist()
    }
    func refresh() async { await selected.refresh() }
    func stopPolling() { for monitor in monitors { monitor.stopPolling() } }
    private func persist() {
        defaults.set(try? JSONEncoder().encode(monitors.map(\.profile)), forKey: "hostProfiles")
        defaults.set(selectedID.uuidString, forKey: "selectedHostID")
    }
}
