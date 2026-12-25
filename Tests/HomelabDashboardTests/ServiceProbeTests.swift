import Foundation
import Synchronization
import Testing
@testable import HomelabDashboard

/// Answers probes by port and serves just enough Prometheus for a snapshot to count as fresh.
private final class ProbeStub: URLProtocol, @unchecked Sendable {
    enum Reply: Sendable { case status(Int), fail(URLError.Code) }
    static let replies = Mutex<[Int: Reply]>([:])
    static let probed = Mutex<[URLRequest]>([])
    static let prometheusDown = Mutex(false)
    /// Probes to these ports are answered only after `release` is signalled, so a test can act while one is in flight.
    static let held = Mutex<Set<Int>>([])
    static let release = DispatchSemaphore(value: 0)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        if url.port == 9091 {
            if Self.prometheusDown.withLock({ $0 }) {
                client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
                return
            }
            let stamp = ISO8601DateFormatter().string(from: Date())
            let body = url.path == "/api/v1/targets"
                ? #"{"status":"success","data":{"activeTargets":[{"labels":{"job":"ctrl-node-exporter","instance":"node-exporter:9100"},"health":"up","lastScrape":"\#(stamp)","scrapeInterval":"15s","lastScrapeDuration":0.01}]}}"#
                : url.path == "/api/v1/query_range"
                    ? #"{"status":"success","data":{"resultType":"matrix","result":[]}}"#
                    : #"{"status":"success","data":{"resultType":"vector","result":[{"metric":{"dashboard_metric":"cpu"},"value":[1,"10"]},{"metric":{"dashboard_metric":"memory"},"value":[1,"30"]},{"metric":{"dashboard_metric":"disk"},"value":[1,"40"]}]}}"#
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        Self.probed.withLock { $0.append(request) }
        if Self.held.withLock({ $0.contains(url.port ?? 80) }) {
            DispatchQueue.global().async { Self.release.wait(); self.reply(to: url) }
        } else {
            reply(to: url)
        }
    }
    private func reply(to url: URL) {
        switch Self.replies.withLock({ $0[url.port ?? 80] }) ?? .fail(.cannotConnectToHost) {
        case .status(let code):
            let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data("<html>big page</html>".utf8))
            client?.urlProtocolDidFinishLoading(self)
        case .fail(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        }
    }
    override func stopLoading() {}
}

private func stubbedSession() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [ProbeStub.self]
    return URLSession(configuration: configuration)
}

private let when = Date(timeIntervalSince1970: 5_000)

@Suite(.serialized)
struct ServiceProbeTests {
    private func probe(_ reply: ProbeStub.Reply) async -> ProbeResult {
        ProbeStub.replies.withLock { $0 = [3000: reply] }
        return await ServiceProber(session: stubbedSession()).probe(URL(string: "http://100.117.132.92:3000/")!, now: when)
    }

    @Test func aSuccessfulResponseIsUpWithItsStatusAndLatency() async {
        let result = await probe(.status(200))
        #expect(result.isUp)
        #expect(result.statusCode == 200)
        #expect(result.latency != nil)
        #expect(result.checkedAt == when)
    }

    @Test func aServiceThatDemandsLoginIsStillAnswering() async {
        for code in [301, 401, 403, 404] {
            let result = await probe(.status(code))
            #expect(result.isUp, "HTTP \(code) means something is listening")
            #expect(result.statusCode == code)
        }
    }

    @Test func serverErrorsAreDownWithTheCodeInTheDetail() async {
        for code in [500, 502, 503] {
            let result = await probe(.status(code))
            #expect(!result.isUp)
            #expect(result.detail == "HTTP \(code)")
        }
    }

