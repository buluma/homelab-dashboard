import Foundation
import Synchronization
import Testing
@testable import HomelabDashboard

private func series(_ json: String) throws -> [Series] {
    try JSONDecoder().decode(Envelope<QueryResult>.self, from: Data(json.utf8)).checked().result
}

struct TemperatureQueryTests {
    @Test func cpuTemperatureUsesTheThermalZoneWithExactExporterLabels() {
        let query = MetricsQueries.host(instance: "node-exporter:9100", job: "ctrl-node-exporter")
        #expect(query.contains(#"max(node_thermal_zone_temp{job="ctrl-node-exporter",instance="node-exporter:9100",type="cpu-thermal"})"#))
        #expect(query.contains(#""cpu_temp""#))
    }

    @Test func historyStillAsksOnlyForCpuAndMemory() {
        let query = MetricsQueries.history(instance: "node-exporter:9100")
        #expect(!query.contains("node_thermal_zone_temp"))
    }

    @Test func cpuTemperatureIsDecodedAndMissingStaysNil() throws {
        let present = try HostMetrics.decode(series(#"{"status":"success","data":{"resultType":"vector","result":[{"metric":{"dashboard_metric":"cpu_temp"},"value":[1,"37.5"]}]}}"#))
        #expect(present.cpuTemperature == 37.5)
        let absent = try HostMetrics.decode(series(#"{"status":"success","data":{"resultType":"vector","result":[{"metric":{"dashboard_metric":"cpu"},"value":[1,"10"]}]}}"#))
        #expect(absent.cpuTemperature == nil)
        let invalid = try HostMetrics.decode(series(#"{"status":"success","data":{"resultType":"vector","result":[{"metric":{"dashboard_metric":"cpu_temp"},"value":[1,"NaN"]}]}}"#))
        #expect(invalid.cpuTemperature == nil)
    }

    @Test func driveQueryTakesTheHottestSensorPerNvmeChipOnTheExactHost() {
        let query = MetricsQueries.driveTemperatures(instance: "node-exporter:9100", job: "node-exporter")
        #expect(query == #"max by (chip) (node_hwmon_temp_celsius{job="node-exporter",instance="node-exporter:9100",chip=~"nvme.*"})"#)
    }

    @Test func drivesAreNamedAfterTheDeviceAndSortedWithBadReadingsDropped() throws {
        let rows = try series(#"{"status":"success","data":{"resultType":"vector","result":[{"metric":{"chip":"nvme_nvme1"},"value":[1,"41.5"]},{"metric":{"chip":"nvme_nvme0"},"value":[1,"44.9"]},{"metric":{"chip":"nvme_nvme2"},"value":[1,"NaN"]},{"metric":{},"value":[1,"30"]}]}}"#)
        let drives = MetricsQueries.decodeDriveTemperatures(rows)
        #expect(drives == [DriveTemperature(name: "nvme0", celsius: 44.9), DriveTemperature(name: "nvme1", celsius: 41.5)])
    }

    @Test func temperatureFormattingNeverInventsAReading() {
        #expect(DisplayFormat.temperature(37.54) == "37.5°C")
        #expect(DisplayFormat.temperature(nil) == "—")
        #expect(DisplayFormat.temperature(.nan) == "—")
        #expect(DisplayFormat.temperature(.infinity) == "—")
    }
}

struct LiveTemperatureTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HOMELAB_LIVE_TEST"] == "1"))
    func everyBuiltInHostReportsACpuTemperatureAndHeimdalItsDrives() async throws {
        for profile in [HostProfile.heimdal, .controller, .piHole, .huginn] {
            let client = PrometheusClient(baseURL: try PrometheusClient.endpoint(profile.endpoint))
            let metrics = try HostMetrics.decode(await client.query(MetricsQueries.host(instance: profile.nodeInstance, job: profile.nodeJob)))
            let drives = MetricsQueries.decodeDriveTemperatures(
                try await client.query(MetricsQueries.driveTemperatures(instance: profile.nodeInstance, job: profile.nodeJob)))
            print("\(profile.name): CPU \(DisplayFormat.temperature(metrics.cpuTemperature)) drives \(drives.map { "\($0.name) \(DisplayFormat.temperature($0.celsius))" })")
            let temperature = try #require(metrics.cpuTemperature, "\(profile.name) reported no CPU temperature")
            #expect(temperature > 0 && temperature < 100)
            if profile.name == "Heimdal" { #expect(!drives.isEmpty) }
        }
    }
}

private final class TemperatureStub: URLProtocol, @unchecked Sendable {
    static let cpuTemperature = Mutex<Double?>(nil)
    static let drivesFail = Mutex(false)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "query" }?.value ?? ""
        var status = 200
        let body: String
        if url.path == "/api/v1/targets" {
            let stamp = ISO8601DateFormatter().string(from: Date())
            body = #"{"status":"success","data":{"activeTargets":[{"labels":{"job":"node-exporter","instance":"node-exporter:9100"},"health":"up","lastScrape":"\#(stamp)","scrapeInterval":"15s","lastScrapeDuration":0.01},{"labels":{"job":"cadvisor","instance":"cadvisor:8080"},"health":"up","lastScrape":"\#(stamp)","scrapeInterval":"15s","lastScrapeDuration":0.01}]}}"#
        } else if url.path == "/api/v1/query_range" {
            body = #"{"status":"success","data":{"resultType":"matrix","result":[]}}"#
        } else if query.hasPrefix("max by (chip)") {
            if Self.drivesFail.withLock({ $0 }) { status = 503; body = "" }
            else { body = #"{"status":"success","data":{"resultType":"vector","result":[{"metric":{"chip":"nvme_nvme0"},"value":[1,"44.9"]}]}}"# }
        } else {
            let temp = Self.cpuTemperature.withLock { $0 }.map { #",{"metric":{"dashboard_metric":"cpu_temp"},"value":[1,"\#($0)"]}"# } ?? ""
            body = #"{"status":"success","data":{"resultType":"vector","result":[{"metric":{"dashboard_metric":"cpu"},"value":[1,"10"]},{"metric":{"dashboard_metric":"memory"},"value":[1,"30"]},{"metric":{"dashboard_metric":"disk"},"value":[1,"40"]}\#(temp)]}}"#
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private struct NoSSH: SSHRunner {
    func run(arguments: [String]) async throws -> SSHResult { SSHResult(status: 0, stdout: "", stderr: "") }
    func stream(arguments: [String]) -> AsyncThrowingStream<String, Error> { AsyncThrowingStream { $0.finish() } }
}

@Suite(.serialized)
struct TemperatureMonitorTests {
    @MainActor private func makeMonitor() -> HostMonitor {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TemperatureStub.self]
        return HostMonitor(profile: .heimdal, defaults: UserDefaults(suiteName: "temp-\(UUID().uuidString)")!,
                           startImmediately: false, session: URLSession(configuration: configuration), runner: NoSSH())
    }
    @MainActor private func temperatureAlert(_ monitor: HostMonitor) -> MonitorAlert? {
        monitor.activeAlerts.first { $0.id == "resource-cputemp" }
    }

    @MainActor @Test func theSnapshotCarriesCpuAndDriveTemperatures() async {
        TemperatureStub.cpuTemperature.withLock { $0 = 37.5 }
        TemperatureStub.drivesFail.withLock { $0 = false }
        let monitor = makeMonitor()
        await monitor.refresh()
        #expect(monitor.metrics.cpuTemperature == 37.5)
        #expect(monitor.driveTemperatures == [DriveTemperature(name: "nvme0", celsius: 44.9)])
        #expect(monitor.driveTemperatureError == nil)
        #expect(temperatureAlert(monitor) == nil)
    }

    @MainActor @Test func aHotCpuAlertsAtTheThresholdAndClearsTwoDegreesBelow() async {
        TemperatureStub.drivesFail.withLock { $0 = false }
        let monitor = makeMonitor()
        TemperatureStub.cpuTemperature.withLock { $0 = 74 }
        await monitor.refresh()
        #expect(temperatureAlert(monitor) == nil)

        TemperatureStub.cpuTemperature.withLock { $0 = 78.4 }
        await monitor.refresh()
        #expect(temperatureAlert(monitor)?.message == "CPU temperature is 78°C (threshold 75°C).")
        #expect(temperatureAlert(monitor)?.kind == .resource)
        #expect(monitor.health == .warning)

        TemperatureStub.cpuTemperature.withLock { $0 = 74 }
        await monitor.refresh()
        #expect(temperatureAlert(monitor) != nil, "hysteresis keeps it until two degrees below")

        TemperatureStub.cpuTemperature.withLock { $0 = 72.9 }
        await monitor.refresh()
        #expect(temperatureAlert(monitor) == nil)
        #expect(monitor.activity.contains { $0.text.hasPrefix("Resolved: CPU temperature") })
    }

    @MainActor @Test func aMissingTemperatureNeitherAlertsNorResolves() async {
        TemperatureStub.drivesFail.withLock { $0 = false }
        let monitor = makeMonitor()
        TemperatureStub.cpuTemperature.withLock { $0 = 80 }
        await monitor.refresh()
        #expect(temperatureAlert(monitor) != nil)

        TemperatureStub.cpuTemperature.withLock { $0 = nil }
        await monitor.refresh()
        #expect(monitor.metrics.cpuTemperature == nil)
        #expect(!monitor.activity.contains { $0.text.hasPrefix("Resolved: CPU temperature") }, "no reading is not a recovery")
    }

    @MainActor @Test func aFailedDriveQueryDoesNotBreakTheSnapshot() async {
        defer { TemperatureStub.drivesFail.withLock { $0 = false } }
        TemperatureStub.cpuTemperature.withLock { $0 = 40 }
        TemperatureStub.drivesFail.withLock { $0 = true }
        let monitor = makeMonitor()
        await monitor.refresh()
        #expect(monitor.error == nil)
        #expect(monitor.metrics.cpuTemperature == 40)
        #expect(monitor.driveTemperatures.isEmpty)
        #expect(monitor.driveTemperatureError == "Drive temperatures could not be read.")
    }
}
