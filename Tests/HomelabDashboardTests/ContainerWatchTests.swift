import Foundation
import Synchronization
import Testing
@testable import HomelabDashboard

private let t0 = Date(timeIntervalSince1970: 1_000_000)
private func seen(_ name: String, at date: Date) -> ContainerObservation { ContainerObservation(name: name, lastSeen: date, cpu: 1, memory: 1) }

struct ContainerWatchTests {
    @Test func dismissalIgnoresCachedObservationsAndRearmsAfterANewerObservation() {
        var watch = ContainerWatch()
        _ = watch.update(observed: [seen("job", at: t0)], now: t0)
        #expect(watch.update(observed: [], now: t0 + 100).count == 1)
        watch.dismiss("job", at: t0 + 100)
        #expect(watch.update(observed: [seen("job", at: t0 + 50)], now: t0 + 101).isEmpty)
        #expect(watch.update(observed: [], now: t0 + 300).isEmpty)
        #expect(watch.update(observed: [seen("job", at: t0 + 310)], now: t0 + 310).isEmpty)
        #expect(watch.update(observed: [], now: t0 + 410).map(\.name) == ["job"])
    }
    @Test func theFirstSnapshotIsABaselineNotAnAlert() {
        var watch = ContainerWatch()
        #expect(watch.update(observed: [seen("a", at: t0), seen("b", at: t0)], now: t0).isEmpty)
    }

    @Test func aContainerThatStopsReportingAlertsOnlyAfterTheGracePeriod() {
        var watch = ContainerWatch()
        _ = watch.update(observed: [seen("a", at: t0), seen("b", at: t0)], now: t0)
        #expect(watch.update(observed: [seen("b", at: t0 + 30)], now: t0 + 30).isEmpty, "a restart or a missed scrape is not an alert")
        #expect(watch.update(observed: [seen("b", at: t0 + 89)], now: t0 + 89).isEmpty)
        let stopped = watch.update(observed: [seen("b", at: t0 + 100)], now: t0 + 100)
        #expect(stopped == [ContainerWatch.Stopped(name: "a", lastSeen: t0)])
    }

    @Test func aSeriesThatLingersWithAnOldTimestampCountsAsStopped() {
        var watch = ContainerWatch()
        _ = watch.update(observed: [seen("a", at: t0)], now: t0)
        #expect(watch.update(observed: [seen("a", at: t0)], now: t0 + 120).map(\.name) == ["a"])
    }

    @Test func aContainerThatComesBackClearsItself() {
        var watch = ContainerWatch()
        _ = watch.update(observed: [seen("a", at: t0)], now: t0)
        #expect(watch.update(observed: [], now: t0 + 120).map(\.name) == ["a"])
        #expect(watch.update(observed: [seen("a", at: t0 + 130)], now: t0 + 131).isEmpty)
        // And it can stop again later.
        #expect(watch.update(observed: [], now: t0 + 300).map(\.name) == ["a"])
    }

    @Test func aContainerNeverSeenRunningNeverAlerts() {
        var watch = ContainerWatch()
        // Present at the first snapshot, but already stale: it was down before the app started watching.
        #expect(watch.update(observed: [seen("old", at: t0 - 500)], now: t0).isEmpty)
        #expect(watch.update(observed: [], now: t0 + 600).isEmpty)
    }

    @Test func aRestartThroughTheAppIsNotReportedAsAnUnexpectedStop() {
        var watch = ContainerWatch()
        _ = watch.update(observed: [seen("a", at: t0)], now: t0)
        watch.noteRestart("a", at: t0 + 10)
        #expect(watch.update(observed: [], now: t0 + 100).isEmpty)
        #expect(watch.update(observed: [], now: t0 + 150).isEmpty)
        // If it never comes back, that is worth knowing once the allowance has passed.
        #expect(watch.update(observed: [], now: t0 + 400).map(\.name) == ["a"])
    }

    @Test func aContainerBeingRestartedRightNowIsLeftAlone() {
        var watch = ContainerWatch()
        _ = watch.update(observed: [seen("a", at: t0)], now: t0)
        #expect(watch.update(observed: [], now: t0 + 200, restarting: ["a"]).isEmpty)
        #expect(watch.update(observed: [], now: t0 + 200).map(\.name) == ["a"])
    }

    @Test func restartingDoesNotResolveAnAlreadyStoppedContainer() {
        var watch = ContainerWatch()
        _ = watch.update(observed: [seen("a", at: t0)], now: t0)
        #expect(watch.update(observed: [], now: t0 + 100).map(\.name) == ["a"])
        watch.noteRestart("a", at: t0 + 101)
        #expect(watch.update(observed: [], now: t0 + 102, restarting: ["a"]).map(\.name) == ["a"])
        #expect(watch.update(observed: [], now: t0 + 110).map(\.name) == ["a"])
        #expect(watch.update(observed: [seen("a", at: t0 + 120)], now: t0 + 120).isEmpty)
    }