    @Test func connectionFailuresAreDownAndExplained() async {
        let refused = await probe(.fail(.cannotConnectToHost))
        #expect(!refused.isUp)
        #expect(refused.statusCode == nil)
        #expect(refused.detail == "connection refused")
        #expect(await probe(.fail(.timedOut)).detail == "timed out")
        #expect(await probe(.fail(.serverCertificateUntrusted)).detail == "certificate not trusted")
        #expect(await probe(.fail(.appTransportSecurityRequiresSecureConnection)).detail?.contains("HTTPS") == true)
    }

    @Test func theProbeIsABoundedUncachedGetWithoutCredentials() async {
        ProbeStub.probed.withLock { $0 = [] }
        _ = await probe(.status(200))
        let request = ProbeStub.probed.withLock { $0 }.first
        #expect(request?.httpMethod == "GET")
        #expect(request?.timeoutInterval == 5)
        #expect(request?.cachePolicy == .reloadIgnoringLocalCacheData)
        #expect(request?.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func oneFailureIsNotDownButTwoInARowAre() {
        var tracker = ProbeTracker()
        let bad = ProbeResult(isUp: false, statusCode: 502, latency: 0.1, detail: "HTTP 502", checkedAt: when)
        let good = ProbeResult(isUp: true, statusCode: 200, latency: 0.1, detail: nil, checkedAt: when)
        tracker.record(bad, for: "grafana")
        #expect(!tracker.isDown("grafana"))
        tracker.record(bad, for: "grafana")
        #expect(tracker.isDown("grafana"))
        tracker.record(good, for: "grafana")
        #expect(!tracker.isDown("grafana"))
        tracker.record(bad, for: "grafana")
        #expect(!tracker.isDown("grafana"), "a success resets the count")
        #expect(!tracker.isDown("never probed"))
        #expect(tracker.result(for: "grafana") == bad)
    }

    /// Read-only: one GET per linked address on every built-in host, over the real network and ATS rules.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HOMELAB_LIVE_TEST"] == "1"))
    func liveProbesOfEveryBuiltInHostsLinks() async {
        for profile in [HostProfile.heimdal, .controller, .piHole, .huginn] {
            let prober = ServiceProber()
            var up = 0
            for link in profile.dashboardLinks {
                let result = await prober.probe(link.url!)
                print("\(profile.name) \(link.title): \(result.isUp ? "up" : "down") \(result.statusCode.map(String.init) ?? "-") \(result.detail ?? "")")
                if result.isUp { up += 1 }
            }
            #expect(profile.dashboardLinks.isEmpty || up > 0, "\(profile.name): no linked service answered")
        }
    }

    // MARK: HostMonitor wiring

    @MainActor private func makeMonitor() -> HostMonitor {
        HostMonitor(profile: .controller, defaults: UserDefaults(suiteName: "probe-\(UUID().uuidString)")!,
                    startImmediately: false, session: stubbedSession(), runner: NoSSH())
    }
    @MainActor private func serviceAlerts(_ monitor: HostMonitor) -> [MonitorAlert] { monitor.activeAlerts.filter { $0.kind == .service } }

    @MainActor @Test func aServiceThatKeepsFailingRaisesAnAlertAndRecoveryResolvesIt() async {
        // Controller links: Grafana 3000, Portainer 9000, Pi-hole 8082, Uptime Kuma 3001.
        ProbeStub.replies.withLock { $0 = [3000: .status(200), 9000: .status(200), 8082: .status(200), 3001: .status(200)] }
        let monitor = makeMonitor()
        await monitor.refresh()
        await monitor.refreshProbes()
        #expect(monitor.error == nil)
        #expect(serviceAlerts(monitor).isEmpty)
        #expect(monitor.probeResults.count == 4)

        ProbeStub.replies.withLock { $0[9000] = .status(502) }
        await monitor.refreshProbes()
        #expect(serviceAlerts(monitor).isEmpty, "one failed probe could be a blip")
        await monitor.refreshProbes()
        let alert = serviceAlerts(monitor).first
        #expect(alert?.message == "Portainer is not responding: HTTP 502.")
        #expect(monitor.health == .warning)

        ProbeStub.replies.withLock { $0[9000] = .status(200) }
        await monitor.refreshProbes()
        #expect(serviceAlerts(monitor).isEmpty)
        #expect(monitor.activity.contains { $0.text.hasPrefix("Resolved: Portainer is not responding") })
    }

