import Foundation
import Testing
@testable import HomelabDashboard

struct ContainerAlertMuteTests {
    @Test func savingOrRemovingOneHostsMutePreservesTheOtherHost() {
        let suite = "mutes-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let hostA = UUID(), hostB = UUID(), now = Date()
        var a = ContainerAlertMutes(defaults: defaults, hostID: hostA)
        var b = ContainerAlertMutes(defaults: defaults, hostID: hostB)
        a.mute("grafana", duration: .forever, at: now)
        b.mute("grafana", duration: .forever, at: now)
        #expect(ContainerAlertMutes(defaults: defaults, hostID: hostA).isMuted("grafana", at: now))
        a.unmute("grafana")
        #expect(!ContainerAlertMutes(defaults: defaults, hostID: hostA).isMuted("grafana", at: now))
        #expect(ContainerAlertMutes(defaults: defaults, hostID: hostB).isMuted("grafana", at: now))
        b.unmute("grafana")
        #expect(!ContainerAlertMutes(defaults: defaults, hostID: hostA).isMuted("grafana", at: now))
    }

    @Test func untilRunningRequiresANewerRecentObservation() {
        let suite = "mutes-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date()
        var mutes = ContainerAlertMutes(defaults: defaults, hostID: UUID())
        mutes.mute("grafana", duration: .untilRunning, at: now)
        mutes.updateRunning([ContainerObservation(name: "grafana", lastSeen: now - 20, cpu: nil, memory: nil)], at: now)
        #expect(mutes.isMuted("grafana", at: now))
        mutes.updateRunning([ContainerObservation(name: "grafana", lastSeen: now + 1, cpu: nil, memory: nil)], at: now + 2)
        #expect(mutes.isMuted("grafana", at: now + 2), "continuing to run is not a return from stopping")
        mutes.updateRunning([], at: now + 100)
        #expect(mutes.isMuted("grafana", at: now + 100))
        mutes.updateRunning([ContainerObservation(name: "grafana", lastSeen: now + 101, cpu: nil, memory: nil)], at: now + 102)
        #expect(!mutes.isMuted("grafana", at: now + 102))
    }

    @Test func timedMuteExpiresOnlyWhenFreshDataIsProcessed() {
        let suite = "mutes-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date()
        var mutes = ContainerAlertMutes(defaults: defaults, hostID: UUID())
        mutes.mute("grafana", duration: .hour, at: now)
        #expect(mutes.isMuted("grafana", at: now + 3601))
        mutes.updateRunning([], at: now + 3601)
        #expect(!mutes.isMuted("grafana", at: now + 3601))
    }
}
