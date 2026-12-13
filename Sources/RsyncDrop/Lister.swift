import Foundation

struct ListError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Lists subfolders, cached. SSH hosts use one long-lived ssh session, so each click is one round trip.
final class Lister {
    static let shared = Lister()

    private var sessions: [String: RemoteSession] = [:]
    private let lock = NSLock()
    private var cache: [String: [String]] = [:]

    static let hidden: Set<String> = ["@eaDir", "#recycle", "#snapshot", "@Recycle", "@Recently-Snapshot", "lost+found"]

    private static func key(_ dest: Destination, _ path: String) -> String { dest.host + "\u{1}" + path }

    static func path(_ comps: [String]) -> String { "/" + comps.joined(separator: "/") }

    func cached(_ dest: Destination, _ comps: [String]) -> [String]? {
        lock.lock(); defer { lock.unlock() }
        return cache[Self.key(dest, Self.path(comps))]
    }

    func list(_ dest: Destination, _ comps: [String]) async throws -> [String] {
        let path = Self.path(comps)
        let host = dest.host.trimmingCharacters(in: .whitespaces)
        let raw: [String]
        if host.isEmpty {
            raw = try Self.listLocal(path)
        } else {
            raw = try await session(for: host).list(path)
        }
        let dirs = raw
            .filter { !$0.hasPrefix(".") && !Self.hidden.contains($0) }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        store(dirs, Self.key(dest, path))
        return dirs
    }

    private func store(_ dirs: [String], _ key: String) {
        lock.lock(); defer { lock.unlock() }
        cache[key] = dirs
    }

    private func session(for host: String) -> RemoteSession {
        lock.lock(); defer { lock.unlock() }
        if let s = sessions[host] { return s }
        let s = RemoteSession(host: host)
        sessions[host] = s
        return s
    }

    private static func listLocal(_ path: String) throws -> [String] {
        let url = URL(fileURLWithPath: path)
        do {
            let items = try FileManager.default.contentsOfDirectory(
                at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
            return items.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
                .map { $0.lastPathComponent }
        } catch {
            throw ListError(message: "Can't open \(path): \(error.localizedDescription)")
        }
    }
}

/// One persistent ssh process; requests are serialized.
private final class RemoteSession {
    let host: String
    private let queue = DispatchQueue(label: "rsyncdrop.ssh")
    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private var buffer = Data()
    private var stderr = DataBox()
    private var idleTimer: DispatchWorkItem?

    // Reads a path per line, prints its folders, then \x1e OK/ERR. No single quotes (runs inside sh -c '...').
    private static let script = #"""
    while IFS= read -r p; do if cd -- "$p" 2>/dev/null; then for d in *; do [ -d "$d" ] && printf "%s\n" "$d"; done; printf "\036OK\n"; else printf "\036ERR\n"; fi; done
    """#

    init(host: String) { self.host = host }

    func list(_ path: String) async throws -> [String] {
        try await withCheckedThrowingContinuation { cont in
            queue.async {
                do {
                    cont.resume(returning: try self.request(path, retry: true))
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    private func request(_ path: String, retry: Bool) throws -> [String] {
        idleTimer?.cancel()
        defer { scheduleIdleShutdown() }
        do {
            try ensureRunning()
            guard let input, let output else { throw ListError(message: "SSH session not running.") }
            try input.write(contentsOf: Data((path + "\n").utf8))
            var names: [String] = []
            while true {
                let line = try readLine(output)
                if line.hasPrefix("\u{1e}") {
                    if line == "\u{1e}OK" { return names }
                    throw ListError(message: "Can't open \(path) on \(host) (missing or no permission).")
                }
                names.append(line)
            }
        } catch let e as ListError where e.message.hasPrefix("Can't open") {
            throw e
        } catch {
            // Session died: restart once.
            let detail = lastStderr()
            stop()
            if retry { return try request(path, retry: false) }
            throw ListError(message: detail.isEmpty ? "SSH connection to \(host) failed." : detail)
        }
    }

    private func readLine(_ fh: FileHandle) throws -> String {
        while true {
            if let i = buffer.firstIndex(of: 0x0A) {
                let line = String(decoding: buffer[buffer.startIndex..<i], as: UTF8.self)
                buffer.removeSubrange(buffer.startIndex...i)
                return line
            }
            let d = fh.availableData   // empty = EOF
            if d.isEmpty { throw ListError(message: "eof") }
            buffer.append(d)
        }
    }

    private func ensureRunning() throws {
        if let p = process, p.isRunning { return }
        stop()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        p.arguments = Rsync.sshOptions + ["-o", "ServerAliveInterval=5", "-o", "ServerAliveCountMax=2",
                                          host, "sh -c '\(Self.script)'"]
        let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = errPipe
        let errBox = DataBox()
        stderr = errBox
        errPipe.fileHandleForReading.readabilityHandler = { errBox.append($0.availableData) }
        try p.run()
        process = p
        input = inPipe.fileHandleForWriting
        output = outPipe.fileHandleForReading
        buffer = Data()
    }

    private func lastStderr() -> String {
        let s = String(decoding: stderr.data, as: UTF8.self)
        let lines = s.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard let last = lines.last else { return "" }
        if last.contains("Permission denied") {
            return "SSH key login to \(host) was refused: your key isn't on the NAS yet."
        }
        if last.contains("Host key verification failed") {
            return "\(host)'s host key isn't known yet (never connected from this Mac)."
        }
        return last
    }

    private func stop() {
        if let p = process, p.isRunning { p.terminate() }
        try? input?.close()
        process = nil
        input = nil
        output = nil
        buffer = Data()
    }

    // Close after 10 idle minutes.
    private func scheduleIdleShutdown() {
        let item = DispatchWorkItem { [weak self] in self?.stop() }
        idleTimer = item
        queue.asyncAfter(deadline: .now() + 600, execute: item)
    }
}