    @MainActor @Test func aMonitoringOutageDoesNotResolveAServiceAlert() async {
        defer { ProbeStub.prometheusDown.withLock { $0 = false } }
        ProbeStub.replies.withLock { $0 = [3000: .status(200), 9000: .status(502), 8082: .status(200), 3001: .status(200)] }
        let monitor = makeMonitor()
        await monitor.refresh()
        await monitor.refreshProbes()
        await monitor.refreshProbes()
        #expect(serviceAlerts(monitor).count == 1)

        ProbeStub.prometheusDown.withLock { $0 = true }
        await monitor.refresh()
        #expect(monitor.error != nil)
        #expect(!monitor.activity.contains { $0.text.hasPrefix("Resolved: Portainer") }, "an outage is not a recovery")

        ProbeStub.prometheusDown.withLock { $0 = false }
        await monitor.refresh()
        #expect(serviceAlerts(monitor).count == 1, "still failing once Prometheus is back")
    }

    @MainActor @Test func probesDoNotRaiseServiceAlertsBeforeThereIsAFreshSnapshot() async {
        ProbeStub.replies.withLock { $0 = [:] }
        let monitor = makeMonitor()
        await monitor.refreshProbes()
        await monitor.refreshProbes()
        #expect(serviceAlerts(monitor).isEmpty)
        #expect(monitor.probeResults.count == 4, "results are still shown")
    }

    @MainActor private func modelWithFailingServices() async throws -> (AppModel, HostMonitor, UserDefaults) {
        let defaults = UserDefaults(suiteName: "probe-edit-\(UUID().uuidString)")!
        defaults.set(try JSONEncoder().encode([HostProfile.controller]), forKey: "hostProfiles")
        ProbeStub.replies.withLock { $0 = [3000: .status(502), 9000: .status(502), 8082: .status(200), 3001: .status(200)] }
        let model = AppModel(defaults: defaults, startImmediately: false, session: stubbedSession(), seedBuiltIns: false, runner: NoSSH())
        let monitor = model.selected
        await monitor.refresh()
        await monitor.refreshProbes()
        await monitor.refreshProbes()
        #expect(serviceAlerts(monitor).count == 2)
        return (model, monitor, defaults)
    }

    @MainActor @Test func editingAHostKeepsItsSnapshotAlertsAndActivity() async throws {
        let (model, monitor, defaults) = try await modelWithFailingServices()
        let snapshot = monitor.lastUpdated
        var edited = monitor.profile
        edited.name = "Core"
        edited.customLinks?.removeAll { $0.title == "Portainer" }
        try model.save(edited)

        #expect(model.selected === monitor, "the same metric source keeps its monitor")
        #expect(monitor.profile.name == "Core")
        #expect(monitor.lastUpdated == snapshot)
        #expect(monitor.metrics.cpu == 10)
        #expect(serviceAlerts(monitor).map(\.message) == ["Grafana is not responding: HTTP 502."])
        #expect(monitor.activity.filter { $0.text.contains("Grafana is not responding") }.count == 1, "a kept alert is not raised again")
        #expect(!monitor.activity.contains { $0.text.hasPrefix("Resolved: Portainer") }, "removing a link is not a recovery")
        #expect(monitor.probeResults.count == 3)
        let reloaded = AppModel(defaults: defaults, startImmediately: false, session: stubbedSession(), seedBuiltIns: false, runner: NoSSH())
        #expect(reloaded.selected.profile == monitor.profile)

        await monitor.refreshProbes()
        #expect(serviceAlerts(monitor).count == 1)
        #expect(!monitor.activity.contains { $0.text.contains("Resolved") })
    }

