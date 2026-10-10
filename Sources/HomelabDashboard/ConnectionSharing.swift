import Darwin
import Foundation

/// Reuses one ssh connection per destination (OpenSSH ControlMaster), so each poll skips the TCP, key exchange
/// and authentication round trips. The master lives only for `persistSeconds` after its last use, and the
/// control sockets sit in a directory only this user can enter.
struct ConnectionSharing: Sendable, Equatable {
    let directory: URL
    var persistSeconds = 120

    // macOS limits a unix socket path to 104 bytes. ssh names the socket `%C` (a 40 character hash) and
    // binds it through a temporary name with a 17 character suffix.
    private static let maxSocketPath = 104
    private static let hashLength = 40
    private static let bindSuffixLength = 17

    var options: [String] {
        ["-o", "ControlMaster=auto", "-o", "ControlPath=\(directory.path)/%C", "-o", "ControlPersist=\(persistSeconds)"]
    }

    /// Prepares the directory, or returns nil when sharing cannot be made safe, so callers fall back to a
    /// fresh connection each time. A missing parent is not created, a symlink is never followed, and a
    /// directory someone else owns is never used.
    static func make(in directory: URL, persistSeconds: Int = 120) -> ConnectionSharing? {
        let path = directory.path
        guard path.utf8.count + 1 + hashLength + bindSuffixLength <= maxSocketPath else { return nil }
        var info = stat()
        if lstat(path, &info) == 0 {
            guard (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == getuid() else { return nil }
            if info.st_mode & 0o077 != 0, chmod(path, 0o700) != 0 { return nil }
        } else {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                        attributes: [.posixPermissions: 0o700])
            } catch { return nil }
        }
        return ConnectionSharing(directory: directory, persistSeconds: persistSeconds)
    }

    static let shared = make(in: URL(fileURLWithPath: NSHomeDirectory() + "/.ssh/homelab-dashboard"))

    /// `defaults write <bundle id> shareSSHConnections -bool NO` turns sharing off. The directory is not
    /// touched while it is off.
    static func configured(defaults: UserDefaults, prepare: () -> ConnectionSharing?) -> ConnectionSharing? {
        defaults.object(forKey: "shareSSHConnections") as? Bool ?? true ? prepare() : nil
    }
}
