import Foundation

final class TransferManager: ObservableObject {
    static let shared = TransferManager()

    struct Job: Identifiable {
        let id = UUID()
        let sources: [URL]
        let dest: Destination
        let dir: String
        let label: String
        let deleteOriginals: Bool
        let policy: Remote.Policy

        /// Hidden folder rsync writes into; moved into place on success, deleted otherwise.
        var staging: String { ".rsyncdrop-" + id.uuidString.prefix(8).lowercased() }

        var itemsDescription: String {
            sources.count == 1 ? sources[0].lastPathComponent : "\(sources.count) items"
        }
    }

    @Published private(set) var current: Job?
    @Published private(set) var queued: [Job] = []
    @Published private(set) var percent: Int?
    @Published private(set) var detail = ""
    @Published private(set) var currentFile = ""
    @Published private(set) var transferred = ""
    @Published private(set) var speed = ""
    @Published private(set) var eta = ""
    @Published private(set) var lastResult: String?

    private var process: Process?
    /// Called once the current job finishes (for quitting).
    var whenIdle: (() -> Void)?
    private var cancelled = false
    private var stdoutBuf = Data()

    func enqueue(_ job: Job) {
        queued.append(job)
        startNext()
    }

    func cancelCurrent() {
        guard let p = process else { return }
        cancelled = true
        p.terminate()
    }

    func clearQueue() { queued.removeAll() }

    func removeQueued(_ id: UUID) { queued.removeAll { $0.id == id } }

    private var activeJobs: [Job] { (current.map { [$0] } ?? []) + queued }

    func inFlight(_ urls: [URL]) -> [URL] {
        let busy = Set(activeJobs.flatMap { $0.sources.map(\.standardizedFileURL.path) })
        return urls.filter { busy.contains($0.standardizedFileURL.path) }
    }

    func pendingNames(_ dest: Destination, dir: String) -> Set<String> {
        Set(activeJobs.filter { $0.dest.host == dest.host && $0.dir == dir }
            .flatMap { $0.sources.map(\.lastPathComponent) })
    }

    private func startNext() {
        guard current == nil, !queued.isEmpty else { return }
        let job = queued.removeFirst()
        current = job
        percent = Rsync.isModern ? 0 : nil
        detail = "Starting…"
        currentFile = ""
        transferred = ""; speed = ""; eta = ""
        cancelled = false
        stdoutBuf = Data()

        var args = ["-a", "-e", Rsync.sshCommand]
        if Rsync.isModern {
            args += ["--no-inc-recursive", "--info=progress2,name1", "--outbuf=N", "--mkpath"]
        }
        args += Prefs.shared.extraArgsList
        args += job.sources.map { $0.path }   // no trailing slash: copy the item itself
        args.append(Rsync.url(job.dest, job.dir.split(separator: "/").map(String.init) + [job.staging]))

        let p = Process()
        p.executableURL = URL(fileURLWithPath: Rsync.path)
        p.arguments = args
        p.standardInput = FileHandle.nullDevice
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        let errBuf = DataBox()

        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            guard !d.isEmpty else { return }
            DispatchQueue.main.async { self?.consume(d) }
        }
        err.fileHandleForReading.readabilityHandler = { errBuf.append($0.availableData) }

        p.terminationHandler = { [weak self] p in
            out.fileHandleForReading.readabilityHandler = nil
            err.fileHandleForReading.readabilityHandler = nil
            errBuf.append(err.fileHandleForReading.readDataToEndOfFile())
            let stderr = String(decoding: errBuf.data, as: UTF8.self)
            let status = p.terminationStatus
            DispatchQueue.main.async { self?.finished(job, status: status, stderr: stderr) }
        }