    @MainActor @Test func retiredServiceStaysUnprobedAndCanBeRestored() async throws {
        let (model, monitor, defaults) = try await modelWithFailingServices()
        let link = try #require(monitor.profile.dashboardLinks.first { $0.title == "Portainer" })
        monitor.retireService(link.id)
        #expect(serviceAlerts(monitor).count == 1)
        #expect(!monitor.activity.contains { $0.text.hasPrefix("Resolved: Portainer") })
        let reloaded = AppModel(defaults: defaults, startImmediately: false, session: stubbedSession(), seedBuiltIns: false, runner: NoSSH()).selected
        #expect(reloaded.retiredServices.contains(link))
        ProbeStub.probed.withLock { $0 = [] }
        await reloaded.refreshProbes()
        #expect(!ProbeStub.probed.withLock { $0 }.contains { $0.url?.port == 9000 })
        reloaded.restoreService(link.id)
        await reloaded.refreshProbes()
        #expect(ProbeStub.probed.withLock { $0 }.contains { $0.url?.port == 9000 })
        _ = model
    }

    @MainActor @Test func aProbeInFlightWhenAServiceIsRetiredDoesNotBringItsAlertBack() async throws {
        let (model, monitor, _) = try await modelWithFailingServices()
        let portainer = try #require(monitor.profile.dashboardLinks.first { $0.title == "Portainer" })
        ProbeStub.probed.withLock { $0 = [] }
        ProbeStub.held.withLock { $0 = [9000] }
        defer { ProbeStub.held.withLock { $0 = [] } }
        let probing = Task { await monitor.refreshProbes() }
        while !ProbeStub.probed.withLock({ $0.contains { $0.url?.port == 9000 } }) { try await Task.sleep(for: .milliseconds(5)) }
        monitor.retireService(portainer.id)
        ProbeStub.release.signal()
        await probing.value

        #expect(monitor.probeResults[portainer.id] == nil)
        #expect(serviceAlerts(monitor).map(\.message) == ["Grafana is not responding: HTTP 502."])
        _ = model
    }

    @MainActor @Test func restoringAServiceIsRecordedInActivity() async throws {
        let (model, monitor, _) = try await modelWithFailingServices()
        let portainer = try #require(monitor.profile.dashboardLinks.first { $0.title == "Portainer" })
        monitor.retireService(portainer.id)
        monitor.restoreService(portainer.id)
        #expect(monitor.activity.contains { $0.text == "Restored service check for Portainer." })
        #expect(monitor.dashboardLinks.contains(portainer))
        _ = model
    }

    @MainActor @Test func aStoppedMonitorStaysStoppedWhenEditedOrRestored() async throws {
        let defaults = UserDefaults(suiteName: "probe-stopped-\(UUID().uuidString)")!
        let monitor = HostMonitor(profile: .controller, defaults: defaults, startImmediately: true, session: stubbedSession(), runner: NoSSH())
        #expect(monitor.isPolling)
        let portainer = try #require(monitor.profile.dashboardLinks.first { $0.title == "Portainer" })
        monitor.retireService(portainer.id)
        monitor.stopPolling()
        monitor.restoreService(portainer.id)
        #expect(!monitor.isPolling)
        var edited = monitor.profile
        edited.name = "Core"
        monitor.apply(edited)
        #expect(!monitor.isPolling)
    }