    @Test func failedRestartRemovesTheGraceExemption() {
        var watch = ContainerWatch()
        _ = watch.update(observed: [seen("a", at: t0)], now: t0)
        watch.noteRestart("a", at: t0 + 10)
        watch.cancelRestart("a")
        #expect(watch.update(observed: [], now: t0 + 100).map(\.name) == ["a"])
    }

    @Test func severalStoppedContainersComeBackInNameOrder() {
        var watch = ContainerWatch()
        _ = watch.update(observed: [seen("zeta", at: t0), seen("alpha", at: t0), seen("mid", at: t0)], now: t0)
        #expect(watch.update(observed: [seen("mid", at: t0 + 100)], now: t0 + 100).map(\.name) == ["alpha", "zeta"])
    }
}

// MARK: HostMonitor wiring, against a scripted Prometheus

private final class ScriptedPrometheus: URLProtocol, @unchecked Sendable {
    /// (container name, seconds ago it was last seen); nil makes every request fail.
    static let containers = Mutex<[(String, Double)]?>([])
    /// Whether Prometheus reports the cAdvisor target as up.
    static let cadvisorUp = Mutex(true)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "query" }?.value ?? ""
        let now = Date()
        let body: String
        if url.path == "/api/v1/targets" {
            let stamp = ISO8601DateFormatter().string(from: now)
            body = """
            {"status":"success","data":{"activeTargets":[
              {"labels":{"job":"node-exporter","instance":"node-exporter:9100"},"health":"up","lastScrape":"\(stamp)","scrapeInterval":"15s","lastScrapeDuration":0.01},
              {"labels":{"job":"cadvisor","instance":"cadvisor:8080"},"health":"\(Self.cadvisorUp.withLock { $0 } ? "up" : "down")","lastScrape":"\(stamp)","scrapeInterval":"15s","lastScrapeDuration":0.02}]}}
            """
        } else if url.path == "/api/v1/query_range" {
            body = #"{"status":"success","data":{"resultType":"matrix","result":[]}}"#
        } else if query.contains("container_last_seen") {
            let rows = (Self.containers.withLock { $0 } ?? []).map { name, ago in
                #"{"metric":{"dashboard_metric":"seen","name":"\#(name)"},"value":[1,"\#(now.timeIntervalSince1970 - ago)"]}"#
            }
            body = #"{"status":"success","data":{"resultType":"vector","result":[\#(rows.joined(separator: ","))]}}"#
        } else {
            body = #"{"status":"success","data":{"resultType":"vector","result":[{"metric":{"dashboard_metric":"cpu"},"value":[1,"10"]},{"metric":{"dashboard_metric":"memory"},"value":[1,"30"]},{"metric":{"dashboard_metric":"disk"},"value":[1,"40"]}]}}"#
        }
        if Self.containers.withLock({ $0 }) == nil {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private struct NoopRunner: SSHRunner {
    func run(arguments: [String]) async throws -> SSHResult { SSHResult(status: 0, stdout: "", stderr: "") }
    func stream(arguments: [String]) -> AsyncThrowingStream<String, Error> { AsyncThrowingStream { $0.finish() } }
}

@Suite(.serialized)
struct ContainerStoppedAlertTests {
    @MainActor private func makeMonitor() -> HostMonitor {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ScriptedPrometheus.self]
        let defaults = UserDefaults(suiteName: "stopped-\(UUID().uuidString)")!
        return HostMonitor(profile: .heimdal, defaults: defaults, startImmediately: false,
                           session: URLSession(configuration: configuration), runner: NoopRunner())
    }
    @MainActor private func stoppedAlerts(_ monitor: HostMonitor) -> [MonitorAlert] { monitor.activeAlerts.filter { $0.kind == .container } }

    @MainActor @Test func aStoppedContainerRaisesAnAlertAndResolvesWhenItReturns() async {
        let monitor = makeMonitor()
        ScriptedPrometheus.containers.withLock { $0 = [("grafana", 60), ("redis", 60)] }
        await monitor.refresh()
        #expect(monitor.error == nil)
        #expect(stoppedAlerts(monitor).isEmpty, "the first snapshot is only a baseline")

        ScriptedPrometheus.containers.withLock { $0 = [("redis", 2)] }
        await monitor.refresh()
        #expect(stoppedAlerts(monitor).isEmpty, "still inside the grace period")

        monitor.advanceClock(to: Date().addingTimeInterval(35))
        let alert = stoppedAlerts(monitor).first
        #expect(alert?.id == "container-stopped-grafana")
        #expect(alert?.message.hasPrefix("grafana stopped unexpectedly, last seen") == true)
        #expect(monitor.health == .warning)

        ScriptedPrometheus.containers.withLock { $0 = [("grafana", 1), ("redis", 1)] }
        await monitor.refresh()
        #expect(stoppedAlerts(monitor).isEmpty)
        #expect(monitor.activity.contains { $0.text.hasPrefix("Resolved: grafana stopped unexpectedly") })
        #expect(monitor.health == .good)
    }

    @MainActor @Test func cadvisorGoingDownDoesNotResolveAStoppedContainerAlert() async {
        defer { ScriptedPrometheus.cadvisorUp.withLock { $0 = true } }
        let monitor = makeMonitor()
        ScriptedPrometheus.containers.withLock { $0 = [("grafana", 60), ("redis", 60)] }
        await monitor.refresh()
        ScriptedPrometheus.containers.withLock { $0 = [("redis", 2)] }
        await monitor.refresh()
        monitor.advanceClock(to: Date().addingTimeInterval(35))
        #expect(stoppedAlerts(monitor).count == 1)

        // The host answers, but cAdvisor does not: nothing can show whether grafana is back.
        ScriptedPrometheus.cadvisorUp.withLock { $0 = false }
        ScriptedPrometheus.containers.withLock { $0 = [] }
        await monitor.refresh()
        #expect(monitor.error == nil)
        #expect(!monitor.containerIsFresh)
        #expect(stoppedAlerts(monitor).isEmpty, "stale data must not raise or keep the alert in view")
        #expect(!monitor.activity.contains { $0.text.hasPrefix("Resolved: grafana stopped") }, "no data is not the same as recovered")
    }

    @MainActor @Test func anOutageDoesNotResolveAStoppedContainerAlert() async {
        let monitor = makeMonitor()
        ScriptedPrometheus.containers.withLock { $0 = [("grafana", 60), ("redis", 60)] }
        await monitor.refresh()
        ScriptedPrometheus.containers.withLock { $0 = [("redis", 2)] }
        await monitor.refresh()
        monitor.advanceClock(to: Date().addingTimeInterval(35))
        #expect(stoppedAlerts(monitor).count == 1)

        ScriptedPrometheus.containers.withLock { $0 = nil }
        await monitor.refresh()
        #expect(monitor.error != nil)
        #expect(!monitor.activity.contains { $0.text.hasPrefix("Resolved: grafana stopped") }, "an outage cannot prove the container is back")
        ScriptedPrometheus.containers.withLock { $0 = [] }
    }

    @MainActor @Test func restartingThroughTheAppDoesNotRaiseTheAlert() async {
        let monitor = makeMonitor()
        ScriptedPrometheus.containers.withLock { $0 = [("grafana", 60), ("redis", 60)] }
        await monitor.refresh()
        await monitor.restartContainer("grafana")
        ScriptedPrometheus.containers.withLock { $0 = [("redis", 2)] }
        await monitor.refresh()
        monitor.advanceClock(to: Date().addingTimeInterval(35))
        #expect(stoppedAlerts(monitor).isEmpty)
    }

    @MainActor @Test func hostsWithoutContainerMonitoringNeverRaiseIt() async {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ScriptedPrometheus.self]
        var profile = HostProfile.heimdal
        profile.containerInstance = ""
        let monitor = HostMonitor(profile: profile, defaults: UserDefaults(suiteName: "stopped-none-\(UUID().uuidString)")!,
                                  startImmediately: false, session: URLSession(configuration: configuration), runner: NoopRunner())
        ScriptedPrometheus.containers.withLock { $0 = [("grafana", 60)] }
        await monitor.refresh()
        monitor.advanceClock(to: Date().addingTimeInterval(120))
        #expect(stoppedAlerts(monitor).isEmpty)
    }
}

