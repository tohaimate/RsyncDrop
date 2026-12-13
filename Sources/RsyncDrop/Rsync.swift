import Foundation

struct RsyncError: LocalizedError {
    let status: Int32
    let stderr: String
    var errorDescription: String? { Rsync.describe(status: status, stderr: stderr) }
}

enum Rsync {
    /// Prefer Homebrew rsync; macOS's openrsync has no progress.
    static let path: String = ["/opt/homebrew/bin/rsync", "/usr/local/bin/rsync"]
        .first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/usr/bin/rsync"
    static let isModern = path != "/usr/bin/rsync"

    /// BatchMode: never prompt for a password. ControlMaster: share one connection.
    static let sshOptions = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=8",
                             "-o", "ControlMaster=auto", "-o", "ControlPath=~/.ssh/rsyncdrop-%C",
                             "-o", "ControlPersist=600"]
    static let sshCommand = (["ssh"] + sshOptions).joined(separator: " ")

    static func ensureSSHDir() {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
        }
    }

    /// e.g. "user@host:/mnt/tank/"
    static func url(_ dest: Destination, _ comps: [String]) -> String {
        let path = comps.isEmpty ? "/" : "/" + comps.joined(separator: "/") + "/"
        var host = dest.host.trimmingCharacters(in: .whitespaces)
        while host.hasSuffix(":") { host.removeLast() }
        return host.isEmpty ? path : host + ":" + path
    }

    /// e.g. "NAS:/mnt/tank/archive"
    static func display(_ dest: Destination, _ comps: [String]) -> String {
        "\(dest.name):/" + comps.joined(separator: "/")
    }

    static func describe(status: Int32, stderr: String) -> String {
        let lines = stderr.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("rsync error:") }
        let detail = lines.last.map { String($0) } ?? ""
        switch status {
        case 255: return "SSH connection failed. \(detail) (RsyncDrop needs SSH key login: see Settings.)"
        case 23: return "Some files couldn't be transferred. \(detail)"
        case 12, 10, 5: return "Connection to the NAS failed. \(detail)"
        case 20: return "Cancelled."
        default: return detail.isEmpty ? "rsync exited with code \(status)." : detail
        }
    }

    /// Runs to completion: (status, stdout, stderr).
    static func run(_ args: [String], executable: String = path) async -> (Int32, String, String) {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: executable)
                p.arguments = args
                let out = Pipe(), err = Pipe()
                p.standardOutput = out
                p.standardError = err
                p.standardInput = FileHandle.nullDevice
                let errBuf = DataBox()
                err.fileHandleForReading.readabilityHandler = { errBuf.append($0.availableData) }
                do { try p.run() } catch {
                    cont.resume(returning: (-1, "", error.localizedDescription)); return
                }
                let o = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                err.fileHandleForReading.readabilityHandler = nil
                errBuf.append(err.fileHandleForReading.readDataToEndOfFile())
                cont.resume(returning: (p.terminationStatus,
                                        String(decoding: o, as: UTF8.self),
                                        String(decoding: errBuf.data, as: UTF8.self)))
            }
        }
    }

    static func version() async -> String {
        let (_, out, _) = await run(["--version"])
        return out.split(separator: "\n").first.map(String.init) ?? "unknown"
    }
}

final class DataBox {
    private let lock = NSLock()
    private(set) var data = Data()
    func append(_ d: Data) { lock.lock(); data.append(d); lock.unlock() }
}
