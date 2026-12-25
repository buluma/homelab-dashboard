import Foundation
import Synchronization
import Testing
@testable import HomelabDashboard

private final class FixtureProtocol: URLProtocol, @unchecked Sendable {
    struct Response: Sendable { let status: Int; let data: Data }
    static let responses = Mutex<[String: Response]>([:])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let expression = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "query" }?.value ?? ""
        let path = request.url!.path + (expression.contains("pihole_dns_queries_today") ? "/pihole" : "")
        let result = Self.responses.withLock { $0[(request.url!.host ?? "") + path] ?? $0[path] } ?? Response(status: 503, data: Data())
        let response = HTTPURLResponse(url: request.url!, statusCode: result.status, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: result.data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Suite(.serialized)
struct MonitoringTests {
    private func decode(_ json: String) throws -> [Series] {
        try JSONDecoder().decode(Envelope<QueryResult>.self, from: Data(json.utf8)).checked().result
    }

    @Test func vectorParsingAndNonFiniteValues() throws {
        let rows = try decode(#"{"status":"success","data":{"resultType":"vector","result":[{"metric":{"dashboard_metric":"cpu"},"value":[123,"12.5"]},{"metric":{"dashboard_metric":"memory"},"value":[123,"NaN"]}]}}"#)
        let metrics = try HostMetrics.decode(rows)
        #expect(metrics.cpu == 12.5)
        #expect(metrics.memoryPercent == nil)
    }

    @Test func ambiguousHostIsRejected() throws {
        let rows = try decode(#"{"status":"success","data":{"resultType":"vector","result":[{"metric":{"dashboard_metric":"memory","instance":"one"},"value":[123,"20"]},{"metric":{"dashboard_metric":"memory","instance":"two"},"value":[123,"30"]}]}}"#)
        #expect(throws: MonitorError.self) { try HostMetrics.decode(rows) }
    }

    @Test func containerResourcesJoinByName() throws {
        let rows = try decode(#"{"status":"success","data":{"resultType":"vector","result":[{"metric":{"dashboard_metric":"seen","name":"grafana"},"value":[123,"100"]},{"metric":{"dashboard_metric":"cpu","name":"grafana"},"value":[123,"1.5"]},{"metric":{"dashboard_metric":"memory","name":"grafana"},"value":[123,"1024"]},{"metric":{"dashboard_metric":"cpu","name":"old"},"value":[123,"2"]}]}}"#)
        let containers = MetricsQueries.decodeContainers(rows)
        #expect(containers.count == 1)
        #expect(containers[0].name == "grafana")
        #expect(containers[0].cpu == 1.5)
        #expect(containers[0].memory == 1024)
        #expect(containers[0].isRecent(at: Date(timeIntervalSince1970: 150)))
        #expect(!containers[0].isRecent(at: Date(timeIntervalSince1970: 200)))
    }

    @Test func staleTargetCannotBeHealthy() throws {
        let target = try JSONDecoder().decode(MonitoredTarget.self, from: Data(#"{"labels":{"job":"grafana","instance":"grafana:3000"},"health":"up","lastScrape":"2026-10-09T00:00:00Z","scrapeInterval":"15s","lastScrapeDuration":0.005,"scrapeUrl":"http://example.test/metrics?token=secret"}"#.utf8))
        let start = ISO8601DateFormatter().date(from: "2026-10-09T00:00:00Z")!
        #expect(target.state(at: start.addingTimeInterval(30)) == .up)
        #expect(target.state(at: start.addingTimeInterval(100)) == .unknown)
        #expect(target.job == "grafana")
    }

    @Test func scrapeIntervalsParseEveryPrometheusDurationForm() {
        #expect(MonitoredTarget.intervalSeconds("15s") == 15)
        #expect(MonitoredTarget.intervalSeconds("1m30s") == 90)
        #expect(MonitoredTarget.intervalSeconds("500ms") == 0.5)
        #expect(MonitoredTarget.intervalSeconds("2h") == 7200)
        #expect(MonitoredTarget.intervalSeconds("1h30m15s") == 5415)
        #expect(MonitoredTarget.intervalSeconds("1d") == 86400)
        // Anything unreadable falls back to a common default rather than marking the target stale at once.
        #expect(MonitoredTarget.intervalSeconds("") == 30)
        #expect(MonitoredTarget.intervalSeconds("soon") == 30)
        #expect(MonitoredTarget.intervalSeconds("15") == 30)
        #expect(MonitoredTarget.intervalSeconds("0s") == 30)
    }

    @Test func aSlowlyScrapedTargetIsNotStaleBetweenItsScrapes() throws {
        func target(lastScrape: String) throws -> MonitoredTarget {
            try JSONDecoder().decode(MonitoredTarget.self, from: Data(#"{"labels":{"job":"slow","instance":"slow:1"},"health":"up","lastScrape":"\#(lastScrape)","scrapeInterval":"1m30s","lastScrapeDuration":0.005}"#.utf8))
        }
        let start = ISO8601DateFormatter().date(from: "2026-10-09T00:00:00Z")!
        let slow = try target(lastScrape: "2026-10-09T00:00:00.123456789Z")
        #expect(abs(try #require(slow.scrapeDate).timeIntervalSince(start) - 0.123) < 0.001)
        #expect(slow.state(at: start.addingTimeInterval(200)) == .up)
        #expect(slow.state(at: start.addingTimeInterval(280)) == .unknown)
        let unreadable = try target(lastScrape: "never")
        #expect(unreadable.scrapeDate == nil)
        #expect(unreadable.state(at: start) == .unknown)
    }

    @Test func dashboardLinkRowsAreCleanedAndExplainedOnSave() throws {
        var profile = HostProfile(name: "A", endpoint: "https://metrics.example", nodeInstance: "a:9100")
        let grafana = DashboardLink(title: "Grafana", address: "https://grafana.example/")
        // A row left blank is dropped, and so is an exact repeat, which would share an identity with the first.
        profile.customLinks = [grafana, DashboardLink(title: " ", address: ""), DashboardLink(title: " Grafana ", address: "https://grafana.example/")]
        #expect(try profile.validated().customLinks == [grafana])
        profile.customLinks = [DashboardLink(title: "", address: "https://grafana.example/")]
        #expect(throws: ProfileError.invalidLink) { try profile.validated() }
        profile.customLinks = [DashboardLink(title: "Grafana", address: "grafana")]
        #expect(throws: ProfileError.invalidLink) { try profile.validated() }
        #expect(ProfileError.invalidLink.localizedDescription.contains("link"))
    }

    @Test func endpointValidationAndSelectorEscaping() throws {
        #expect(try PrometheusClient.endpoint(" http://100.110.136.4:9091 ").host == "100.110.136.4")
        for invalid in ["file:///tmp/x", "https://name:password@example.com", "http://example.com/?token=secret", "not a URL"] {
            #expect(throws: MonitorError.self) { try PrometheusClient.endpoint(invalid) }
        }
        let hostile = "test\"} or up #"
        #expect(MetricsQueries.host(instance: hostile).contains("instance=\"test\\\"} or up #\""))
    }

    @Test func apiErrorIsNotAnEmptySuccess() {
        #expect(throws: MonitorError.self) {
            try JSONDecoder().decode(Envelope<QueryResult>.self,
                                     from: Data(#"{"status":"error","errorType":"bad_data","error":"private details"}"#.utf8)).checked()
        }
    }

    @MainActor @Test func failedRefreshKeepsSnapshotButMarksItUnavailable() async throws {
        let suite = "HeimdalTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FixtureProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let timestamp = ISO8601DateFormatter().string(from: Date())
        let targetJSON = """
        {"status":"success","data":{"activeTargets":[
          {"labels":{"job":"node-exporter","instance":"node-exporter:9100"},"health":"up","lastScrape":"\(timestamp)","scrapeInterval":"15s","lastScrapeDuration":0.01},
          {"labels":{"job":"cadvisor","instance":"cadvisor:8080"},"health":"up","lastScrape":"\(timestamp)","scrapeInterval":"15s","lastScrapeDuration":0.02}
        ]}}
        """
        let queryJSON = #"{"status":"success","data":{"resultType":"vector","result":[{"metric":{"dashboard_metric":"cpu"},"value":[123,"10"]},{"metric":{"dashboard_metric":"memory"},"value":[123,"30"]},{"metric":{"dashboard_metric":"disk"},"value":[123,"84"]}]}}"#
        FixtureProtocol.responses.withLock {
            $0 = ["/api/v1/query": .init(status: 200, data: Data(queryJSON.utf8)),
                  "/api/v1/targets": .init(status: 200, data: Data(targetJSON.utf8)),
                  "/api/v1/query_range": .init(status: 200, data: Data(#"{"status":"success","data":{"resultType":"matrix","result":[]}}"#.utf8))]
        }
        let model = HostMonitor(profile: .heimdal, defaults: defaults, startImmediately: false, session: session)
        #expect(model.health == .waiting)
        await model.refresh()
        #expect(model.error == nil)
        #expect(model.health == .warning)
        #expect(model.alerts.contains { $0.contains("84%") })
        #expect(model.nodeIsFresh)
        let snapshotDate = model.lastUpdated
        FixtureProtocol.responses.withLock { $0 = [:] }
        await model.refresh()
        #expect(model.metrics.cpu == 10)
        #expect(model.lastUpdated == snapshotDate)
        #expect(model.health == .offline)
        #expect(model.isStale)
        #expect(!model.nodeIsFresh)
        #expect(model.error?.contains("503") == true)
        #expect(model.activity.first?.warning == true)
    }

    @MainActor @Test func profilesMigratePersistAndPreventRemovingLastHost() throws {
        let suite = "HeimdalProfiles-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("https://legacy.example", forKey: "prometheusEndpoint")
        defaults.set("legacy:9100", forKey: "nodeInstance")
        let model = AppModel(defaults: defaults, startImmediately: false, seedBuiltIns: false)
        #expect(model.monitors.count == 1)
        #expect(model.selected.endpoint == "https://legacy.example")
        #expect(model.selected.nodeInstance == "legacy:9100")
        let firstID = model.selectedID
        let second = HostProfile(name: "Controller", endpoint: "https://metrics.example", nodeInstance: "controller:9100")
        try model.save(second)
        #expect(model.monitors.count == 2)
        #expect(model.selectedID == second.id)
        let reloaded = AppModel(defaults: defaults, startImmediately: false, seedBuiltIns: false)
        #expect(reloaded.monitors.count == 2)
        #expect(reloaded.selectedID == second.id)
        try model.remove(second.id)
        #expect(model.selectedID == firstID)
        #expect(throws: ProfileError.self) { try model.remove(firstID) }
        #expect(model.monitors.count == 1)
        var invalid = second
        invalid.name = " "
        #expect(throws: ProfileError.self) { try model.save(invalid) }
        #expect(model.monitors.count == 1)
    }

    @Test func queriesScopeBothExportersToTheirHost() {
        let node = MetricsQueries.host(instance: "controller:9100", job: "node")
        #expect(node.contains("job=\"node\",instance=\"controller:9100\""))
        let containers = MetricsQueries.containers(instance: "controller:8080", job: "containers")
        #expect(containers.contains("job=\"containers\",instance=\"controller:8080\""))
        #expect(!containers.contains("cadvisor:8080"))
    }

    @MainActor @Test func hostSnapshotsStaySeparateAndTrayIncludesUnselectedFailures() async throws {
        let suite = "HeimdalIsolation-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("http://first.test", forKey: "prometheusEndpoint")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FixtureProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let timestamp = ISO8601DateFormatter().string(from: Date())
        func query(_ cpu: Int) -> Data {
            Data("""
            {"status":"success","data":{"resultType":"vector","result":[
              {"metric":{"dashboard_metric":"cpu"},"value":[123,"\(cpu)"]},
              {"metric":{"dashboard_metric":"memory"},"value":[123,"30"]},
              {"metric":{"dashboard_metric":"disk"},"value":[123,"20"]}
            ]}}
            """.utf8)
        }
        func targets(_ instance: String) -> Data {
            Data("""
            {"status":"success","data":{"activeTargets":[
              {"labels":{"job":"node-exporter","instance":"\(instance)"},"health":"up","lastScrape":"\(timestamp)","scrapeInterval":"15s","lastScrapeDuration":0.01},
              {"labels":{"job":"cadvisor","instance":"cadvisor:8080"},"health":"up","lastScrape":"\(timestamp)","scrapeInterval":"15s","lastScrapeDuration":0.02}
            ]}}
            """.utf8)
        }
        FixtureProtocol.responses.withLock {
            $0 = ["first.test/api/v1/query": .init(status: 200, data: query(10)),
                  "first.test/api/v1/targets": .init(status: 200, data: targets("node-exporter:9100")),
                  "second.test/api/v1/query": .init(status: 200, data: query(20)),
                  "second.test/api/v1/targets": .init(status: 200, data: targets("second:9100")),
                  "/api/v1/query_range": .init(status: 200, data: Data(#"{"status":"success","data":{"resultType":"matrix","result":[]}}"#.utf8))]
        }
        let model = AppModel(defaults: defaults, startImmediately: false, session: session, seedBuiltIns: false)
        let first = model.selected
        await first.refresh()
        #expect(first.health == .good)
        let secondProfile = HostProfile(name: "Second", endpoint: "http://second.test", nodeInstance: "second:9100")
        try model.save(secondProfile)
        let second = model.selected
        await second.refresh()
        #expect(second.metrics.cpu == 20)
        #expect(first.metrics.cpu == 10)
        #expect(second.targets.count == 1)
        #expect(second.health == .good) // cAdvisor is optional for this profile.
        let missing = HostMonitor(profile: HostProfile(name: "Missing", endpoint: "http://second.test", nodeInstance: "missing:9100"),
                                  defaults: defaults, startImmediately: false, session: session)
        await missing.refresh()
        #expect(missing.alerts.contains("No scrape targets match this host profile."))
        #expect(!missing.alerts.contains("Prometheus has no active scrape targets."))
        model.select(first.profile.id)
        #expect(model.selected.metrics.cpu == 10)
        FixtureProtocol.responses.withLock { _ = $0.removeValue(forKey: "second.test/api/v1/query") }
        await second.refresh()
        #expect(model.selected.health == .good)
        #expect(model.fleetHealth == .offline)
        #expect(model.attentionCount == 1)
        #expect(second.metrics.cpu == 20)
        #expect(first.metrics.cpu == 10)
    }

    @MainActor @Test func unreadableSavedProfilesAreBackedUpBeforeBeingReplaced() throws {
        let suite = "HomelabUnreadable-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        // A payload this build cannot decode, as an older build would see profiles written by a newer one.
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode([HostProfile.controller, .piHole])) as! [[String: Any]]
        json[0].removeValue(forKey: "nodeJob")
        let stored = try JSONSerialization.data(withJSONObject: json)
        defaults.set(stored, forKey: "hostProfiles")
        let model = AppModel(defaults: defaults, startImmediately: false, seedBuiltIns: false)
        #expect(model.monitors.count == 1)
        #expect(model.savedProfilesWereUnreadable)
        #expect(defaults.data(forKey: "hostProfilesBackup") == stored)
        // The backup survives later launches and saves; only the first unreadable payload is the user's real data.
        try model.save(HostProfile(name: "Extra", endpoint: "https://metrics.example", nodeInstance: "extra:9100"))
        _ = AppModel(defaults: defaults, startImmediately: false, seedBuiltIns: false)
        #expect(defaults.data(forKey: "hostProfilesBackup") == stored)
    }

    @MainActor @Test func profilesFailingValidationAreBackedUpAndReadableOnesKept() throws {
        let suite = "HomelabInvalid-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var broken = HostProfile.piHole
        broken.endpoint = "not a url"
        let stored = try JSONEncoder().encode([HostProfile.controller, broken])
        defaults.set(stored, forKey: "hostProfiles")
        let model = AppModel(defaults: defaults, startImmediately: false, seedBuiltIns: false)
        #expect(model.monitors.map(\.profile.name) == ["Controller"])
        #expect(model.savedProfilesWereUnreadable)
        #expect(defaults.data(forKey: "hostProfilesBackup") == stored)
    }

    @MainActor @Test func readableProfilesLeaveNoBackup() throws {
        let suite = "HomelabReadable-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(try JSONEncoder().encode([HostProfile.controller]), forKey: "hostProfiles")
        let model = AppModel(defaults: defaults, startImmediately: false, seedBuiltIns: false)
        #expect(!model.savedProfilesWereUnreadable)
        #expect(defaults.data(forKey: "hostProfilesBackup") == nil)
    }

    @MainActor @Test func removingAHostForgetsItsStoredStateButNotOtherHosts() throws {
        let suite = "HomelabForget-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let kept = HostProfile.controller, removed = HostProfile.piHole
        defaults.set(try JSONEncoder().encode([kept, removed]), forKey: "hostProfiles")
        defaults.set(Date(), forKey: "lastSeen." + kept.id.uuidString)
        defaults.set(Date(), forKey: "lastSeen." + removed.id.uuidString)
        let model = AppModel(defaults: defaults, startImmediately: false, seedBuiltIns: false)
        for monitor in model.monitors { monitor.muteContainerAlert("grafana", duration: .forever) }
        try model.remove(removed.id)
        #expect(defaults.object(forKey: "lastSeen." + removed.id.uuidString) == nil)
        #expect(defaults.object(forKey: "lastSeen." + kept.id.uuidString) != nil)
        let mutes = try JSONSerialization.jsonObject(with: try #require(defaults.data(forKey: "containerAlertMutes"))) as! [String: Any]
        #expect(Array(mutes.keys) == [kept.id.uuidString + "|grafana"])
        #expect(model.monitors[0].isContainerAlertMuted("grafana"))
    }

    @MainActor @Test func appWideSettingsAreSharedByEveryHostAndPersisted() throws {
        let suite = "HomelabSettings-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(500.0, forKey: "pollInterval") // Out of range values are clamped on load.
        defaults.set(try JSONEncoder().encode([HostProfile.controller, .piHole]), forKey: "hostProfiles")
        let model = AppModel(defaults: defaults, startImmediately: false, seedBuiltIns: false)
        #expect(model.interval == 120)
        #expect(model.monitors.allSatisfy { $0.settings === model.settings })
        model.diskThreshold = 60
        model.interval = 15
        model.accent = .orange
        #expect(model.monitors.allSatisfy { $0.diskThreshold == 60 && $0.interval == 15 && $0.accent == .orange })
        try model.save(HostProfile(name: "Extra", endpoint: "https://metrics.example", nodeInstance: "extra:9100"))
        #expect(model.selected.settings === model.settings)
        #expect(model.selected.diskThreshold == 60)
        let reloaded = AppModel(defaults: defaults, startImmediately: false, seedBuiltIns: false)
        #expect(reloaded.diskThreshold == 60)
        #expect(reloaded.interval == 15)
        #expect(reloaded.accent == .orange)
    }

    @MainActor @Test func builtInHostsSeedOnceAndPreserveOlderProfiles() throws {
        let suite = "HomelabSeed-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let original = HostProfile.heimdal
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode([original])) as! [[String: Any]]
        json[0].removeValue(forKey: "customLinks") // Simulate a profile saved before custom links existed.
        defaults.set(try JSONSerialization.data(withJSONObject: json), forKey: "hostProfiles")
        defaults.set(original.id.uuidString, forKey: "selectedHostID")
        let model = AppModel(defaults: defaults, startImmediately: false)
        #expect(model.monitors.count == 4)
        #expect(model.selectedID == original.id)
        let controller = try #require(model.monitors.first { $0.profile.name == "Controller" })
        #expect(controller.profile.nodeJob == "ctrl-node-exporter")
        #expect(controller.profile.dashboardLinks.contains { $0.address.contains(":8082/admin/") })
        let pihole = try #require(model.monitors.first { $0.profile.name == "Pi-hole" })
        #expect(pihole.profile.containerInstance == "10.0.0.198:8080")
        let huginn = try #require(model.monitors.first { $0.profile.name == "Huginn" })
        #expect(huginn.profile.nodeJob == "raspberrypi")
        try model.remove(controller.profile.id)
        let reloaded = AppModel(defaults: defaults, startImmediately: false)
        #expect(reloaded.monitors.count == 3) // Removed built-ins must not reappear.
        #expect(reloaded.selectedID == original.id)
    }

    @MainActor @Test func huginnJoinsExistingHostsOnceWithoutRestoringRemovedOnes() throws {
        let suite = "HuginnSeed-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        // An app from before Huginn, where the user had removed Controller.
        let kept = [HostProfile.heimdal, .piHole]
        defaults.set(try JSONEncoder().encode(kept), forKey: "hostProfiles")
        defaults.set(1, forKey: "builtInHostsVersion")
        let model = AppModel(defaults: defaults, startImmediately: false)
        #expect(model.monitors.map(\.profile.name) == ["Heimdal", "Pi-hole", "Huginn"])
        #expect(model.monitors.prefix(2).map(\.profile.id) == kept.map(\.id))
        try model.remove(try #require(model.monitors.last).profile.id)
        let reloaded = AppModel(defaults: defaults, startImmediately: false)
        #expect(reloaded.monitors.map(\.profile.name) == ["Heimdal", "Pi-hole"])
    }

    @MainActor @Test func huginnIsNotDuplicatedWhenAlreadyAddedByHand() throws {
        let suite = "HuginnByHand-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var manual = HostProfile.huginn
        manual.name = "Monitoring Pi"
        defaults.set(try JSONEncoder().encode([HostProfile.heimdal, manual]), forKey: "hostProfiles")
        defaults.set(1, forKey: "builtInHostsVersion")
        let model = AppModel(defaults: defaults, startImmediately: false)
        #expect(model.monitors.map(\.profile.name) == ["Heimdal", "Monitoring Pi"])
    }

    @MainActor @Test func navigationRestoresPageAndHostAndClearsForwardBranch() throws {
        let suite = "Navigation-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = AppModel(defaults: defaults, startImmediately: false)
        let controller = try #require(model.monitors.first { $0.profile.name == "Controller" }).profile.id
        let pihole = try #require(model.monitors.first { $0.profile.name == "Pi-hole" }).profile.id
        #expect(!model.canGoBack && !model.canGoForward)
        model.navigate(to: .overview, hostID: controller)
        model.navigate(to: .services, hostID: pihole)
        model.goBack()
        #expect(model.page == .overview && model.selectedID == controller)
        #expect(model.canGoForward)
        model.navigate(to: .overview, hostID: controller) // Duplicate selection keeps forward history.
        #expect(model.canGoForward)
        model.goForward()
        #expect(model.page == .services && model.selectedID == pihole)
        model.goBack()
        model.page = .settings
        #expect(!model.canGoForward)
        model.goForward()
        #expect(model.page == .settings)
        model.goBack()
        #expect(model.page == .overview && model.selectedID == controller)
        model.goBack()
        #expect(model.page == .fleet && !model.canGoBack)
        model.goBack()
        #expect(model.page == .fleet)
        let reloaded = AppModel(defaults: defaults, startImmediately: false)
        #expect(!reloaded.canGoBack && !reloaded.canGoForward)
    }

    @MainActor @Test func navigationPrunesDeletedHostsAndIgnoresInvalidHosts() throws {
        let suite = "NavigationDeletion-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = AppModel(defaults: defaults, startImmediately: false)
        let first = model.selectedID
        let second = model.monitors[1].profile.id
        model.navigate(to: .overview, hostID: second)
        model.page = .services
        model.goBack()
        try model.remove(second)
        #expect(model.selectedID == first && !model.canGoForward)
        model.selectedID = second
        #expect(model.selectedID == first)
        model.goBack()
        #expect(model.page == .fleet && model.selectedID == first)
        #expect(!model.canGoBack)
    }

    @MainActor @Test func controllerPiHoleMigrationPreservesCustomSettings() throws {
        let suite = "ControllerPiHole-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var old = HostProfile.controller
        old.piHoleJob = nil; old.piHoleInstance = nil
        var custom = HostProfile.controller
        custom.piHoleJob = "custom-dns"; custom.piHoleInstance = "custom:9617"
        defaults.set(try JSONEncoder().encode([old, custom]), forKey: "hostProfiles")
        defaults.set(1, forKey: "builtInHostsVersion")
        defaults.set(1, forKey: "piHoleProfilesVersion")
        let model = AppModel(defaults: defaults, startImmediately: false)
        #expect(model.monitors[0].profile.piHoleJob == "pihole")
        #expect(model.monitors[0].profile.piHoleInstance == "pihole-exporter:9617")
        #expect(model.monitors[1].profile.piHoleJob == "custom-dns")
        #expect(model.monitors[1].profile.piHoleInstance == "custom:9617")
        var disabled = model.monitors[0].profile
        disabled.piHoleJob = nil; disabled.piHoleInstance = nil
        try model.save(disabled)
        let reloaded = AppModel(defaults: defaults, startImmediately: false)
        #expect(reloaded.monitors[0].profile.piHoleJob == nil)
    }

    @Test func alertsUseStableIdentityAndSuppressBaselineNotifications() {
        var tracker = AlertTracker()
        let first = MonitorAlert(id: "disk", kind: .resource, message: "84% used")
        let baseline = tracker.update([first])
        #expect(baseline.isBaseline)
        #expect(baseline.raised.count == 1)
        let drift = tracker.update([MonitorAlert(id: "disk", kind: .resource, message: "85% used")])
        #expect(drift.isEmpty)
        let scrape = MonitorAlert(id: "scrape-one", kind: .scrape, message: "Scrape down")
        let change = tracker.update([first, scrape])
        #expect(!change.isBaseline)
        #expect(change.raised.map(\.id) == ["scrape-one"])
        #expect(tracker.update([]).resolved.count == 2)
        #expect(tracker.update([]).isEmpty)
    }

    @Test func diskTrendHandlesGrowthRecoveryAndShortHistory() {
        let start = Date(timeIntervalSince1970: 1000)
        let growing = (0...4).map { HistoryPoint(metric: "disk", date: start.addingTimeInterval(Double($0) * 21600), value: 60 + Double($0) * 5) }
        let trend = DiskTrend.calculate(growing, capacity: 1000, available: 200)
        #expect(trend.change == 20)
        #expect(abs((trend.bytesPerDay ?? 0) - 200) < 0.01)
        #expect(abs((trend.daysUntilFull ?? 0) - 1) < 0.01)
        let declining = growing.map { HistoryPoint(metric: "disk", date: $0.date, value: 100 - $0.value) }
        #expect(DiskTrend.calculate(declining, capacity: 1000, available: 200).daysUntilFull == nil)
        let short = (0...2).map { HistoryPoint(metric: "disk", date: start.addingTimeInterval(Double($0) * 60), value: 80) }
        #expect(DiskTrend.calculate(short, capacity: 1000, available: 200).change == nil)
        #expect(DiskTrend.calculate(growing, capacity: nil, available: nil).bytesPerDay == nil)
    }

    @Test func piHoleDecodingMissingStatusAndAmbiguousInstances() throws {
        let stats = try PiHoleMetrics.decode(decode(#"{"status":"success","data":{"resultType":"vector","result":[{"metric":{"dashboard_metric":"queries"},"value":[123,"12345"]},{"metric":{"dashboard_metric":"blocked"},"value":[123,"1000"]},{"metric":{"dashboard_metric":"blocked_percent"},"value":[123,"8.1"]},{"metric":{"dashboard_metric":"blocking"},"value":[123,"1"]}]}}"#))
        #expect(stats.isComplete)
        #expect(stats.blocking == true)
        #expect(stats.queries == 12345)
        #expect(try !PiHoleMetrics.decode([]).isComplete)
        let duplicate = try decode(#"{"status":"success","data":{"resultType":"vector","result":[{"metric":{"dashboard_metric":"queries"},"value":[123,"1"]},{"metric":{"dashboard_metric":"queries"},"value":[123,"2"]}]}}"#)
        #expect(throws: MonitorError.self) { try PiHoleMetrics.decode(duplicate) }
    }

    @MainActor @Test func resourceHysteresisAndPiHoleFailureDoNotLoseHostSnapshot() async throws {
        let suite = "HomelabAlerts-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FixtureProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let timestamp = ISO8601DateFormatter().string(from: Date())
        let targets = Data("""
        {"status":"success","data":{"activeTargets":[
        {"labels":{"job":"node-exporter","instance":"node-exporter:9100"},"health":"up","lastScrape":"\(timestamp)","scrapeInterval":"15s","lastScrapeDuration":0.01},
        {"labels":{"job":"pihole","instance":"pihole-exporter:9617"},"health":"up","lastScrape":"\(timestamp)","scrapeInterval":"15s","lastScrapeDuration":0.01}
        ]}}
        """.utf8)
        func hostData(_ disk: Double) -> Data {
            Data("""
            {"status":"success","data":{"resultType":"vector","result":[
            {"metric":{"dashboard_metric":"cpu"},"value":[123,"10"]},
            {"metric":{"dashboard_metric":"memory"},"value":[123,"20"]},
            {"metric":{"dashboard_metric":"disk"},"value":[123,"\(disk)"]}]}}
            """.utf8)
        }
        FixtureProtocol.responses.withLock { $0 = ["/api/v1/query": .init(status: 200, data: hostData(84)), "/api/v1/targets": .init(status: 200, data: targets)] }
        var profile = HostProfile.piHole
        profile.containerInstance = ""
        let monitor = HostMonitor(profile: profile, defaults: defaults, startImmediately: false, session: session)
        await monitor.refresh()
        #expect(monitor.nodeIsFresh)
        #expect(monitor.piHoleError != nil)
        #expect(monitor.error == nil)
        #expect(monitor.activeAlerts.contains { $0.id == "resource-disk" })
        let eventCount = monitor.activity.count
        FixtureProtocol.responses.withLock { $0["/api/v1/query"] = .init(status: 200, data: hostData(85)) }
        await monitor.refresh()
        #expect(monitor.activity.count == eventCount)
        FixtureProtocol.responses.withLock { $0["/api/v1/query"] = .init(status: 200, data: hostData(79)) }
        await monitor.refresh()
        #expect(monitor.activeAlerts.contains { $0.id == "resource-disk" })
        FixtureProtocol.responses.withLock { $0["/api/v1/query"] = .init(status: 200, data: hostData(77)) }
        await monitor.refresh()
        #expect(!monitor.activeAlerts.contains { $0.id == "resource-disk" })
        #expect(monitor.activeAlerts.contains { $0.kind == .monitoring })
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["HOMELAB_LIVE_TEST"] == "1" || ProcessInfo.processInfo.environment["HEIMDAL_LIVE_TEST"] == "1"))
    func livePrometheusSmoke() async throws {
        for profile in [HostProfile.heimdal, .controller, .piHole, .huginn] {
            let client = PrometheusClient(baseURL: try PrometheusClient.endpoint(profile.endpoint))
            let metrics = try HostMetrics.decode(await client.query(MetricsQueries.host(instance: profile.nodeInstance, job: profile.nodeJob)))
            #expect(metrics.cpu != nil)
            #expect((metrics.memoryTotal ?? 0) > 0)
            #expect((metrics.diskTotal ?? 0) > 0)
            let targets = try await client.targets()
            #expect(targets.contains { $0.job == profile.nodeJob && $0.instance == profile.nodeInstance })
            let containers = try await client.query(MetricsQueries.containers(instance: profile.containerInstance, job: profile.containerJob))
            #expect(!MetricsQueries.decodeContainers(containers).isEmpty)
            let history = try await client.history(instance: profile.nodeInstance, now: Date(), job: profile.nodeJob)
            #expect(!history.isEmpty)
            let disk = try await client.diskHistory(instance: profile.nodeInstance, now: Date(), job: profile.nodeJob)
            #expect(!disk.isEmpty)
            if let job = profile.piHoleJob, let instance = profile.piHoleInstance {
                let stats = try await client.piHole(job: job, instance: instance)
                #expect(stats.isComplete)
                #expect((stats.queries ?? 0) > 0)
            }
        }
    }
}