private struct FailedRestartRunner: SSHRunner {
    func run(arguments: [String]) async throws -> SSHResult {
        SSHResult(status: 1, stdout: "", stderr: "permission denied")
    }
    func stream(arguments: [String]) -> AsyncThrowingStream<String, Error> { AsyncThrowingStream { $0.finish() } }
}

extension ContainerStoppedAlertTests {
    @MainActor @Test func dismissalClearsOnlyThisStopWithoutReportingRecovery() async {
        let monitor = makeMonitor()
        ScriptedPrometheus.containers.withLock { $0 = [("job", 60), ("other", 60)] }
        await monitor.refresh()
        ScriptedPrometheus.containers.withLock { $0 = [] }
        await monitor.refresh()
        monitor.advanceClock(to: Date().addingTimeInterval(35))
        #expect(stoppedAlerts(monitor).count == 2)
        var changes: [AlertChanges] = []
        monitor.onAlertChanges = { changes.append($0) }
        monitor.dismissStoppedContainer("job")
        #expect(stoppedAlerts(monitor).map(\.id) == ["container-stopped-other"])
        #expect(!monitor.stoppedContainers.contains { $0.name == "job" })
        #expect(!monitor.isContainerAlertMuted("job"))
        #expect(changes.isEmpty)
        #expect(!monitor.activity.contains { $0.text.hasPrefix("Resolved: job") })
        ScriptedPrometheus.containers.withLock { $0 = nil }
        await monitor.refresh()
        ScriptedPrometheus.containers.withLock { $0 = [] }
        await monitor.refresh()
        monitor.advanceClock(to: Date().addingTimeInterval(35))
        #expect(!stoppedAlerts(monitor).contains { $0.id == "container-stopped-job" })
        #expect(stoppedAlerts(monitor).contains { $0.id == "container-stopped-other" })
    }

