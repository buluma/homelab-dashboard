import Foundation
import Synchronization
import Testing
@testable import HomelabDashboard

/// Answers the Pi-hole and drive temperature queries slowly and records when each starts and ends.
private final class SlowSideQueries: URLProtocol, @unchecked Sendable {
    static let events = Mutex<[String]>([])
    static let delay = 0.3

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let expression = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "query" }?.value ?? ""
        let timestamp = ISO8601DateFormatter().string(from: Date())
        var name: String?
        let body: String
        if url.path.hasSuffix("/targets") {
            body = """
            {"status":"success","data":{"activeTargets":[
            {"labels":{"job":"node-exporter","instance":"node-exporter:9100"},"health":"up","lastScrape":"\(timestamp)","scrapeInterval":"15s","lastScrapeDuration":0.01},
            {"labels":{"job":"pihole","instance":"pihole-exporter:9617"},"health":"up","lastScrape":"\(timestamp)","scrapeInterval":"15s","lastScrapeDuration":0.01}
            ]}}
            """
        } else if url.path.hasSuffix("/query_range") {
            body = #"{"status":"success","data":{"resultType":"matrix","result":[]}}"#
        } else if expression.contains("pihole_dns_queries_today") {
            name = "pihole"
            body = #"{"status":"success","data":{"resultType":"vector","result":[{"metric":{"dashboard_metric":"queries"},"value":[1,"100"]},{"metric":{"dashboard_metric":"blocked"},"value":[1,"10"]},{"metric":{"dashboard_metric":"blocked_percent"},"value":[1,"10"]},{"metric":{"dashboard_metric":"blocking"},"value":[1,"1"]}]}}"#
        } else if expression.contains("node_hwmon_temp_celsius") {
            name = "drives"
            body = #"{"status":"success","data":{"resultType":"vector","result":[{"metric":{"chip":"nvme_nvme0"},"value":[1,"41"]}]}}"#
        } else {
            body = #"{"status":"success","data":{"resultType":"vector","result":[{"metric":{"dashboard_metric":"cpu"},"value":[1,"10"]},{"metric":{"dashboard_metric":"memory"},"value":[1,"20"]},{"metric":{"dashboard_metric":"disk"},"value":[1,"30"]}]}}"#
        }
        let label = name
        let respond: @Sendable () -> Void = { [self] in
            if let label { Self.events.withLock { $0.append(label + " end") } }
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        guard let label else { respond(); return }
        Self.events.withLock { $0.append(label + " start") }
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.delay, execute: respond)
    }
    override func stopLoading() {}
}

@Suite(.serialized)
struct RefreshConcurrencyTests {
    @Test func simultaneousTargetRequestsShareOnlyTheInFlightFetch() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TargetRequestStub.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        TargetRequestStub.count.withLock { $0 = 0 }
        let client = PrometheusClient(baseURL: URL(string: "http://example.test")!, session: session)
        let requests = TargetRequests()
        async let first = requests.targets(for: client)
        async let second = requests.targets(for: client)
        _ = try await (first, second)
        #expect(TargetRequestStub.count.withLock { $0 } == 1)
        _ = try await requests.targets(for: client)
        #expect(TargetRequestStub.count.withLock { $0 } == 2)
    }
    @MainActor @Test func piHoleAndDriveTemperatureQueriesRunTogether() async throws {
        let suite = "HomelabConcurrency-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SlowSideQueries.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        SlowSideQueries.events.withLock { $0 = [] }
        var profile = HostProfile.piHole
        profile.containerInstance = ""
        let monitor = HostMonitor(profile: profile, defaults: defaults, startImmediately: false, session: session)
        await monitor.refresh()
        let events = SlowSideQueries.events.withLock { $0 }
        // Neither slow query waits for the other to finish before it starts.
        #expect(Set(events.prefix(2)) == ["pihole start", "drives start"])
        #expect(events.count == 4)
        #expect(monitor.error == nil)
        #expect(monitor.piHoleError == nil)
        #expect(monitor.piHoleMetrics.queries == 100)
        #expect(monitor.piHoleIsFresh)
        #expect(monitor.driveTemperatures == [DriveTemperature(name: "nvme0", celsius: 41)])
        #expect(monitor.driveTemperatureError == nil)
    }
}

private final class TargetRequestStub: URLProtocol, @unchecked Sendable {
    static let count = Mutex(0)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.count.withLock { $0 += 1 }
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { [self] in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(#"{"status":"success","data":{"activeTargets":[]}}"#.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }
    override func stopLoading() {}
}
