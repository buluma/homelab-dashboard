import Foundation
import Testing
@testable import HomelabDashboard

private func shortTempDirectory() -> URL {
    // Unix socket paths are capped at 104 bytes, so the system temp directory is too long to test with.
    URL(fileURLWithPath: "/tmp/hdt-" + UUID().uuidString.prefix(8))
}

@Suite(.serialized)
struct ConnectionSharingTests {
    @Test func optionsReuseOneMasterPerDestinationAndLetItExpire() {
        let sharing = ConnectionSharing(directory: URL(fileURLWithPath: "/Users/x/.ssh/homelab-dashboard"), persistSeconds: 120)
        #expect(sharing.options == ["-o", "ControlMaster=auto", "-o", "ControlPath=/Users/x/.ssh/homelab-dashboard/%C", "-o", "ControlPersist=120"])
    }

    @Test func createsAPrivateDirectory() throws {
        let directory = shortTempDirectory()
        try FileManager.default.createDirectory(at: directory.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let sharing = try #require(ConnectionSharing.make(in: directory))
        #expect(sharing.directory == directory)
        let mode = try #require(FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as? Int)
        #expect(mode == 0o700)
    }

    @Test func tightensAnExistingDirectoryWeOwn() throws {
        let directory = shortTempDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(ConnectionSharing.make(in: directory) != nil)
        let mode = try #require(FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as? Int)
        #expect(mode == 0o700)
    }

    @Test func refusesASymlinkInPlaceOfTheDirectory() throws {
        let target = shortTempDirectory()
        let link = shortTempDirectory()
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        defer { try? FileManager.default.removeItem(at: link); try? FileManager.default.removeItem(at: target) }
        #expect(ConnectionSharing.make(in: link) == nil)
    }

    @Test func refusesAPathTooLongForAUnixSocket() {
        // ssh adds a 40 character hash and a 17 character suffix while binding; macOS allows 104 bytes in all.
        let long = URL(fileURLWithPath: "/tmp/" + String(repeating: "a", count: 60))
        #expect(ConnectionSharing.make(in: long) == nil)
        let fits = URL(fileURLWithPath: "/tmp/" + String(repeating: "a", count: 40))
        #expect(fits.path.utf8.count + 1 + 40 + 17 <= 104)
    }

    @Test func doesNotCreateMissingParents() {
        #expect(ConnectionSharing.make(in: URL(fileURLWithPath: "/tmp/hdt-missing-\(UUID().uuidString.prefix(6))/cm")) == nil)
    }

    @Test func optOutSwitchWinsAndDefaultIsOn() {
        let defaults = UserDefaults(suiteName: "sharing-\(UUID().uuidString)")!
        let sharing = ConnectionSharing(directory: URL(fileURLWithPath: "/tmp/x"))
        #expect(ConnectionSharing.configured(defaults: defaults) { sharing } == sharing)
        defaults.set(false, forKey: "shareSSHConnections")
        #expect(ConnectionSharing.configured(defaults: defaults) { Issue.record("must not even prepare the directory when opted out"); return sharing } == nil)
        defaults.set(true, forKey: "shareSSHConnections")
        #expect(ConnectionSharing.configured(defaults: defaults) { sharing } == sharing)
    }

    // MARK: the runner applies it

    private func withStub(_ body: String, _ run: (URL) async throws -> Void) async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "share-stub-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let stub = dir.appending(path: "ssh")
        try ("#!/bin/sh\n" + body + "\n").write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        try await run(stub)
    }

    @Test func runnerPutsTheSharingOptionsBeforeTheCallersArguments() async throws {
        try await withStub(#"echo "$*""#) { stub in
            let sharing = ConnectionSharing(directory: URL(fileURLWithPath: "/Users/x/.ssh/homelab-dashboard"), persistSeconds: 90)
            let runner = ProcessSSHRunner(executable: stub, sharing: { sharing })
            let result = try await runner.run(arguments: ["-o", "BatchMode=yes", "--", "heimdal", "docker ps"])
            #expect(result.stdout == "-o ControlMaster=auto -o ControlPath=/Users/x/.ssh/homelab-dashboard/%C -o ControlPersist=90 -o BatchMode=yes -- heimdal docker ps\n")
        }
    }

    @Test func runnerStreamsThroughTheSameOptions() async throws {
        try await withStub(#"echo "$*""#) { stub in
            let sharing = ConnectionSharing(directory: URL(fileURLWithPath: "/tmp/x"))
            var lines: [String] = []
            for try await line in ProcessSSHRunner(executable: stub, sharing: { sharing }).stream(arguments: ["--", "heimdal", "docker logs"]) { lines.append(line) }
            #expect(lines == ["-o ControlMaster=auto -o ControlPath=/tmp/x/%C -o ControlPersist=120 -- heimdal docker logs"])
        }
    }

    @Test func runnerWithoutSharingPassesArgumentsUntouched() async throws {
        try await withStub(#"echo "$*""#) { stub in
            let result = try await ProcessSSHRunner(executable: stub).run(arguments: ["--", "heimdal", "true"])
            #expect(result.stdout == "-- heimdal true\n")
            let unavailable = try await ProcessSSHRunner(executable: stub, sharing: { nil }).run(arguments: ["--", "heimdal", "true"])
            #expect(unavailable.stdout == "-- heimdal true\n")
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["HOMELAB_LIVE_TEST"] == "1"))
    func liveSecondCallReusesTheMasterAndIsFaster() async throws {
        let directory = URL(fileURLWithPath: NSHomeDirectory() + "/.ssh/hd-live-" + UUID().uuidString.prefix(6))
        let sharing = try #require(ConnectionSharing.make(in: directory, persistSeconds: 15))
        defer { try? FileManager.default.removeItem(at: directory) }
        let docker = DockerSSH(target: try #require(HostProfile.heimdal.sshTarget), runner: ProcessSSHRunner(sharing: { sharing }))
        let clock = ContinuousClock()
        var times: [Duration] = []
        for _ in 0..<3 { times.append(try await clock.measure { _ = try await docker.list() }) }
        print("cold \(times[0]) warm \(times[1]) \(times[2])")
        #expect(min(times[1], times[2]) < times[0])
        let sockets = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(sockets.count == 1, "expected exactly one master socket, found \(sockets)")
    }
}
