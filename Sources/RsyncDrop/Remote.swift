import AppKit

/// Shell commands on a destination (over SSH, or locally).
enum Remote {
    enum Policy { case keepBoth, replace }

    static func shq(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func exec(_ dest: Destination, _ script: String) async -> (Int32, String, String) {
        let host = dest.host.trimmingCharacters(in: .whitespaces)
        if host.isEmpty {
            return await Rsync.run(["-c", script], executable: "/bin/sh")
        }
        // Explicit sh: the login shell may be zsh/fish.
        return await Rsync.run(Rsync.sshOptions + [host, "sh -c " + shq(script)], executable: "/usr/bin/ssh")
    }

    /// Which of `names` already exist in `dir`.
    static func conflicts(_ dest: Destination, dir: String, names: [String]) async throws -> [String] {
        let tests = names.map { n in
            "{ [ -e \(shq(n)) ] || [ -L \(shq(n)) ]; } && printf '%s\\n' \(shq(n))"
        }.joined(separator: "; ")
        let script = "cd -- \(shq(dir)) 2>/dev/null || exit 0; \(tests); exit 0"
        let (status, out, err) = await exec(dest, script)
        guard status == 0 else { throw ListError(message: err.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return out.split(separator: "\n").map(String.init)
    }

    @discardableResult
    static func removeStaging(_ dest: Destination, dir: String, staging: String) async -> Bool {
        guard staging.hasPrefix(".rsyncdrop-") else { return false }   // never rm anything else
        let (status, _, _) = await exec(dest, "cd -- \(shq(dir)) && rm -rf -- \(shq(staging))")
        return status == 0
    }

    /// Moves items from staging into `dir`, handling clashes. Returns the final names.
    static func finalize(_ dest: Destination, dir: String, staging: String,
                         items: [(name: String, base: String, ext: String)], policy: Policy) async throws -> [String] {
        var script = """
        set -e
        cd -- \(shq(dir))
        place() {
          t="$2$3"
          if [ -e "$t" ] || [ -L "$t" ]; then
            if [ "$4" = replace ]; then rm -rf -- "$t"
            else i=2; while [ -e "$2 $i$3" ] || [ -L "$2 $i$3" ]; do i=$((i+1)); done; t="$2 $i$3"; fi
          fi
          mv -- "$1" "$t"
          printf '%s\\n' "$t"
        }

        """
        let mode = policy == .replace ? "replace" : "keep"
        for it in items {
            script += "place \(shq(staging + "/" + it.name)) \(shq(it.base)) \(shq(it.ext)) \(mode)\n"
        }
        script += "rmdir -- \(shq(staging))\n"
        let (status, out, err) = await exec(dest, script)
        guard status == 0 else {
            throw ListError(message: "Couldn't move items into place: " + err.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return out.split(separator: "\n").map(String.init)
    }

    /// "photo.jpg" → ("photo", ".jpg"); folders keep their whole name.
    static func split(_ url: URL) -> (name: String, base: String, ext: String) {
        let name = url.lastPathComponent
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        let ext = url.pathExtension
        if ext.isEmpty || (isDir.boolValue && !NSWorkspace.shared.isFilePackage(atPath: url.path)) {
            return (name, name, "")
        }
        return (name, String(name.dropLast(ext.count + 1)), "." + ext)
    }
}
