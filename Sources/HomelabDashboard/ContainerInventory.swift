import Foundation

/// A container as Docker itself reports it, including stopped ones that cAdvisor never sees.
struct DockerContainer: Identifiable, Equatable, Sendable {
    let name: String
    let image: String
    let state: String
    let status: String
    var id: String { name }
    var health: ContainerHealth? { ContainerHealth(status: status) }
}

/// A container's own health check, as `docker ps` prints it at the end of the status ("Up 2 days (healthy)").
enum ContainerHealth: Equatable, Sendable {
    case healthy, unhealthy, starting

    init?(status: String) {
        if status.hasSuffix("(healthy)") { self = .healthy }
        else if status.hasSuffix("(unhealthy)") { self = .unhealthy }
        else if status.hasSuffix("(health: starting)") { self = .starting }
        else { return nil }
    }
}

extension DockerSSH {
    func list() async throws -> [DockerContainer] {
        let result = try await runner.run(arguments: arguments("docker ps -a --format '{{json .}}'"))
        guard result.status == 0 else { throw Self.error(for: result) }
        return Self.parse(ps: result.stdout)
    }

    /// One JSON object per line. Lines that do not parse, or whose name is not a safe Docker name, are skipped
    /// because that name would otherwise be offered to a remote shell command.
    static func parse(ps output: String) -> [DockerContainer] {
        struct Line: Decodable { var Names: String?; var Image: String?; var State: String?; var Status: String? }
        return output.split(whereSeparator: \.isNewline).compactMap { raw in
            guard let line = try? JSONDecoder().decode(Line.self, from: Data(raw.utf8)),
                  let name = line.Names?.split(separator: ",").first.map(String.init),
                  (try? validate(container: name)) != nil else { return nil }
            return DockerContainer(name: name, image: line.Image ?? "", state: line.State ?? "", status: line.Status ?? "")
        }
    }
}

/// One Services row: Docker's view (when available) joined with cAdvisor's resource use by container name.
struct ContainerRow: Identifiable, Equatable {
    let name: String
    let image: String?
    let state: String?
    let status: String?
    let cpu: Double?
    let memory: Double?
    let lastSeen: Date?
    var started: Date? = nil
    var id: String { name }
    var isRunning: Bool? { state.map { $0 == "running" } }
    var health: ContainerHealth? { status.flatMap { ContainerHealth(status: $0) } }

    static func merge(inventory: [DockerContainer], observed: [ContainerObservation]) -> [ContainerRow] {
        let seen = Dictionary(observed.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        var rows = inventory.map { container in
            ContainerRow(name: container.name, image: container.image, state: container.state, status: container.status,
                         cpu: seen[container.name]?.cpu, memory: seen[container.name]?.memory, lastSeen: seen[container.name]?.lastSeen,
                         started: seen[container.name]?.started)
        }
        let known = Set(inventory.map(\.name))
        rows += observed.filter { !known.contains($0.name) }.map {
            ContainerRow(name: $0.name, image: nil, state: nil, status: nil, cpu: $0.cpu, memory: $0.memory, lastSeen: $0.lastSeen, started: $0.started)
        }
        // Running first, stopped last; unknown state sorts with running since cAdvisor only reports live containers.
        return rows.sorted { sortKey($0) < sortKey($1) }
    }

    private static func sortKey(_ row: ContainerRow) -> String { ((row.isRunning ?? true) ? "0" : "1") + row.name }
}

/// Containers whose restart is noticeably disruptive. Matched by name fragment, so compose-prefixed names still match.
/// Exporters are exempt: restarting `pihole-exporter` does not touch DNS.
enum RestartWarning {
    private static let database = "Database: anything using it may error until it is back."
    private static let proxy = "Reverse proxy: sites behind it are unreachable until it is back."
    private static let rules: [(fragment: String, message: String)] = [
        ("tailscale", "Restarting this can cut the connection you use to manage this host."),
        ("caddy", proxy), ("nginx-proxy", proxy), ("traefik", proxy),
        ("portainer", "Container management UI: unavailable while it restarts."),
        ("pihole", "DNS for the network may stop answering while it restarts."),
        ("vaultwarden", "Password vault: clients cannot sync until it is back."),
        ("postgres", database), ("mariadb", database), ("mysql", database), ("mongo", database),
        ("redis", database), ("valkey", database)
    ]

    static func message(for container: String) -> String? {
        let name = container.lowercased()
        guard !name.contains("exporter") else { return nil }
        return rules.first { name.contains($0.fragment) }?.message
    }
}
