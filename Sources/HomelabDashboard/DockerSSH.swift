import Foundation
import Synchronization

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
    case invalidTarget, invalidContainer, invalidSince, notConfigured, timedOut, outputLimit
    case hostKey, unreachable, unresolved, refused, authentication, dockerMissing, permission
    case remote(String)

    var errorDescription: String? {
        switch self {
        case .invalidTarget: "SSH target must look like host or user@host."
        case .invalidContainer: "Container name contains characters Docker does not allow."
        case .invalidSince: "Log resume time is not a valid timestamp."
        case .notConfigured: "Set an SSH target for this host in Settings to use logs and restart."
        case .timedOut: "The host did not answer in time. The command may still have run; check the container before retrying."
        case .outputLimit: "SSH output exceeded the memory limit."
        case .hostKey: "SSH host key is not trusted yet. Run ssh to this host once in Terminal, check the fingerprint, then retry."
        case .unreachable: "Cannot reach this host over SSH. Check Tailscale and the SSH target."
        case .unresolved: "SSH cannot resolve this host name. Check the SSH target in the host's settings."
        case .refused: "The host refused the SSH connection. Check that sshd is running and the target is right."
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
        let summary = text.split(separator: "\n").last.map(String.init) ?? "Command exited with status \(result.status)."
        if result.status == 255 {
            if lowered.contains("could not resolve hostname") { return .unresolved }
            if lowered.contains("connection refused") { return .refused }
            if lowered.contains("permission denied") || lowered.contains("too many authentication failures") { return .authentication }
            let network = ["timed out", "no route to host", "network is unreachable", "host is down", "connection closed", "connection reset", "broken pipe"]
            if text.isEmpty || network.contains(where: lowered.contains) { return .unreachable }
            // ssh said something we do not recognise: show it rather than mislabel it.
            return .remote(String(summary.prefix(300)))
        }
        if lowered.contains("permission denied") { return .permission }
        if result.status == 127 || lowered.contains("docker: command not found") { return .dockerMissing }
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
    let byteCapacity: Int
    private var bytes = 0
    private(set) var lines: [LogLine] = []
    private(set) var total = 0
    var droppedCount: Int { total - lines.count }
    var lastTimestamp: String? { lines.last.flatMap { Self.timestamp(in: $0.text) } }

    init(capacity: Int = 5000, byteCapacity: Int = 4 * 1024 * 1024) {
        self.capacity = max(1, capacity); self.byteCapacity = max(1, byteCapacity)
    }

    mutating func append(_ line: String) { append(contentsOf: [line]) }

    /// Appends a batch and trims once, so a burst costs one shift of the array instead of one per line.
    mutating func append(contentsOf newLines: [String]) {
        guard !newLines.isEmpty else { return }
        for line in newLines {
            total += 1
            let cleaned = Self.clean(line)
            var bounded = String(decoding: cleaned.utf8.prefix(byteCapacity), as: UTF8.self)
            while bounded.utf8.count > byteCapacity { bounded.removeLast() }
            lines.append(LogLine(number: total, text: bounded))
            bytes += bounded.utf8.count
        }
        var removeCount = 0
        while lines.count - removeCount > capacity || bytes > byteCapacity {
            bytes -= lines[removeCount].text.utf8.count
            removeCount += 1
        }
        if removeCount > 0 { lines.removeFirst(removeCount) }
    }
    mutating func clear() { lines.removeAll(); bytes = 0 }

    static func clean(_ line: String) -> String {
        guard line.contains("\u{1B}") else { return line }
        return line.replacing(/\u{1B}\[[0-9;?]*[A-Za-z]/, with: "")
    }
    static func timestamp(in line: String) -> String? {
        line.prefixMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:.]+Z/).map { String(line[$0.range]) }
    }
}

/// Runs the system ssh client. Output is read until EOF before the exit status is checked, so no line is lost.
/// `timeout` bounds `run` only: `ConnectTimeout` covers connecting, not a docker that hangs after that.
/// Log streams are meant to stay open, so they are never timed out.
struct ProcessSSHRunner: SSHRunner {
    var executable = URL(fileURLWithPath: "/usr/bin/ssh")
    var timeout: TimeInterval = 60
    var outputLimit = 4 * 1024 * 1024
    var lineLimit = 16 * 1024
    /// Resolved on each call, so the directory is only prepared once real ssh is about to run.
    var sharing: (@Sendable () -> ConnectionSharing?)?

