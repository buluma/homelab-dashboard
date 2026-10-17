import Foundation
import Synchronization
import Testing
@testable import HomelabDashboard

private final class LastSeenStub: URLProtocol, @unchecked Sendable {
    static let status = Mutex(200)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let status = Self.status.withLock { $0 }
        let body: String
        switch request.url!.path {
        case "/api/v1/targets":
            let stamp = ISO8601DateFormatter().string(from: Date())
            body = #"{"status":"success","data":{"activeTargets":[{"labels":{"job":"node-exporter","instance":"node-exporter:9100"},"health":"up","lastScrape":"\#(stamp)","scrapeInterval":"15s","lastScrapeDuration":0.01}]}}"#
        case "/api/v1/query":
            body = #"{"status":"success","data":{"resultType":"vector","result":[{"metric":{"dashboard_metric":"cpu"},"value":[123,"10"]},{"metric":{"dashboard_metric":"memory"},"value":[123,"20"]},{"metric":{"dashboard_metric":"disk"},"value":[123,"30"]}]}}"#
        default:
            body = #"{"status":"success","data":{"resultType":"matrix","result":[]}}"#
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Suite(.serialized)
struct LastSeenTests {
    private func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LastSeenStub.self]
        return URLSession(configuration: configuration)
    }

    private func profile() -> HostProfile {
        var profile = HostProfile(name: "Seen", endpoint: "http://seen.test", nodeInstance: "node-exporter:9100")
        profile.containerInstance = ""
        return profile
    }

    @Test func textIsRelativeToNowAndNeverWhenUnknown() {
        let now = Date()
        let earlier = now.addingTimeInterval(-3 * 3600)
        #expect(DisplayFormat.lastSeen(earlier, now: now) == "Last seen " + RelativeDateTimeFormatter().localizedString(for: earlier, relativeTo: now))
        #expect(DisplayFormat.lastSeen(nil, now: now) == "Never seen")
    }

    @MainActor @Test func successfulRefreshIsRememberedAcrossRelaunch() async {
        let suite = "LastSeen-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = session()
        defer { session.invalidateAndCancel() }
        LastSeenStub.status.withLock { $0 = 200 }
        let host = profile()
        let first = HostMonitor(profile: host, defaults: defaults, startImmediately: false, session: session)
        #expect(first.lastSeen == nil)
        await first.refresh()
        #expect(first.lastSeen != nil)
        #expect(first.lastSeen == first.lastUpdated)

        let relaunched = HostMonitor(profile: host, defaults: defaults, startImmediately: false, session: session)
        #expect(relaunched.lastUpdated == nil)
        #expect(relaunched.lastSeen != nil)
        #expect(abs(relaunched.lastSeen!.timeIntervalSince(first.lastSeen!)) < 1)
    }

    @MainActor @Test func failedRefreshDoesNotAdvanceLastSeen() async {
        let suite = "LastSeen-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = session()
        defer { session.invalidateAndCancel() }
        LastSeenStub.status.withLock { $0 = 200 }
        let monitor = HostMonitor(profile: profile(), defaults: defaults, startImmediately: false, session: session)
        await monitor.refresh()
        let seen = monitor.lastSeen
        #expect(seen != nil)

        LastSeenStub.status.withLock { $0 = 503 }
        await monitor.refresh()
        #expect(monitor.error != nil)
        #expect(monitor.lastSeen == seen)
    }

    @MainActor @Test func lastSeenIsPerHost() async {
        let suite = "LastSeen-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = session()
        defer { session.invalidateAndCancel() }
        LastSeenStub.status.withLock { $0 = 200 }
        let monitor = HostMonitor(profile: profile(), defaults: defaults, startImmediately: false, session: session)
        await monitor.refresh()

        let other = HostMonitor(profile: profile(), defaults: defaults, startImmediately: false, session: session)
        #expect(other.lastSeen == nil)
        #expect(other.lastSeenText == "Never seen")
    }
}