    @MainActor @Test func failedRestartRetainsAnExistingStoppedAlert() async {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ScriptedPrometheus.self]
        let monitor = HostMonitor(profile: .heimdal, defaults: UserDefaults(suiteName: "review-restart-\(UUID().uuidString)")!,
                                  startImmediately: false, session: URLSession(configuration: configuration), runner: FailedRestartRunner())
        ScriptedPrometheus.containers.withLock { $0 = [("grafana", 60), ("redis", 60)] }
        await monitor.refresh()
        ScriptedPrometheus.containers.withLock { $0 = [("redis", 2)] }
        await monitor.refresh()
        monitor.advanceClock(to: Date().addingTimeInterval(35))
        #expect(stoppedAlerts(monitor).count == 1)
        await monitor.restartContainer("grafana")
        #expect(monitor.actionError != nil)
        monitor.advanceClock(to: Date().addingTimeInterval(36))
        #expect(stoppedAlerts(monitor).count == 1, "failed restart must retain the stopped alert")
        #expect(!monitor.activity.contains { $0.text.hasPrefix("Resolved: grafana stopped") })
    }
}

extension ContainerStoppedAlertTests {
    @MainActor @Test func aMissingContainerCanBeMutedWithoutReportingRecovery() async {
        let monitor = makeMonitor()
        ScriptedPrometheus.containers.withLock { $0 = [("grafana", 60), ("redis", 60)] }
        await monitor.refresh()
        ScriptedPrometheus.containers.withLock { $0 = [("redis", 2)] }
        await monitor.refresh()
        monitor.advanceClock(to: Date().addingTimeInterval(35))
        #expect(stoppedAlerts(monitor).count == 1)
        #expect(!monitor.containers.contains { $0.name == "grafana" })
        #expect(monitor.containerRows.contains { $0.name == "grafana" })
        var changes: [AlertChanges] = []
        monitor.onAlertChanges = { changes.append($0) }
        monitor.muteContainerAlert("grafana", duration: .forever)
        #expect(stoppedAlerts(monitor).isEmpty)
        #expect(monitor.health == .good)
        #expect(changes.isEmpty, "muting must not notify a false recovery")
        #expect(!monitor.activity.contains { $0.text.hasPrefix("Resolved: grafana") })
        #expect(monitor.containerRows.contains { $0.name == "grafana" }, "keep an unmute control after suppression")
        monitor.unmuteContainerAlert("grafana")
        #expect(changes.last?.raised.contains { $0.id == "container-stopped-grafana" } == true)
        #expect(stoppedAlerts(monitor).count == 1)
    }

    @MainActor @Test func untilRunningMuteSurvivesCachedDataAndClearsOnReturn() async {
        let monitor = makeMonitor()
        ScriptedPrometheus.containers.withLock { $0 = [("grafana", 60)] }
        await monitor.refresh()
        monitor.muteContainerAlert("grafana", duration: .untilRunning)
        #expect(monitor.isContainerAlertMuted("grafana"))
        monitor.advanceClock(to: Date().addingTimeInterval(35))
        #expect(monitor.isContainerAlertMuted("grafana"))
        #expect(stoppedAlerts(monitor).isEmpty)
        ScriptedPrometheus.containers.withLock { $0 = [] }
        await monitor.refresh()
        #expect(monitor.isContainerAlertMuted("grafana"))
        // The scripted exporter reports a newer observation; avoid waiting for a real scrape.
        ScriptedPrometheus.containers.withLock { $0 = [("grafana", -1)] }
        await monitor.refresh()
        #expect(!monitor.isContainerAlertMuted("grafana"))
        #expect(stoppedAlerts(monitor).isEmpty)
    }
}