    /// The runner the app uses: connection sharing unless the user opted out.
    static var standard: ProcessSSHRunner {
        ProcessSSHRunner(sharing: { ConnectionSharing.configured(defaults: .standard) { ConnectionSharing.shared } })
    }

    private final class Job: @unchecked Sendable {
        let process = Process()
        let out = Pipe()
        let err = Pipe()
        let timedOut = Mutex(false)
        // Buffered, so an exit that happens before anyone is waiting is still seen.
        private let exit = AsyncStream<Void>.makeStream()
        init(executable: URL, arguments: [String]) {
            let exited = exit.continuation
            process.terminationHandler = { _ in exited.yield(); exited.finish() }
            process.executableURL = executable
            process.arguments = arguments
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = out
            process.standardError = err
        }
        // Cancellation and launch share one lock: a stop requested before launch
        // must not be forgotten just because the process is not running yet.
        private let stopped = Mutex(false)
        func start() throws {
            try stopped.withLock { stopped in
                guard !stopped else { throw CancellationError() }
                try process.run()
            }
        }
        func stop() {
            stopped.withLock { stopped in
                stopped = true
                if process.isRunning { process.terminate() }
            }
        }
        // Process.waitUntilExit can sleep forever when the process exits between its check and its run loop wait.
        func waitForExit() async { for await _ in exit.stream { break } }
    }

    private func fullArguments(_ arguments: [String]) -> [String] { (sharing?()?.options ?? []) + arguments }

    private static func readBounded(_ handle: FileHandle, limit: Int) -> (Data, Bool) {
        var result = Data()
        var overflow = false
        while let chunk = try? handle.read(upToCount: 16 * 1024), !chunk.isEmpty {
            let remaining = max(0, limit - result.count)
            result.append(chunk.prefix(remaining))
            if chunk.count > remaining { overflow = true }
        }
        return (result, overflow)
    }

    func run(arguments: [String]) async throws -> SSHResult {
        let job = Job(executable: executable, arguments: fullArguments(arguments))
        let timer = Task.detached { [timeout] in
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled else { return }
            job.timedOut.withLock { $0 = true }
            job.stop()
        }
        defer { timer.cancel() }
        let result = try await withTaskCancellationHandler {
            try await Task.detached {
                try job.start()
                let stderr = Task.detached { Self.readBounded(job.err.fileHandleForReading, limit: outputLimit) }
                let (stdout, stdoutOverflow) = Self.readBounded(job.out.fileHandleForReading, limit: outputLimit)
                let (errData, stderrOverflow) = await stderr.value
                await job.waitForExit()
                guard !stdoutOverflow, !stderrOverflow else { throw DockerError.outputLimit }
                return SSHResult(status: job.process.terminationStatus,
                                 stdout: String(decoding: stdout, as: UTF8.self), stderr: String(decoding: errData, as: UTF8.self))
            }.value
        } onCancel: { job.stop() }
        try Task.checkCancellation()
        // Only a process our timer signalled counts, so a command that finished just as the timer fired is not reported as hung.
        if job.timedOut.withLock({ $0 }) && job.process.terminationReason == .uncaughtSignal { throw DockerError.timedOut }
        return result
    }

    func stream(arguments: [String]) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingOldest(512)) { continuation in
            let job = Job(executable: executable, arguments: fullArguments(arguments))
            let task = Task.detached {
                do {
                    try job.start()
                    let stderr = Task.detached { Self.readBounded(job.err.fileHandleForReading, limit: outputLimit) }
                    var line = [UInt8]()
                    var truncated = false
                    func emit() throws {
                        var text = String(decoding: line, as: UTF8.self)
                        if truncated { text += " [line truncated]" }
                        if case .dropped = continuation.yield(text) { throw DockerError.outputLimit }
                        line.removeAll(keepingCapacity: true); truncated = false
                    }
                    for try await byte in job.out.fileHandleForReading.bytes {
                        if byte == 10 { try emit() }
                        else if line.count < max(1, lineLimit) { line.append(byte) }
                        else { truncated = true }
                    }
                    if !line.isEmpty || truncated { try emit() }
                    let (errData, stderrOverflow) = await stderr.value
                    await job.waitForExit()
                    if Task.isCancelled { continuation.finish(); return }
                    if stderrOverflow { throw DockerError.outputLimit }
                    let status = job.process.terminationStatus
                    if status == 0 { continuation.finish() } else {
                        continuation.finish(throwing: DockerSSH.error(for: SSHResult(status: status, stdout: "", stderr: String(decoding: errData, as: UTF8.self))))
                    }
                } catch { job.stop(); continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel(); job.stop() }
        }
    }
}
