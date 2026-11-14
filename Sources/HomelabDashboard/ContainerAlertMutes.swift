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
        var mutedAt: Date?
        var hasStopped: Bool?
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

    func isMuted(_ name: String, at _: Date) -> Bool {
        // Expiry is applied on a successful fresh check, never from cached data.
        entries[key(name)] != nil
    }

    mutating func mute(_ name: String, duration: Duration, at now: Date, isStopped: Bool = false) {
        let entry: Entry
        switch duration {
        case .hour: entry = Entry(expiresAt: now.addingTimeInterval(3600), clearsWhenRunning: false, mutedAt: now, hasStopped: isStopped)
        case .untilRunning: entry = Entry(expiresAt: nil, clearsWhenRunning: true, mutedAt: now, hasStopped: isStopped)
        case .forever: entry = Entry(expiresAt: nil, clearsWhenRunning: false, mutedAt: now, hasStopped: isStopped)
        }
        entries[key(name)] = entry
        save()
    }

    mutating func unmute(_ name: String) {
        entries.removeValue(forKey: key(name))
        save()
    }

    /// Drops every mute of this host, for when the host itself is removed.
    mutating func removeAll() {
        entries = entries.filter { !$0.key.hasPrefix(prefix) }
        save()
    }

    mutating func updateRunning(_ observations: [ContainerObservation], at now: Date) {
        let running = observations.filter { $0.isRecent(at: now) }
        var changed = false
        for item in Array(entries.keys) where item.hasPrefix(prefix) {
            guard var entry = entries[item] else { continue }
            let name = String(item.dropFirst(prefix.count))
            let observation = running.first { $0.name == name }
            let returned = (entry.hasStopped ?? true) && observation.map { $0.lastSeen > (entry.mutedAt ?? .distantPast) } == true
            if entry.expiresAt.map({ $0 <= now }) == true || (entry.clearsWhenRunning && returned) {
                entries.removeValue(forKey: item)
                changed = true
            } else if entry.clearsWhenRunning && observation == nil && entry.hasStopped != true {
                entry.hasStopped = true
                entries[item] = entry
                changed = true
            }
        }
        if changed { save() }
    }

    private var prefix: String { hostID.uuidString + "|" }
    private func key(_ name: String) -> String { prefix + name }
    private func save() {
        var saved = defaults.data(forKey: storageKey).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
        saved = saved.filter { !$0.key.hasPrefix(prefix) }
        saved.merge(entries.filter { $0.key.hasPrefix(prefix) }) { _, current in current }
        if let data = try? JSONEncoder().encode(saved) { defaults.set(data, forKey: storageKey) }
    }
}
