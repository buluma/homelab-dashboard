import Foundation

/// A container as Docker itself reports it, including stopped ones that cAdvisor never sees.
struct DockerContainer: Identifiable, Equatable, Sendable {
    let name: String
    let image: String
    let state: String
    let status: String
    var id: String { name }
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
    var id: String { name }
    var isRunning: Bool? { state.map { $0 == "running" } }

    static func merge(inventory: [DockerContainer], observed: [ContainerObservation]) -> [ContainerRow] {
        let seen = Dictionary(observed.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        var rows = inventory.map { container in
            ContainerRow(name: container.name, image: container.image, state: container.state, status: container.status,
                         cpu: seen[container.name]?.cpu, memory: seen[container.name]?.memory, lastSeen: seen[container.name]?.lastSeen)
        }
        let known = Set(inventory.map(\.name))
        rows += observed.filter { !known.contains($0.name) }.map {
            ContainerRow(name: $0.name, image: nil, state: nil, status: nil, cpu: $0.cpu, memory: $0.memory, lastSeen: $0.lastSeen)
        }
        // Running first, stopped last; unknown state sorts with running since cAdvisor only reports live containers.
        return rows.sorted { sortKey($0) < sortKey($1) }
    }

    private static func sortKey(_ row: ContainerRow) -> String { ((row.isRunning ?? true) ? "0" : "1") + row.name }
}
