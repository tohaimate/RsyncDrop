import AppKit

/// SSH key login setup. ssh runs in BatchMode, so passwords can't work.
enum SSHSetup {
    static let sshDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")

    /// First default key that exists.
    static var publicKey: URL? {
        ["id_ed25519", "id_ecdsa", "id_rsa"]
            .map { sshDir.appendingPathComponent($0 + ".pub") }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Creates ~/.ssh/id_ed25519 (no passphrase). Returns an error message or nil.
    static func createKey() async -> String? {
        Rsync.ensureSSHDir()
        let path = sshDir.appendingPathComponent("id_ed25519").path
        guard !FileManager.default.fileExists(atPath: path) else { return nil }
        let (status, _, err) = await Rsync.run(
            ["-q", "-t", "ed25519", "-N", "", "-C", NSUserName() + "@" + (Host.current().localizedName ?? "mac") + " (RsyncDrop)", "-f", path],
            executable: "/usr/bin/ssh-keygen")
        return status == 0 ? nil : (err.isEmpty ? "ssh-keygen failed (\(status))." : err)
    }

    static func copyPublicKey() -> Bool {
        guard let url = publicKey, let key = try? String(contentsOf: url, encoding: .utf8) else { return false }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(key.trimmingCharacters(in: .whitespacesAndNewlines), forType: .string)
        return true
    }

    /// Runs `ssh-copy-id` in Terminal, so the password goes to ssh, not the app.
    static func installKeyInTerminal(host: String) throws {
        let host = host.trimmingCharacters(in: .whitespaces)
        let q = Remote.shq(host)
        let identity = publicKey.map { "-i " + Remote.shq($0.path) + " " } ?? ""
        let script = """
        #!/bin/bash
        rm -f -- "$0"
        clear
        printf 'RsyncDrop: installing your SSH key on %s\\n' \(q)
        echo "If asked, confirm the host fingerprint and enter the password for that account."
        echo
        if /usr/bin/ssh-copy-id \(identity)-o ControlPath=none \(q); then
          echo; echo "Done. Go back to RsyncDrop Settings and press Test."
        else
          echo; echo "That didn't work. Check the user and host, and that SSH is enabled on the NAS."
        fi
        echo; read -n 1 -s -r -p "Press any key to close this window."
        """
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("rsyncdrop-setup-\(UUID().uuidString.prefix(8)).command")
        try script.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        NSWorkspace.shared.open(url)
    }

    static func looksLikeAuthProblem(_ message: String) -> Bool {
        ["key login", "host key", "Permission denied", "Host key verification failed"]
            .contains { message.localizedCaseInsensitiveContains($0) }
    }
}