    @MainActor @Test func editingARetiredLinkKeepsItRetired() async throws {
        let (model, monitor, defaults) = try await modelWithFailingServices()
        let portainer = try #require(monitor.profile.dashboardLinks.first { $0.title == "Portainer" })
        let grafana = try #require(monitor.profile.dashboardLinks.first { $0.title == "Grafana" })
        monitor.retireService(portainer.id)
        monitor.retireService(grafana.id)
        var edited = monitor.profile
        edited.customLinks = edited.customLinks?.map { link in
            switch link.title {
            case "Portainer": DashboardLink(title: "Portainer", address: "http://controller.example:9000/")
            case "Grafana": DashboardLink(title: "Dashboards", address: link.address)
            default: link
            }
        }
        try model.save(edited)

        #expect(Set(monitor.retiredServices.map(\.title)) == ["Portainer", "Dashboards"], "a new address or title is the same service")
        ProbeStub.probed.withLock { $0 = [] }
        await monitor.refreshProbes()
        #expect(!ProbeStub.probed.withLock { $0 }.contains { $0.url?.port == 9000 || $0.url?.port == 3000 })
        #expect(serviceAlerts(monitor).isEmpty)
        let reloaded = AppModel(defaults: defaults, startImmediately: false, session: stubbedSession(), seedBuiltIns: false, runner: NoSSH()).selected
        #expect(Set(reloaded.retiredServices.map(\.title)) == ["Portainer", "Dashboards"])
    }

    @MainActor @Test func retiredLinkKeepsItsStateWhenTheMetricSourceChanges() async throws {
        let (model, monitor, _) = try await modelWithFailingServices()
        let portainer = try #require(monitor.profile.dashboardLinks.first { $0.title == "Portainer" })
        monitor.retireService(portainer.id)
        var edited = monitor.profile
        edited.nodeInstance = "other:9100"
        edited.customLinks = edited.customLinks?.map {
            $0.title == "Portainer" ? DashboardLink(title: "Portainer", address: "http://controller.example:9000/") : $0
        }
        try model.save(edited)
        #expect(model.selected !== monitor)
        #expect(model.selected.retiredServices.map(\.title) == ["Portainer"])
    }

    @MainActor @Test func removingARetiredLinkForgetsItsRetirement() async throws {
        let (model, monitor, defaults) = try await modelWithFailingServices()
        let portainer = try #require(monitor.profile.dashboardLinks.first { $0.title == "Portainer" })
        monitor.retireService(portainer.id)
        var edited = monitor.profile
        edited.customLinks?.removeAll { $0.title == "Portainer" }
        try model.save(edited)
        #expect(monitor.retiredServices.isEmpty)

        edited.customLinks?.append(portainer)
        try model.save(edited)
        #expect(monitor.retiredServices.isEmpty, "a link added again starts checked")
        #expect(monitor.dashboardLinks.contains(portainer))
        let reloaded = AppModel(defaults: defaults, startImmediately: false, session: stubbedSession(), seedBuiltIns: false, runner: NoSSH()).selected
        #expect(reloaded.retiredServices.isEmpty)
    }

    @MainActor @Test func pointingAHostAtAnotherMetricSourceStartsItFresh() async throws {
        let (model, monitor, _) = try await modelWithFailingServices()
        var edited = monitor.profile
        edited.nodeInstance = "other:9100"
        try model.save(edited)
        #expect(model.selected !== monitor)
        #expect(model.selected.lastUpdated == nil)
        #expect(model.selected.activeAlerts.isEmpty)
    }

    @MainActor @Test func hostsWithoutLinksProbeNothing() async {
        var profile = HostProfile.heimdal
        profile.showServiceLinks = false
        let monitor = HostMonitor(profile: profile, defaults: UserDefaults(suiteName: "probe-none-\(UUID().uuidString)")!,
                                  startImmediately: false, session: stubbedSession(), runner: NoSSH())
        ProbeStub.probed.withLock { $0 = [] }
        await monitor.refreshProbes()
        #expect(monitor.probeResults.isEmpty)
        #expect(ProbeStub.probed.withLock { $0 }.isEmpty)
    }
}

private struct NoSSH: SSHRunner {
    func run(arguments: [String]) async throws -> SSHResult { SSHResult(status: 0, stdout: "", stderr: "") }
    func stream(arguments: [String]) -> AsyncThrowingStream<String, Error> { AsyncThrowingStream { $0.finish() } }
}
