import Foundation

struct SSHResult: Sendable, Equatable {
    let status: Int32
    let stdout: String
    let stderr: String
}

protocol SSHRunner: Sendable {
    func run(arguments: [String]) async throws -> SSHResult
    func stream(arguments: [String]) -> AsyncThrowingStream<String, Error>
}

enum DockerError: LocalizedError, Equatable {
    case invalidTarget, invalidContainer, invalidSince, notConfigured
    case hostKey, unreachable, authentication, dockerMissing, permission
    case remote(String)

    var errorDescription: String? {
        switch self {
        case .invalidTarget: "SSH target must look like host or user@host."
        case .invalidContainer: "Container name contains characters Docker does not allow."
        case .invalidSince: "Log resume time is not a valid timestamp."
        case .notConfigured: "Set an SSH target for this host in Settings to use logs and restart."
        case .hostKey: "SSH host key is not trusted yet. Run ssh to this host once in Terminal, check the fingerprint, then retry."
        case .unreachable: "Cannot reach this host over SSH. Check Tailscale and the SSH target."
        case .authentication: "SSH key was rejected. Check the user and that your key is authorized on this host."
        case .dockerMissing: "Docker is not available on this host for that SSH user."
        case .permission: "Permission denied talking to Docker. The SSH user needs access to the Docker socket."
        case .remote(let message): message
        }
    }
}

/// Reads logs and restarts containers by running `docker` on the host over the system `ssh` client.
/// Credentials, keys, ProxyCommand and known_hosts all come from the user's own SSH setup.
struct DockerSSH: Sendable {
    let target: String
    let runner: any SSHRunner

    private static let sshOptions = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=8",
                                     "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3"]

    // A leading "-" would let a target become an ssh option, so the first character must be alphanumeric.
    static func validate(target: String) throws -> String {
        guard target.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._:-]*(@[A-Za-z0-9][A-Za-z0-9._:-]*)?/) != nil else {
            throw DockerError.invalidTarget
        }
        return target
    }

    // The container name ends up in a remote shell command, so only Docker's own name alphabet is accepted.
    static func validate(container: String) throws -> String {
        guard container.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9_.-]*/) != nil else { throw DockerError.invalidContainer }
        return container
    }

    private static func validate(since: String) throws -> String {
        guard since.wholeMatch(of: /[0-9][0-9T:.+\-Z]*/) != nil else { throw DockerError.invalidSince }
        return since
    }

    func arguments(_ remote: String) throws -> [String] {
        Self.sshOptions + ["--", try Self.validate(target: target), remote]
    }

    func restart(_ container: String) async throws {
        let name = try Self.validate(container: container)
        let result = try await runner.run(arguments: arguments("docker restart \(name)"))
        guard result.status == 0 else { throw Self.error(for: result) }
    }

    /// Streams `docker logs`. Docker writes a container's stderr to its own stderr, so the remote shell merges
    /// it into stdout (`2>&1`); local stderr then only carries ssh's own diagnostics.
    func logs(_ container: String, tail: Int, since: String? = nil, follow: Bool = true) -> AsyncThrowingStream<String, Error> {
        do {
            let name = try Self.validate(container: container)
            var command = "docker logs"
            if follow { command += " --follow" }
            if let since { command += " --since \(try Self.validate(since: since))" } else { command += " --tail \(max(0, tail))" }
            command += " --timestamps \(name) 2>&1"
            return runner.stream(arguments: try arguments(command))
        } catch {
            return AsyncThrowingStream { $0.finish(throwing: error) }
        }
    }

    static func error(for result: SSHResult) -> DockerError {
        let text = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = text.lowercased()
        if lowered.contains("host key verification failed") || lowered.contains("remote host identification has changed") { return .hostKey }
        if result.status == 255 {
            if lowered.contains("permission denied") { return .authentication }
            return .unreachable
        }
        if lowered.contains("permission denied") { return .permission }
        if result.status == 127 || lowered.contains("docker: command not found") { return .dockerMissing }
        let summary = text.split(separator: "\n").last.map(String.init) ?? "Command exited with status \(result.status)."
        return .remote(String(summary.prefix(300)))
    }
}

struct LogLine: Identifiable, Equatable, Sendable {
    let number: Int
    let text: String
    var id: Int { number }
}

/// Bounded log storage: the newest `capacity` lines, with escape codes removed.
struct LogBuffer: Sendable {
    let capacity: Int
    private(set) var lines: [LogLine] = []
    private(set) var total = 0
    var droppedCount: Int { total - lines.count }
    var lastTimestamp: String? { lines.last.flatMap { Self.timestamp(in: $0.text) } }

    init(capacity: Int = 5000) { self.capacity = max(1, capacity) }

    mutating func append(_ line: String) {
        total += 1
        lines.append(LogLine(number: total, text: Self.clean(line)))
        if lines.count > capacity { lines.removeFirst(lines.count - capacity) }
    }
    mutating func clear() { lines.removeAll() }

    static func clean(_ line: String) -> String {
        line.replacing(/\u{1B}\[[0-9;?]*[A-Za-z]/, with: "")
    }
    static func timestamp(in line: String) -> String? {
        line.prefixMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:.]+Z/).map { String(line[$0.range]) }
    }
}

/// Runs the system ssh client. Output is read until EOF before the exit status is checked, so no line is lost.
struct ProcessSSHRunner: SSHRunner {
    private static let ssh = URL(fileURLWithPath: "/usr/bin/ssh")

    private final class Job: @unchecked Sendable {
        let process = Process()
        let out = Pipe()
        let err = Pipe()
        init(arguments: [String]) {
            process.executableURL = ProcessSSHRunner.ssh
            process.arguments = arguments
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = out
            process.standardError = err
        }
        func stop() { if process.isRunning { process.terminate() } }
    }

    func run(arguments: [String]) async throws -> SSHResult {
        let job = Job(arguments: arguments)
        return try await withTaskCancellationHandler {
            try await Task.detached {
                try job.process.run()
                let stderr = Task.detached { (try? job.err.fileHandleForReading.readToEnd()) ?? Data() }
                let stdout = (try? job.out.fileHandleForReading.readToEnd()) ?? Data()
                let errData = await stderr.value
                job.process.waitUntilExit()
                return SSHResult(status: job.process.terminationStatus,
                                 stdout: String(decoding: stdout, as: UTF8.self), stderr: String(decoding: errData, as: UTF8.self))
            }.value
        } onCancel: { job.stop() }
    }

    func stream(arguments: [String]) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let job = Job(arguments: arguments)
            let task = Task.detached {
                do {
                    try job.process.run()
                    let stderr = Task.detached { (try? job.err.fileHandleForReading.readToEnd()) ?? Data() }
                    for try await line in job.out.fileHandleForReading.bytes.lines { continuation.yield(line) }
                    let errData = await stderr.value
                    job.process.waitUntilExit()
                    if Task.isCancelled { continuation.finish(); return }
                    let status = job.process.terminationStatus
                    if status == 0 { continuation.finish() } else {
                        continuation.finish(throwing: DockerSSH.error(for: SSHResult(status: status, stdout: "", stderr: String(decoding: errData, as: UTF8.self))))
                    }
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel(); job.stop() }
        }
    }
}