        process = p
        do {
            try p.run()
        } catch {
            process = nil
            finished(job, status: -1, stderr: error.localizedDescription)
        }
    }

    // Progress lines end in \r, file names in \n.
    private func consume(_ data: Data) {
        stdoutBuf.append(data)
        while let i = stdoutBuf.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
            let line = String(decoding: stdoutBuf[stdoutBuf.startIndex..<i], as: UTF8.self)
            stdoutBuf.removeSubrange(stdoutBuf.startIndex...i)
            handle(line.trimmingCharacters(in: .whitespaces))
        }
    }

    private func handle(_ line: String) {
        guard !line.isEmpty else { return }
        // "  1,234,567  42%   10.50MB/s    0:00:03 (xfr#1, to-chk=5/10)"
        if let m = line.firstMatch(of: /^([\d,]+)B?\s+(\d+)%\s+(\S+)\s+(\d+:\d{2}:\d{2})/) {
            percent = Int(m.2)
            let bytes = Int64(m.1.replacingOccurrences(of: ",", with: "")) ?? 0
            transferred = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
            speed = String(m.3).replacingOccurrences(of: "B/s", with: " B/s")
            eta = Self.formatETA(String(m.4))
            detail = ""
        } else if !line.hasPrefix("sending incremental") && !line.hasSuffix("files to consider") && !line.hasPrefix("created ") {
            currentFile = line
        }
    }

    private func finished(_ job: Job, status: Int32, stderr: String) {
        process = nil
        let wasCancelled = cancelled
        let what = job.itemsDescription

        if wasCancelled || status != 0 {
            let msg = wasCancelled ? "" : Rsync.describe(status: status, stderr: stderr)
            detail = "Removing partial transfer…"
            percent = nil
            Task {
                let cleaned = await Remote.removeStaging(job.dest, dir: job.dir, staging: job.staging)
                await MainActor.run {
                    let leftover = cleaned ? "" : "\nCouldn't remove the partial copy: \(job.dir)/\(job.staging)"
                    if wasCancelled {
                        self.lastResult = "Cancelled: \(what)"
                        Notifier.post("Transfer cancelled", "\(what) → \(job.label). Originals kept." + leftover)
                    } else {
                        self.lastResult = "Failed: \(what) — \(msg)"
                        Notifier.post("Transfer failed", "\(what) → \(job.label)\n\(msg)" + leftover)
                    }
                    self.advance()
                }
            }
            return
        }

        // rsync succeeded: move into place.
        detail = "Finishing…"
        Task {
            do {
                let placed = try await Remote.finalize(job.dest, dir: job.dir, staging: job.staging,
                                                       items: job.sources.map(Remote.split), policy: job.policy)
                let renamed = zip(job.sources, placed).filter { $0.0.lastPathComponent != $0.1 }.map { $0.1 }
                let note = renamed.isEmpty ? "" : "\nSaved as: " + renamed.joined(separator: ", ")
                await MainActor.run { self.deleteOriginalsIfNeeded(job, note: note) }
            } catch {
                // Data is safe in staging; keep originals.
                await MainActor.run {
                    let msg = "\(error.localizedDescription)\nFiles are in \(job.dir)/\(job.staging)"
                    self.lastResult = "Failed: \(what) — \(msg)"
                    Notifier.post("Transfer couldn't finish", msg)
                    self.advance()
                }
            }
        }
    }

    private func deleteOriginalsIfNeeded(_ job: Job, note: String) {
        let what = job.itemsDescription
        guard job.deleteOriginals else {
            lastResult = "Copied \(what) → \(job.label)"
            Notifier.post("Copied to NAS", "\(what) → \(job.label)" + note)
            advance()
            return
        }
        let permanent = Prefs.shared.permanentDelete
        detail = permanent ? "Deleting originals…" : "Moving originals to Trash…"
        DispatchQueue.global(qos: .userInitiated).async {
            var failures: [String] = []
            for u in job.sources {
                do {
                    if permanent { try FileManager.default.removeItem(at: u) }
                    else { try FileManager.default.trashItem(at: u, resultingItemURL: nil) }
                } catch {
                    failures.append(u.lastPathComponent)
                }
            }
            DispatchQueue.main.async {
                if failures.isEmpty {
                    let how = permanent ? "deleted" : "moved to Trash"
                    self.lastResult = "Moved \(what) → \(job.label)"
                    Notifier.post("Moved to NAS", "\(what) → \(job.label)\nOriginals \(how)." + note)
                } else {
                    self.lastResult = "Sent \(what), but couldn't delete: \(failures.joined(separator: ", "))"
                    Notifier.post("Sent, but delete failed", "Couldn't delete: \(failures.joined(separator: ", "))")
                }
                self.advance()
            }
        }
    }

    /// "0:25:47" → "25m 47s left"
    private static func formatETA(_ s: String) -> String {
        let p = s.split(separator: ":").compactMap { Int($0) }
        guard p.count == 3 else { return "" }
        if p[0] > 0 { return "\(p[0])h \(p[1])m left" }
        if p[1] > 0 { return "\(p[1])m \(p[2])s left" }
        return "\(p[2])s left"
    }

    private func advance() {
        transferred = ""; speed = ""; eta = ""
        current = nil
        percent = nil
        detail = ""
        currentFile = ""
        if let w = whenIdle { whenIdle = nil; w(); return }
        startNext()
    }
}
