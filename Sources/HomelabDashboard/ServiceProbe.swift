import Foundation

struct ProbeResult: Equatable, Sendable {
    let isUp: Bool
    let statusCode: Int?
    /// Seconds until the response headers arrived; nil when no response did.
    let latency: Double?
    /// Why the service counts as down; nil when it is up.
    let detail: String?
    let checkedAt: Date
}

/// Checks that something answers HTTP at an address. Any status below 500 counts as up: a login page (401/403) or a
/// moved path (301/404) still proves the service is listening, whereas a 5xx or a failed connection does not.
struct ServiceProber: Sendable {
    var session: URLSession = .shared

    func probe(_ url: URL, now: Date = Date()) async -> ProbeResult {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        let clock = ContinuousClock()
        let start = clock.now
        do {
            let (bytes, response) = try await session.bytes(for: request)
            // Only the headers matter; stop the body from downloading.
            bytes.task.cancel()
            let elapsed = start.duration(to: clock.now)
            let latency = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
            guard let http = response as? HTTPURLResponse else {
                return ProbeResult(isUp: false, statusCode: nil, latency: latency, detail: "no HTTP response", checkedAt: now)
            }
            let isUp = http.statusCode < 500
            return ProbeResult(isUp: isUp, statusCode: http.statusCode, latency: latency,
                               detail: isUp ? nil : "HTTP \(http.statusCode)", checkedAt: now)
        } catch {
            return ProbeResult(isUp: false, statusCode: nil, latency: nil, detail: Self.describe(error), checkedAt: now)
        }
    }

    static func describe(_ error: Error) -> String {
        guard let error = error as? URLError else { return "unreachable" }
        switch error.code {
        case .cannotConnectToHost: return "connection refused"
        case .timedOut: return "timed out"
        case .cannotFindHost, .dnsLookupFailed: return "host not found"
        case .notConnectedToInternet, .networkConnectionLost, .internationalRoamingOff: return "network unavailable"
        case .serverCertificateUntrusted, .serverCertificateHasUnknownRoot, .serverCertificateHasBadDate,
             .serverCertificateNotYetValid: return "certificate not trusted"
        case .secureConnectionFailed: return "TLS connection failed"
        case .appTransportSecurityRequiresSecureConnection: return "macOS blocked HTTP for this address; use HTTPS"
        case .cancelled: return "cancelled"
        default: return "unreachable"
        }
    }
}

/// Keeps the latest probe per service and how many in a row failed, so a single dropped request is not an alert.
struct ProbeTracker {
    static let failuresBeforeDown = 2
    private var results: [String: ProbeResult] = [:]
    private var failures: [String: Int] = [:]

    mutating func record(_ result: ProbeResult, for id: String) {
        results[id] = result
        failures[id] = result.isUp ? 0 : (failures[id] ?? 0) + 1
    }
    mutating func forget(_ id: String) {
        results.removeValue(forKey: id)
        failures.removeValue(forKey: id)
    }
    func result(for id: String) -> ProbeResult? { results[id] }
    func isDown(_ id: String) -> Bool { (failures[id] ?? 0) >= Self.failuresBeforeDown }
}
