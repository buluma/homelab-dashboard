import Foundation

enum MonitorError: LocalizedError {
    case invalidEndpoint, http(Int), api(String), unexpectedResult, ambiguousHost
    var errorDescription: String? {
        switch self {
        case .invalidEndpoint: "Enter an HTTP or HTTPS URL with a host, without credentials or query parameters."
        case .http(let code): "Prometheus returned HTTP \(code)."
        case .api(let type): "Prometheus could not evaluate the query (\(type))."
        case .unexpectedResult: "Prometheus returned an unexpected response."
        case .ambiguousHost: "Multiple hosts matched the node instance. Select one instance in Settings."
        }
    }
}

struct Sample: Decodable, Sendable {
    let timestamp: Double
    let value: Double?

    init(from decoder: any Decoder) throws {
        var values = try decoder.unkeyedContainer()
        timestamp = try values.decode(Double.self)
        let raw = try values.decode(String.self)
        value = Double(raw).flatMap { $0.isFinite ? $0 : nil }
    }
}

struct Series: Decodable, Sendable {
    let metric: [String: String]
    let value: Sample?
    let values: [Sample]?
}

struct QueryResult: Decodable, Sendable {
    let resultType: String
    let result: [Series]
}

struct Envelope<T: Decodable & Sendable>: Decodable, Sendable {
    let status: String
    let data: T?
    let errorType: String?

    func checked() throws -> T {
        guard status == "success", let data else { throw MonitorError.api(errorType ?? "unknown") }
        return data
    }
}

struct TargetResponse: Decodable, Sendable {
    let activeTargets: [MonitoredTarget]
}

/// Share only requests already in flight; each later refresh still checks Prometheus afresh.
actor TargetRequests {
    private var inFlight: [URL: Task<[MonitoredTarget], Error>] = [:]

    func targets(for client: PrometheusClient) async throws -> [MonitoredTarget] {
        if let task = inFlight[client.baseURL] { return try await task.value }
        let task = Task { try await client.targets() }
        inFlight[client.baseURL] = task
        do {
            let result = try await task.value
            inFlight[client.baseURL] = nil
            return result
        } catch {
            inFlight[client.baseURL] = nil
            throw error
        }
    }
}

struct MonitoredTarget: Decodable, Sendable, Identifiable {
    let labels: [String: String]
    let health: String
    let lastScrape: String
    let scrapeInterval: String
    let lastScrapeDuration: Double
    // Both are read on every state check, many times per redraw, and building a date formatter costs far more
    // than the check itself. They are worked out once, when the target is decoded.
    let scrapeDate: Date?
    private let staleAfter: Double

    // Deliberately do not decode scrapeUrl or lastError: these can contain access tokens.
    private enum CodingKeys: String, CodingKey { case labels, health, lastScrape, scrapeInterval, lastScrapeDuration }
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        labels = try values.decode([String: String].self, forKey: .labels)
        health = try values.decode(String.self, forKey: .health)
        lastScrape = try values.decode(String.self, forKey: .lastScrape)
        scrapeInterval = try values.decode(String.self, forKey: .scrapeInterval)
        lastScrapeDuration = try values.decode(Double.self, forKey: .lastScrapeDuration)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        scrapeDate = formatter.date(from: lastScrape) ?? ISO8601DateFormatter().date(from: lastScrape)
        staleAfter = max(90, Self.intervalSeconds(scrapeInterval) * 3)
    }

    var id: String { job + "|" + instance }
    var job: String { labels["job"] ?? "Unnamed target" }
    var instance: String { labels["instance"] ?? "Unknown instance" }
    func state(at now: Date) -> TargetState {
        guard let date = scrapeDate, now.timeIntervalSince(date) < staleAfter else { return .unknown }
        return health == "up" ? .up : health == "down" ? .down : .unknown
    }
    /// Prometheus writes a duration as number and unit pairs, such as "15s", "1m30s" or "500ms".
    static func intervalSeconds(_ raw: String) -> Double {
        let units: [Substring: Double] = ["ms": 0.001, "s": 1, "m": 60, "h": 3600, "d": 86400, "w": 604_800, "y": 31_536_000]
        var total = 0.0
        var rest = Substring(raw)
        while let match = rest.prefixMatch(of: /([0-9]+)(ms|[smhdwy])/) {
            total += (Double(match.1) ?? 0) * (units[match.2] ?? 0)
            rest = rest[match.range.upperBound...]
        }
        return rest.isEmpty && total > 0 ? total : 30
    }
}

enum TargetState: String, Sendable {
    case up = "Up", down = "Down", unknown = "Unknown"
}

struct ContainerObservation: Identifiable, Sendable {
    let name: String
    let lastSeen: Date
    let cpu: Double?
    let memory: Double?
    /// When the container last started, which exposes restarts and crash loops. Nil when cAdvisor did not report it.
    var started: Date? = nil
    var id: String { name }
    func isRecent(at now: Date) -> Bool { now.timeIntervalSince(lastSeen) < 90 }
}

