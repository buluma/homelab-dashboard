import Foundation
import Synchronization
import Testing
@testable import HeimdalDashboard

private final class FixtureProtocol: URLProtocol, @unchecked Sendable {
    struct Response: Sendable { let status: Int; let data: Data }
    static let responses = Mutex<[String: Response]>([:])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let path = request.url!.path
        let result = Self.responses.withLock { $0[path] } ?? Response(status: 503, data: Data())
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
        let model = AppModel(defaults: defaults, startImmediately: false, session: session)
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

    @Test(.enabled(if: ProcessInfo.processInfo.environment["HEIMDAL_LIVE_TEST"] == "1"))
    func livePrometheusSmoke() async throws {
        let client = PrometheusClient(baseURL: try PrometheusClient.endpoint("http://100.110.136.4:9091"))
        let metrics = try HostMetrics.decode(await client.query(MetricsQueries.host(instance: "node-exporter:9100")))
        #expect(metrics.cpu != nil)
        #expect((metrics.memoryTotal ?? 0) > 0)
        #expect((metrics.diskTotal ?? 0) > 0)
        let targets = try await client.targets()
        #expect(!targets.isEmpty)
        #expect(targets.contains { $0.job == "node-exporter" })
        let containers = try await client.query(MetricsQueries.containers)
        #expect(!MetricsQueries.decodeContainers(containers).isEmpty)
        let history = try await client.history(instance: "node-exporter:9100", now: Date())
        #expect(!history.isEmpty)
    }
}
