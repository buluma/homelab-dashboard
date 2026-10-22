import Foundation

/// Notices containers that were running and then stopped reporting. A container only counts once it has been
/// seen running during this session, so one that was already down when the app started is not an alert.
struct ContainerWatch {
    /// Matches `ContainerObservation.isRecent`: seen within 90 seconds is running, anything older has stopped.
    static let grace: TimeInterval = 90
    /// A restart started here is expected to take a while to show up again in cAdvisor.
    static let restartAllowance: TimeInterval = 180

    struct Stopped: Equatable, Sendable {
        let name: String
        let lastSeen: Date
    }

    private var running: [String: Date] = [:]
    private var restarted: [String: Date] = [:]
    private var alerted: Set<String> = []
    private var dismissed: [String: Date] = [:]

    mutating func dismiss(_ name: String, at date: Date) {
        dismissed[name] = date
        running.removeValue(forKey: name)
        restarted.removeValue(forKey: name)
        alerted.remove(name)
    }

    mutating func noteRestart(_ name: String, at date: Date) { restarted[name] = date }
    mutating func cancelRestart(_ name: String) { restarted.removeValue(forKey: name) }

    /// Records what is running now and returns every container that was running and no longer is. Works whether
    /// cAdvisor keeps a dead container's series with an old timestamp or drops it altogether.
    mutating func update(observed: [ContainerObservation], now: Date, restarting: Set<String> = []) -> [Stopped] {
        for container in observed where container.isRecent(at: now) {
            // Cached observations must not rearm a dismissed stop. Require a scrape after dismissal.
            if let date = dismissed[container.name] {
                guard container.lastSeen > date else { continue }
                dismissed.removeValue(forKey: container.name)
            }
            running[container.name] = container.lastSeen
        }
        restarted = restarted.filter { now.timeIntervalSince($0.value) < Self.restartAllowance }
        let stopped: [Stopped] = running.compactMap { name, lastSeen in
            guard now.timeIntervalSince(lastSeen) >= Self.grace else { return nil }
            // A restart can suppress a new warning, but cannot prove an existing
            // stopped container recovered. Only a recent observation clears it.
            if !alerted.contains(name), restarting.contains(name) || restarted[name] != nil { return nil }
            return Stopped(name: name, lastSeen: lastSeen)
        }.sorted { $0.name < $1.name }
        alerted = Set(stopped.map(\.name))
        return stopped
    }
}