struct HostMetrics: Sendable {
    var cpu: Double?
    var memoryPercent: Double?
    var memoryUsed: Double?
    var memoryTotal: Double?
    var diskPercent: Double?
    var diskAvailable: Double?
    var diskTotal: Double?
    var receive: Double?
    var transmit: Double?
    var bootTime: Double?
    /// The SoC thermal zone in degrees Celsius; nil on hosts whose exporter does not report one.
    var cpuTemperature: Double?

    static func decode(_ series: [Series]) throws -> Self {
        var values: [String: Double] = [:]
        for item in series {
            guard let key = item.metric["dashboard_metric"], let value = item.value?.value else { continue }
            guard values[key] == nil else { throw MonitorError.ambiguousHost }
            values[key] = value
        }
        return Self(cpu: values["cpu"], memoryPercent: values["memory"],
                    memoryUsed: values["memory_used"], memoryTotal: values["memory_total"],
                    diskPercent: values["disk"], diskAvailable: values["disk_available"],
                    diskTotal: values["disk_total"], receive: values["receive"],
                    transmit: values["transmit"], bootTime: values["boot"], cpuTemperature: values["cpu_temp"])
    }
}

struct DriveTemperature: Equatable, Identifiable, Sendable {
    let name: String
    let celsius: Double
    var id: String { name }
}

struct HistoryPoint: Identifiable, Sendable {
    let metric: String
    let date: Date
    let value: Double
    var id: String { "\(metric)-\(date.timeIntervalSince1970)" }
}

