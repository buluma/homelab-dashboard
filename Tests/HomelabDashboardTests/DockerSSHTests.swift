import Foundation
import Synchronization
import Testing
@testable import HomelabDashboard

private final class FakeRunner: SSHRunner, @unchecked Sendable {
    let calls = Mutex<[[String]]>([])
    var result = SSHResult(status: 0, stdout: "", stderr: "")
    var lines: [String] = []
    var streamFailure: Error?

    func run(arguments: [String]) async throws -> SSHResult {
        calls.withLock { $0.append(arguments) }
        return result
    }
    func stream(arguments: [String]) -> AsyncThrowingStream<String, Error> {
        calls.withLock { $0.append(arguments) }
        let (lines, failure) = (lines, streamFailure)
        return AsyncThrowingStream { continuation in
            for line in lines { continuation.yield(line) }
            continuation.finish(throwing: failure)
        }
    }
}

@Suite(.serialized)
struct DockerSSHTests {
    @Test func sshTargetsRejectOptionInjectionAndShellSyntax() throws {
        for good in ["heimdal", "pi@100.117.132.92", "pi@raspi4.local", "heimdal-ts", "fd7a:115c::1"] {
            #expect(try DockerSSH.validate(target: good) == good)
        }
        for bad in ["", " ", "-oProxyCommand=touch /tmp/x", "-p22", "pi@host;reboot", "a b", "pi@host\nid", "$(id)", "pi@@host"] {
            #expect(throws: DockerError.self) { try DockerSSH.validate(target: bad) }
        }
    }

    @Test func containerNamesAreRestrictedToDockerNameCharacters() throws {
        for good in ["grafana", "immich_server", "redmine-dashboard-postgres-1", "a.b-c_d", "9lives"] {
            #expect(try DockerSSH.validate(container: good) == good)
        }
        for bad in ["", "-rf", "x; rm -rf /", "a b", "$(id)", "`id`", "a|b", "../etc", "name\n"] {
            #expect(throws: DockerError.self) { try DockerSSH.validate(container: bad) }
        }
    }

