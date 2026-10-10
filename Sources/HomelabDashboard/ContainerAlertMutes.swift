import Foundation

/// Persisted per-host container alert suppressions. Timed entries expire lazily;
/// until-running entries are removed only after a fresh running observation.
struct ContainerAlertMutes {
    enum Duration {
        case hour, untilRunning, forever
    }

    private struct Entry: Codable {
        var expiresAt: Date?
        var clearsWhenRunning: Bool
    }

    private let defaults: UserDefaults
    private let hostID: UUID
    private let storageKey = "containerAlertMutes"
    private var entries: [String: Entry]

    init(defaults: UserDefaults, hostID: UUID) {
        self.defaults = defaults
        self.hostID = hostID
        entries = defaults.data(forKey: storageKey).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
    }

    func isMuted(_ name: String, at now: Date) -> Bool {
        guard let entry = entries[key(name)] else { return false }
        return entry.expiresAt.map { $0 > now } ?? true
    }

    mutating func mute(_ name: String, duration: Duration, at now: Date) {
        let entry: Entry
        switch duration {
        case .hour: entry = Entry(expiresAt: now.addingTimeInterval(3600), clearsWhenRunning: false)
        case .untilRunning: entry = Entry(expiresAt: nil, clearsWhenRunning: true)
        case .forever: entry = Entry(expiresAt: nil, clearsWhenRunning: false)
        }
        entries[key(name)] = entry
        save()
    }

    mutating func unmute(_ name: String) {
        entries.removeValue(forKey: key(name))
        save()
    }

    mutating func updateRunning(_ observations: [ContainerObservation], at now: Date) {
        let running = Set(observations.filter { $0.isRecent(at: now) }.map(\.name))
        let expired = entries.compactMap { item, entry -> String? in
            guard item.hasPrefix(prefix) else { return nil }
            let name = String(item.dropFirst(prefix.count))
            if entry.expiresAt.map({ $0 <= now }) == true || (entry.clearsWhenRunning && running.contains(name)) { return item }
            return nil
        }
        guard !expired.isEmpty else { return }
        expired.forEach { entries.removeValue(forKey: $0) }
        save()
    }

    private var prefix: String { hostID.uuidString + "|" }
    private func key(_ name: String) -> String { prefix + name }
    private func save() {
        if let data = try? JSONEncoder().encode(entries) { defaults.set(data, forKey: storageKey) }
    }
}
