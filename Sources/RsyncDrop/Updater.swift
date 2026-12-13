import AppKit

/// Notify-only update check against the latest GitHub release.
enum Updater {
    static let repo = "tohaimate/RsyncDrop"
    private static var timer: Timer?
    private static var checking = false

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    /// At launch, then every 24 hours.
    static func start() {
        autoCheck()
        timer = Timer.scheduledTimer(withTimeInterval: 24 * 60 * 60, repeats: true) { _ in autoCheck() }
    }

    private static func autoCheck() {
        if Prefs.shared.checkForUpdates { check(manual: false) }
    }

    /// Manual checks also report "up to date" and errors.
    static func check(manual: Bool) {
        guard !checking else { return }
        checking = true
        var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("RsyncDrop/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 15
        URLSession.shared.dataTask(with: req) { data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            var result: Result<Release, Error>
            if let error {
                result = .failure(error)
            } else if status == 404 {
                result = .failure(UpdateError("No release of RsyncDrop has been published yet."))
            } else if status != 200 {
                result = .failure(UpdateError("GitHub answered with HTTP \(status)."))
            } else if let data, let r = try? JSONDecoder().decode(Release.self, from: data) {
                result = .success(r)
            } else {
                result = .failure(UpdateError("Couldn't read GitHub's reply."))
            }
            DispatchQueue.main.async {
                checking = false
                handle(result, manual: manual)
            }
        }.resume()
    }

    private static func handle(_ result: Result<Release, Error>, manual: Bool) {
        switch result {
        case .failure(let e):
            if manual { alert("Couldn't check for updates", e.localizedDescription, buttons: ["OK"]) }
        case .success(let r):
            let latest = r.version
            guard isNewer(latest, than: currentVersion) else {
                if manual { alert("You're up to date", "RsyncDrop \(currentVersion) is the latest version.", buttons: ["OK"]) }
                return
            }
            let d = UserDefaults.standard
            if !manual && d.string(forKey: "skippedVersion") == latest { return }

            let title = "RsyncDrop \(latest) is available"
            if installedWithHomebrew {
                let choice = alert(title, "You have \(currentVersion). Update it with Homebrew:\n\nbrew upgrade rsyncdrop",
                                   buttons: ["Copy Command", "Skip This Version", "Later"])
                if choice == 0 {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("brew upgrade rsyncdrop", forType: .string)
                } else if choice == 1 {
                    d.set(latest, forKey: "skippedVersion")
                }
            } else {
                let choice = alert(title, "You have \(currentVersion).",
                                   buttons: ["Download", "Skip This Version", "Later"])
                if choice == 0, let url = URL(string: r.html_url) {
                    NSWorkspace.shared.open(url)
                } else if choice == 1 {
                    d.set(latest, forKey: "skippedVersion")
                }
            }
        }
    }

    /// "1.10" > "1.9"
    static func isNewer(_ a: String, than b: String) -> Bool {
        func parts(_ s: String) -> [Int] { s.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 } }
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    static var installedWithHomebrew: Bool {
        let fm = FileManager.default
        return ["/opt/homebrew", "/usr/local"].contains { prefix in
            fm.fileExists(atPath: prefix + "/Caskroom/rsyncdrop") || fm.fileExists(atPath: prefix + "/Cellar/rsyncdrop")
        }
    }

    @discardableResult
    private static func alert(_ title: String, _ text: String, buttons: [String]) -> Int {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        buttons.forEach { a.addButton(withTitle: $0) }
        NSApp.activate(ignoringOtherApps: true)
        return a.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
    }

    private struct Release: Decodable {
        let tag_name: String
        let html_url: String
        /// "v1.2" → "1.2"
        var version: String { tag_name.hasPrefix("v") || tag_name.hasPrefix("V") ? String(tag_name.dropFirst()) : tag_name }
    }

    private struct UpdateError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
}
