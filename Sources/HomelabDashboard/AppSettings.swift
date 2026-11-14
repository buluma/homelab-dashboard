import Observation
import SwiftUI

/// Preferences that apply to the whole app. `AppModel` owns one and every `HostMonitor` reads the same instance,
/// so a change is seen by all hosts without being copied to each of them.
@MainActor @Observable
final class AppSettings {
    var interval: Double { didSet { defaults.set(interval, forKey: "pollInterval") } }
    var diskThreshold: Double { didSet { defaults.set(diskThreshold, forKey: "diskThreshold") } }
    var accent: Accent { didSet { defaults.set(accent.rawValue, forKey: "accent") } }
    var appearance: String { didSet { defaults.set(appearance, forKey: "appearance") } }
    var clearGlass: Bool { didSet { defaults.set(clearGlass, forKey: "clearGlass") } }
    var showTray: Bool { didSet { defaults.set(showTray, forKey: "showTray") } }

    @ObservationIgnored private let defaults: UserDefaults

    var colorScheme: ColorScheme? {
        appearance == "Light" ? .light : appearance == "Dark" ? .dark : nil
    }
    var glass: Glass { clearGlass ? .clear : .regular }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        interval = max(15, min(120, defaults.object(forKey: "pollInterval") as? Double ?? 30))
        diskThreshold = max(50, min(99, defaults.object(forKey: "diskThreshold") as? Double ?? 80))
        accent = Accent(rawValue: defaults.string(forKey: "accent") ?? "") ?? .blue
        appearance = defaults.string(forKey: "appearance") ?? "System"
        clearGlass = defaults.bool(forKey: "clearGlass")
        showTray = defaults.object(forKey: "showTray") as? Bool ?? true
    }
}