    @Test func restartBuildsExactNonInteractiveCommand() async throws {
        let runner = FakeRunner()
        try await DockerSSH(target: "pi@100.117.132.92", runner: runner).restart("grafana")
        let calls = runner.calls.withLock { $0 }
        #expect(calls == [["-o", "BatchMode=yes", "-o", "ConnectTimeout=8", "-o", "ServerAliveInterval=15",
                           "-o", "ServerAliveCountMax=3", "--", "pi@100.117.132.92", "docker restart grafana"]])
    }

    @Test func restartRejectsBadInputWithoutRunningSSH() async {
        let runner = FakeRunner()
        await #expect(throws: DockerError.self) { try await DockerSSH(target: "heimdal", runner: runner).restart("x; reboot") }
        await #expect(throws: DockerError.self) { try await DockerSSH(target: "-oProxyCommand=x", runner: runner).restart("grafana") }
        #expect(runner.calls.withLock { $0.isEmpty })
    }

    @Test func remoteFailuresGetActionableMessages() async {
        let cases: [(SSHResult, String)] = [
            (SSHResult(status: 255, stdout: "", stderr: "Host key verification failed.\n"), "host key"),
            (SSHResult(status: 255, stdout: "", stderr: "ssh: connect to host 1.2.3.4 port 22: Operation timed out"), "reach"),
            (SSHResult(status: 255, stdout: "", stderr: "pi@1.2.3.4: Permission denied (publickey)."), "key"),
            (SSHResult(status: 1, stdout: "", stderr: "permission denied while trying to connect to the Docker daemon socket"), "permission"),
            (SSHResult(status: 1, stdout: "", stderr: "Error response from daemon: No such container: grafana"), "No such container"),
            (SSHResult(status: 127, stdout: "", stderr: "bash: docker: command not found"), "docker")
        ]
        for (result, fragment) in cases {
            let runner = FakeRunner()
            runner.result = result
            do {
                try await DockerSSH(target: "heimdal", runner: runner).restart("grafana")
                Issue.record("Expected failure for \(result.stderr)")
            } catch {
                #expect(error.localizedDescription.localizedCaseInsensitiveContains(fragment), "\(error.localizedDescription) lacks \(fragment)")
            }
        }
    }

    @Test func logsMergeStderrAndStreamLines() async throws {
        let runner = FakeRunner()
        runner.lines = ["2026-10-10T10:00:00Z one", "2026-10-10T10:00:01Z two"]
        var received: [String] = []
        for try await line in DockerSSH(target: "heimdal", runner: runner).logs("grafana", tail: 200) { received.append(line) }
        #expect(received == runner.lines)
        let call = try #require(runner.calls.withLock { $0.first })
        #expect(call.last == "docker logs --follow --tail 200 --timestamps grafana 2>&1")
        #expect(call.suffix(2).first == "heimdal")
    }

    @Test func logsResumeAfterTimestampWithoutRepeatingTail() async throws {
        let runner = FakeRunner()
        for try await _ in DockerSSH(target: "heimdal", runner: runner).logs("grafana", tail: 200, since: "2026-10-10T10:00:01.123456789Z") {}
        let call = try #require(runner.calls.withLock { $0.first })
        #expect(call.last == "docker logs --follow --since 2026-10-10T10:00:01.123456789Z --timestamps grafana 2>&1")
    }

    @Test func logsRejectUnsafeSinceValue() async {
        let runner = FakeRunner()
        let stream = DockerSSH(target: "heimdal", runner: runner).logs("grafana", tail: 10, since: "1; reboot")
        await #expect(throws: DockerError.self) { for try await _ in stream {} }
        #expect(runner.calls.withLock { $0.isEmpty })
    }

    @Test func logStreamFailureSurfacesAfterBufferedLines() async throws {
        let runner = FakeRunner()
        runner.lines = ["one"]
        runner.streamFailure = DockerError.remote("boom")
        var received: [String] = []
        await #expect(throws: DockerError.self) {
            for try await line in DockerSSH(target: "heimdal", runner: runner).logs("grafana", tail: 5) { received.append(line) }
        }
        #expect(received == ["one"])
    }

    @Test func logBufferStripsAnsiAndKeepsOnlyNewestLines() {
        var buffer = LogBuffer(capacity: 3)
        for line in ["\u{1B}[31mred\u{1B}[0m", "b", "c", "d"] { buffer.append(line) }
        #expect(buffer.lines.map(\.text) == ["b", "c", "d"])
        #expect(buffer.lines.map(\.number) == [2, 3, 4])
        #expect(buffer.droppedCount == 1)
        #expect(LogBuffer.clean("\u{1B}[1;32mok\u{1B}[0m plain") == "ok plain")
        #expect(buffer.lastTimestamp == nil)
        buffer.append("2026-10-10T10:00:02.5Z hello")
        #expect(buffer.lastTimestamp == "2026-10-10T10:00:02.5Z")
    }

    @Test func profilesDecodeWithoutSSHTargetAndRejectBadOnes() throws {
        let json = #"{"id":"7B1C8F2E-3D0B-4B8F-A0F1-0A1B2C3D4E5F","name":"Old","endpoint":"http://100.1.1.1:9091","nodeJob":"node-exporter","nodeInstance":"n:9100","containerJob":"cadvisor","containerInstance":"","linkHost":"","showServiceLinks":false,"showAllTargets":false}"#
        let old = try JSONDecoder().decode(HostProfile.self, from: Data(json.utf8))
        #expect(old.sshTarget == nil)
        var bad = old
        bad.sshTarget = "-oProxyCommand=x"
        #expect(throws: ProfileError.self) { try bad.validated() }
        var padded = old
        padded.sshTarget = "  pi@host  "
        #expect(try padded.validated().sshTarget == "pi@host")
        padded.sshTarget = "   "
        #expect(try padded.validated().sshTarget == nil)
    }

    @Test func builtInHostsCarryTheirSSHTargets() {
        #expect(HostProfile.heimdal.sshTarget == "heimdal")
        #expect(HostProfile.controller.sshTarget == "pi@100.117.132.92")
        #expect(HostProfile.piHole.sshTarget == "pi@100.75.249.92")
    }

    @MainActor @Test func existingBuiltInProfilesGainSSHTargetsOnceAndKeepCustomOnes() throws {
        let defaults = UserDefaults(suiteName: "ssh-migration-\(UUID().uuidString)")!
        var controller = HostProfile.controller
        controller.sshTarget = nil
        var custom = HostProfile.piHole
        custom.sshTarget = "pi@custom"
        var heimdal = HostProfile.heimdal
        heimdal.sshTarget = nil
        defaults.set(try JSONEncoder().encode([heimdal, controller, custom]), forKey: "hostProfiles")
        defaults.set(1, forKey: "builtInHostsVersion")
        defaults.set(2, forKey: "piHoleProfilesVersion")
        let model = AppModel(defaults: defaults, startImmediately: false)
        let targets = Dictionary(uniqueKeysWithValues: model.monitors.map { ($0.profile.name, $0.profile.sshTarget) })
        #expect(targets["Heimdal"] == "heimdal")
        #expect(targets["Controller"] == "pi@100.117.132.92")
        #expect(targets["Pi-hole"] == "pi@custom")
        #expect(defaults.integer(forKey: "sshTargetsVersion") == 1)
    }

    @MainActor @Test func restartRunsOverSSHRecordsActivityAndClearsBusyState() async throws {
        let runner = FakeRunner()
        let defaults = UserDefaults(suiteName: "restart-\(UUID().uuidString)")!
        let monitor = HostMonitor(profile: .controller, defaults: defaults, startImmediately: false, runner: runner)
        await monitor.restartContainer("grafana")
        #expect(runner.calls.withLock { $0.first?.last } == "docker restart grafana")
        #expect(monitor.restarting.isEmpty)
        #expect(monitor.actionError == nil)
        #expect(monitor.activity.first?.text == "Restarted grafana.")
    }

    @MainActor @Test func failedRestartReportsErrorAndStaysQuietAboutSuccess() async throws {
        let runner = FakeRunner()
        runner.result = SSHResult(status: 1, stdout: "", stderr: "Error response from daemon: No such container: grafana")
        let defaults = UserDefaults(suiteName: "restart-fail-\(UUID().uuidString)")!
        let monitor = HostMonitor(profile: .controller, defaults: defaults, startImmediately: false, runner: runner)
        await monitor.restartContainer("grafana")
        #expect(monitor.actionError?.contains("No such container") == true)
        #expect(monitor.restarting.isEmpty)
        #expect(monitor.activity.first?.warning == true)
    }

    @MainActor @Test func hostWithoutSSHTargetNeverSpawnsSSH() async throws {
        let runner = FakeRunner()
        let defaults = UserDefaults(suiteName: "restart-none-\(UUID().uuidString)")!
        var profile = HostProfile.controller
        profile.sshTarget = nil
        let monitor = HostMonitor(profile: profile, defaults: defaults, startImmediately: false, runner: runner)
        await monitor.restartContainer("grafana")
        #expect(runner.calls.withLock { $0.isEmpty })
        #expect(monitor.actionError != nil)
        #expect(monitor.docker == nil)
    }

    @MainActor @Test func logSessionResumesFromLastTimestampWithoutDuplicatingTheBoundaryLine() async throws {
        let runner = FakeRunner()
        runner.lines = ["2026-10-10T10:00:00Z one", "2026-10-10T10:00:01Z two"]
        runner.streamFailure = DockerError.unreachable
        let session = ContainerLogSession(hostName: "Heimdal", container: "grafana", docker: DockerSSH(target: "heimdal", runner: runner))
        session.start()
        try await session.waitUntilIdle()
        #expect(session.state == .failed(DockerError.unreachable.localizedDescription))
        #expect(session.buffer.lines.map(\.text) == runner.lines)

        // --since is inclusive, so the server repeats the boundary line.
        runner.lines = ["2026-10-10T10:00:01Z two", "2026-10-10T10:00:02Z three"]
        runner.streamFailure = nil
        session.start()
        try await session.waitUntilIdle()
        #expect(session.state == .ended)
        #expect(session.buffer.lines.map(\.text) == ["2026-10-10T10:00:00Z one", "2026-10-10T10:00:01Z two", "2026-10-10T10:00:02Z three"])
        let second = try #require(runner.calls.withLock { $0.last })
        #expect(second.last == "docker logs --follow --since 2026-10-10T10:00:01Z --timestamps grafana 2>&1")
    }

    private static let psOutput = """
    {"Image":"grafana/grafana:13.1.2","Names":"grafana","State":"running","Status":"Up 34 hours"}
    {"Image":"lscr.io/linuxserver/heimdall:latest","Names":"heimdall","State":"exited","Status":"Exited (0) 8 days ago"}
    not json at all
    {"Image":"x","Names":"bad name; reboot","State":"running","Status":"Up"}
    {"Image":"redis:7","Names":"app,legacy-link","State":"restarting","Status":"Restarting (1) 3 seconds ago"}
    {"Image":"nameless","Names":"","State":"running","Status":"Up"}
    """

    @Test func listUsesPsAllAndSkipsUnparseableOrUnsafeLines() async throws {
        let runner = FakeRunner()
        runner.result = SSHResult(status: 0, stdout: Self.psOutput, stderr: "")
        let containers = try await DockerSSH(target: "heimdal", runner: runner).list()
        #expect(containers.map(\.name) == ["grafana", "heimdall", "app"])
        #expect(containers.map(\.state) == ["running", "exited", "restarting"])
        #expect(containers[1].status == "Exited (0) 8 days ago")
        #expect(containers[0].image == "grafana/grafana:13.1.2")
        let call = try #require(runner.calls.withLock { $0.first })
        #expect(call.last == "docker ps -a --format '{{json .}}'")
    }

    @Test func listFailureUsesTheSameErrorMapping() async {
        let runner = FakeRunner()
        runner.result = SSHResult(status: 255, stdout: "", stderr: "Host key verification failed.")
        await #expect(throws: DockerError.hostKey) { try await DockerSSH(target: "pi@1.2.3.4", runner: runner).list() }
    }

    @Test func rowsShowStoppedContainersAndJoinResourceUseByName() {
        let seen = Date(timeIntervalSince1970: 100)
        let observed = [ContainerObservation(name: "grafana", lastSeen: seen, cpu: 1.5, memory: 1024),
                        ContainerObservation(name: "sidecar", lastSeen: seen, cpu: 0.1, memory: 10)]
        let inventory = [DockerContainer(name: "heimdall", image: "h", state: "exited", status: "Exited (0) 8 days ago"),
                         DockerContainer(name: "grafana", image: "g", state: "running", status: "Up 1 hour")]
        let rows = ContainerRow.merge(inventory: inventory, observed: observed)
        #expect(rows.map(\.name) == ["grafana", "sidecar", "heimdall"])
        #expect(rows[0].cpu == 1.5 && rows[0].memory == 1024 && rows[0].lastSeen == seen)
        #expect(rows[0].isRunning == true)
        #expect(rows[1].state == nil && rows[1].isRunning == nil)
        #expect(rows[2].isRunning == false && rows[2].cpu == nil)
    }

    @Test func rowsFallBackToCadvisorOnlyWhenNoInventory() {
        let seen = Date(timeIntervalSince1970: 100)
        let rows = ContainerRow.merge(inventory: [], observed: [ContainerObservation(name: "b", lastSeen: seen, cpu: 1, memory: 2),
                                                                ContainerObservation(name: "a", lastSeen: seen, cpu: 1, memory: 2)])
        #expect(rows.map(\.name) == ["a", "b"])
        #expect(rows.allSatisfy { $0.state == nil })
    }

    @MainActor @Test func inventoryRefreshStoresContainersAndClearsThemOnFailure() async {
        let runner = FakeRunner()
        runner.result = SSHResult(status: 0, stdout: Self.psOutput, stderr: "")
        let defaults = UserDefaults(suiteName: "inventory-\(UUID().uuidString)")!
        let monitor = HostMonitor(profile: .heimdal, defaults: defaults, startImmediately: false, runner: runner)
        await monitor.refreshInventory()
        #expect(monitor.inventory.count == 3)
        #expect(monitor.inventoryError == nil)
        runner.result = SSHResult(status: 255, stdout: "", stderr: "ssh: connect to host x port 22: Operation timed out")
        await monitor.refreshInventory()
        // A stale list would show states Docker may no longer have, so the page falls back to cAdvisor only.
        #expect(monitor.inventory.isEmpty)
        #expect(monitor.inventoryError == DockerError.unreachable.localizedDescription)
        runner.result = SSHResult(status: 0, stdout: Self.psOutput, stderr: "")
        await monitor.refreshInventory()
        #expect(monitor.inventory.count == 3)
        #expect(monitor.inventoryError == nil)
    }

    @MainActor @Test func inventoryRefreshWithoutSSHTargetDoesNothing() async {
        let runner = FakeRunner()
        let defaults = UserDefaults(suiteName: "inventory-none-\(UUID().uuidString)")!
        var profile = HostProfile.heimdal
        profile.sshTarget = nil
        let monitor = HostMonitor(profile: profile, defaults: defaults, startImmediately: false, runner: runner)
        await monitor.refreshInventory()
        #expect(runner.calls.withLock { $0.isEmpty })
        #expect(monitor.inventory.isEmpty && monitor.inventoryError == nil)
    }

    @MainActor @Test func successfulRestartRefreshesInventory() async {
        let runner = FakeRunner()
        runner.result = SSHResult(status: 0, stdout: Self.psOutput, stderr: "")
        let defaults = UserDefaults(suiteName: "inventory-restart-\(UUID().uuidString)")!
        let monitor = HostMonitor(profile: .heimdal, defaults: defaults, startImmediately: false, runner: runner)
        await monitor.restartContainer("heimdall")
        let commands = runner.calls.withLock { $0.map(\.last) }
        #expect(commands == ["docker restart heimdall", "docker ps -a --format '{{json .}}'"])
        #expect(monitor.inventory.count == 3)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["HOMELAB_LIVE_TEST"] == "1"))
    func liveLogsFromEveryHost() async throws {
        for (profile, container) in [(HostProfile.heimdal, "node-exporter"), (.controller, "node-exporter"), (.piHole, "node-exporter")] {
            let docker = DockerSSH(target: try #require(profile.sshTarget), runner: ProcessSSHRunner())
            var count = 0
            for try await _ in docker.logs(container, tail: 5, follow: false) { count += 1 }
            #expect(count > 0, "\(profile.name) returned no log lines")
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["HOMELAB_LIVE_TEST"] == "1"))
    func liveInventoryListsEveryContainerOnEveryHost() async throws {
        for profile in [HostProfile.heimdal, .controller, .piHole] {
            let docker = DockerSSH(target: try #require(profile.sshTarget), runner: ProcessSSHRunner())
            let containers = try await docker.list()
            #expect(!containers.isEmpty, "\(profile.name) returned no containers")
            print("\(profile.name): \(containers.count) containers, stopped: \(containers.filter { $0.state != "running" }.map(\.name))")
        }
    }

    /// Restarts a real container. Opt-in only: HOMELAB_LIVE_RESTART="Heimdal:container-name".
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HOMELAB_LIVE_RESTART"] != nil))
    func liveRestartOfNamedContainer() async throws {
        let spec = try #require(ProcessInfo.processInfo.environment["HOMELAB_LIVE_RESTART"]).split(separator: ":", maxSplits: 1).map(String.init)
        let (hostName, container) = try (#require(spec.first), #require(spec.last))
        let profile = try #require([HostProfile.heimdal, .controller, .piHole].first { $0.name == hostName })
        let docker = DockerSSH(target: try #require(profile.sshTarget), runner: ProcessSSHRunner())
        let before = try #require(try await docker.list().first { $0.name == container })
        print("before: \(before.state) · \(before.status)")
        try await docker.restart(container)
        let after = try #require(try await docker.list().first { $0.name == container })
        print("after: \(after.state) · \(after.status)")
        #expect(after.state == "running")
    }
}