enum MetricsQueries {
    static func quote(_ value: String) -> String {
        // JSON string escapes are also valid PromQL string escapes.
        String(data: try! JSONEncoder().encode(value), encoding: .utf8)!
    }
    static func tagged(_ query: String, _ label: String) -> String {
        "label_replace((\(query)), \"dashboard_metric\", \"\(label)\", \"\", \"\")"
    }
    static func expressions(instance: String, job: String = "node-exporter") -> [(String, String)] {
        let node = "job=\(quote(job)),instance=\(quote(instance))"
        let disk = "\(node),mountpoint=\"/\",fstype!~\"tmpfs|overlay\""
        let network = "\(node),device!~\"lo|docker.*|veth.*|br-.*\""
        return [
            ("cpu", "100 * (1 - avg(rate(node_cpu_seconds_total{\(node),mode=\"idle\"}[5m])))"),
            ("memory", "100 * (1 - node_memory_MemAvailable_bytes{\(node)} / node_memory_MemTotal_bytes{\(node)})"),
            ("memory_used", "node_memory_MemTotal_bytes{\(node)} - node_memory_MemAvailable_bytes{\(node)}"),
            ("memory_total", "node_memory_MemTotal_bytes{\(node)}"),
            ("disk", "100 * (1 - node_filesystem_avail_bytes{\(disk)} / node_filesystem_size_bytes{\(disk)})"),
            ("disk_available", "node_filesystem_avail_bytes{\(disk)}"),
            ("disk_total", "node_filesystem_size_bytes{\(disk)}"),
            ("receive", "sum(rate(node_network_receive_bytes_total{\(network)}[5m]))"),
            ("transmit", "sum(rate(node_network_transmit_bytes_total{\(network)}[5m]))"),
            ("boot", "node_boot_time_seconds{\(node)}"),
            ("cpu_temp", "max(node_thermal_zone_temp{\(node),type=\"cpu-thermal\"})")
        ]
    }
    static func host(instance: String, job: String = "node-exporter") -> String {
        expressions(instance: instance, job: job).map { tagged($0.1, $0.0) }.joined(separator: " or ")
    }
    static func history(instance: String, job: String = "node-exporter") -> String {
        expressions(instance: instance, job: job).prefix(2).map { tagged($0.1, $0.0) }.joined(separator: " or ")
    }
    /// The hottest sensor of each NVMe drive. Other hwmon chips (SoC, ADC) are deliberately left out.
    static func driveTemperatures(instance: String, job: String = "node-exporter") -> String {
        "max by (chip) (node_hwmon_temp_celsius{job=\(quote(job)),instance=\(quote(instance)),chip=~\"nvme.*\"})"
    }
    static func decodeDriveTemperatures(_ series: [Series]) -> [DriveTemperature] {
        series.compactMap { item in
            guard let chip = item.metric["chip"], let value = item.value?.value else { return nil }
            return DriveTemperature(name: chip.hasPrefix("nvme_") ? String(chip.dropFirst(5)) : chip, celsius: value)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    static var containers: String { containers(instance: "cadvisor:8080") }
    static func containers(instance: String, job: String = "cadvisor") -> String {
        let selector = "job=\(quote(job)),instance=\(quote(instance)),name!=\"\""
        return [
            tagged("max by (name) (container_last_seen{\(selector)})", "seen"),
            tagged("sum by (name) (rate(container_cpu_usage_seconds_total{\(selector)}[5m])) * 100", "cpu"),
            tagged("max by (name) (container_memory_working_set_bytes{\(selector)})", "memory"),
            tagged("max by (name) (container_start_time_seconds{\(selector)})", "started")
        ].joined(separator: " or ")
    }

    static func decodeContainers(_ series: [Series]) -> [ContainerObservation] {
        var grouped: [String: [String: Double]] = [:]
        for item in series {
            guard let name = item.metric["name"], let key = item.metric["dashboard_metric"],
                  let value = item.value?.value else { continue }
            grouped[name, default: [:]][key] = value
        }
        return grouped.compactMap { name, values in
            guard let seen = values["seen"] else { return nil }
            return ContainerObservation(name: name, lastSeen: Date(timeIntervalSince1970: seen),
                                        cpu: values["cpu"], memory: values["memory"],
                                        started: values["started"].map { Date(timeIntervalSince1970: $0) })
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

struct PrometheusClient: Sendable {
    let baseURL: URL
    var session: URLSession = .shared

    static func endpoint(_ raw: String) throws -> URL {
        guard let parts = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = parts.scheme, ["http", "https"].contains(scheme.lowercased()),
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil, let url = parts.url else { throw MonitorError.invalidEndpoint }
        return url
    }

    func request<T: Decodable & Sendable>(_ path: String, parameters: [String: String] = [:]) async throws -> T {
        var parts = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        parts.queryItems = parameters.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        var request = URLRequest(url: parts.url!)
        request.timeoutInterval = 12
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw MonitorError.unexpectedResult }
        guard (200..<300).contains(response.statusCode) else { throw MonitorError.http(response.statusCode) }
        return try JSONDecoder().decode(Envelope<T>.self, from: data).checked()
    }

    func query(_ expression: String) async throws -> [Series] {
        let result: QueryResult = try await request("api/v1/query", parameters: ["query": expression, "timeout": "8s"])
        guard result.resultType == "vector" else { throw MonitorError.unexpectedResult }
        return result.result
    }
    func targets() async throws -> [MonitoredTarget] {
        let result: TargetResponse = try await request("api/v1/targets")
        return result.activeTargets.sorted { $0.id < $1.id }
    }
    func diskHistory(instance: String, now: Date, job: String) async throws -> [HistoryPoint] {
        let expression = MetricsQueries.expressions(instance: instance, job: job).first { $0.0 == "disk" }!.1
        let result: QueryResult = try await request("api/v1/query_range", parameters: [
            "query": MetricsQueries.tagged(expression, "disk"),
            "start": String(now.addingTimeInterval(-7 * 86400).timeIntervalSince1970),
            "end": String(now.timeIntervalSince1970), "step": "1800s", "timeout": "8s"
        ])
        guard result.resultType == "matrix", result.result.count <= 1 else { throw MonitorError.unexpectedResult }
        return result.result.flatMap { ($0.values ?? []).compactMap { sample in
            sample.value.map { HistoryPoint(metric: "disk", date: Date(timeIntervalSince1970: sample.timestamp), value: $0) }
        } }
    }
    func piHole(job: String, instance: String) async throws -> PiHoleMetrics {
        let selector = "job=\(MetricsQueries.quote(job)),instance=\(MetricsQueries.quote(instance))"
        let expressions = [("queries", "pihole_dns_queries_today"), ("blocked", "pihole_ads_blocked_today"),
                           ("blocked_percent", "pihole_ads_percentage_today"), ("blocking", "pihole_status")]
        let query = expressions.map { MetricsQueries.tagged("\($0.1){\(selector)}", $0.0) }.joined(separator: " or ")
        return try PiHoleMetrics.decode(await self.query(query))
    }

    func history(instance: String, now: Date, job: String = "node-exporter") async throws -> [HistoryPoint] {
        let result: QueryResult = try await request("api/v1/query_range", parameters: [
            "query": MetricsQueries.history(instance: instance, job: job),
            "start": String(now.addingTimeInterval(-3600).timeIntervalSince1970),
            "end": String(now.timeIntervalSince1970), "step": "60s", "timeout": "8s"
        ])
        guard result.resultType == "matrix" else { throw MonitorError.unexpectedResult }
        return result.result.flatMap { series in
            (series.values ?? []).compactMap { sample -> HistoryPoint? in
                guard let value = sample.value, let metric = series.metric["dashboard_metric"] else { return nil }
                return HistoryPoint(metric: metric, date: Date(timeIntervalSince1970: sample.timestamp), value: value)
            }
        }.sorted { $0.date < $1.date }
    }
}
