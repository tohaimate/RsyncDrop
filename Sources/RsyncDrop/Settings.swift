import SwiftUI
import ServiceManagement

enum SettingsWindow {
    private static var window: NSWindow?

    static var isVisible: Bool { window?.isVisible ?? false }

    static func show() {
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
            w.title = "RsyncDrop Settings"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct SettingsView: View {
    @ObservedObject var prefs = Prefs.shared
    @State private var tests: [UUID: (ok: Bool, text: String)] = [:]
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var rsyncVersion = ""
    @State private var publicKey = SSHSetup.publicKey
    @State private var keyMessage: String?
    @State private var showHelp = false

    var body: some View {
        Form {
            Section("Shortcut") {
                LabeledContent("Send Finder selection:") { ShortcutRecorder() }
            }

            Section {
                if let publicKey {
                    LabeledContent("Key") {
                        HStack {
                            Text("~/.ssh/" + publicKey.lastPathComponent).foregroundStyle(.secondary)
                            Button("Copy Public Key") {
                                keyMessage = SSHSetup.copyPublicKey() ? "Copied. Paste it into the NAS user's SSH keys." : "Couldn't read the key."
                            }
                        }
                    }
                } else {
                    LabeledContent("Key") {
                        HStack {
                            Text("No SSH key on this Mac").foregroundStyle(.orange)
                            Button("Create Key") { Task { await createKey() } }
                        }
                    }
                }
                if let keyMessage {
                    Text(keyMessage).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
            } header: {
                Text("SSH Key Login")
            }

            Section {
                ForEach($prefs.destinations) { $d in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            TextField("", text: $d.name, prompt: Text("Name"))
                                .labelsHidden()
                                .frame(width: 90)
                            TextField("", text: $d.host, prompt: Text("user@host (blank = this Mac)"))
                                .labelsHidden()
                            TextField("", text: $d.startPath, prompt: Text("/"))
                                .labelsHidden()
                                .frame(width: 120)
                                .help("Start folder: where the popup opens (see \"Popup opens at\" below).")
                            Button("Test") { test(d) }
                            Button {
                                prefs.destinations.removeAll { $0.id == d.id }
                            } label: { Image(systemName: "minus.circle.fill") }
                                .buttonStyle(.borderless)
                                .foregroundStyle(.red)
                        }
                        if let t = tests[d.id] {
                            Text(t.text)
                                .font(.caption)
                                .foregroundStyle(t.ok ? .green : .red)
                                .textSelection(.enabled)
                        }
                        if !d.host.trimmingCharacters(in: .whitespaces).isEmpty,
                           let t = tests[d.id], !t.ok, SSHSetup.looksLikeAuthProblem(t.text) {
                            Button("Set Up Key Login…") { Task { await setUpKeyLogin(d) } }
                                .controlSize(.small)
                                .help("Opens Terminal running ssh-copy-id \(d.host), then you press Test.")
                        }
                    }
                }
                Button("Add Destination") {
                    prefs.destinations.append(Destination(name: prefs.destinations.isEmpty ? "NAS" : ""))
                }
                Picker("Popup opens at", selection: $prefs.openAtLastFolder) {
                    Text("Last used folder").tag(true)
                    Text("Start folder").tag(false)
                }
            } header: {
                HStack {
                    Text("Destinations")
                    Spacer()
                    HelpLink { showHelp.toggle() }
                        .controlSize(.small)
                        .popover(isPresented: $showHelp, arrowEdge: .trailing) { DestinationsHelp() }
                }
            }

            Section("Deleting originals") {
                Toggle("Delete originals by default", isOn: $prefs.deleteByDefault)
                Picker("Deleted originals go to", selection: $prefs.permanentDelete) {
                    Text("Trash").tag(false)
                    Text("Deleted permanently").tag(true)
                }
                Text("Originals are only deleted after rsync reports every file transferred successfully.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Advanced") {
                TextField("Extra rsync options", text: $prefs.extraArgs, prompt: Text("--exclude=.DS_Store"))
                Toggle("Check for updates automatically", isOn: $prefs.checkForUpdates)
                    .help("Once a day, asks GitHub for the latest RsyncDrop release. It only tells you; nothing is downloaded.")
                Toggle("Launch at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, on in
                        do {
                            if on { try SMAppService.mainApp.register() }
                            else { try SMAppService.mainApp.unregister() }
                        } catch {
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
                LabeledContent("rsync", value: "\(Rsync.path)  \(rsyncVersion)")
                if !Rsync.isModern {
                    Text("Using macOS's built-in rsync: no progress percentage. Run `brew install rsync` for full support.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 620, height: 600)
        .task {
            let v = await Rsync.version()
            rsyncVersion = v.replacingOccurrences(of: "rsync  version ", with: "v")
                .components(separatedBy: "  ").first ?? v
        }
    }

    private func createKey() async {
        if let err = await SSHSetup.createKey() {
            keyMessage = "✗ " + err
        } else {
            publicKey = SSHSetup.publicKey
            keyMessage = "Created ~/.ssh/id_ed25519."
        }
    }

    private func setUpKeyLogin(_ d: Destination) async {
        if SSHSetup.publicKey == nil { await createKey() }
        guard SSHSetup.publicKey != nil else { return }
        do {
            try SSHSetup.installKeyInTerminal(host: d.host)
            tests[d.id] = (true, "Finish in Terminal, then press Test.")
        } catch {
            tests[d.id] = (false, "✗ Couldn't open Terminal: " + error.localizedDescription)
        }
    }

    private func test(_ d: Destination) {
        tests[d.id] = (true, "Connecting…")
        Task {
            do {
                let dirs = try await Lister.shared.list(d, d.startComponents)
                await MainActor.run { tests[d.id] = (true, "✓ Connected, \(dirs.count) folders") }
            } catch {
                await MainActor.run { tests[d.id] = (false, "✗ " + error.localizedDescription) }
            }
        }
    }
}

/// The "?" next to Destinations.
private struct DestinationsHelp: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Destinations").font(.headline)
            Text("Each row is **Name · Host · Start folder**. You pick the actual folder in the popup every time. **Popup opens at** decides where it starts: the folder you last sent to on that destination, or always its start folder. ⌘1–9 switches destination in the popup.")
            Text("**Host** is `user@host`, or a Host alias from `~/.ssh/config` (custom port, user or key). Leave it blank to send to a folder on this Mac, such as a mounted share in `/Volumes`.")
            Divider()
            Text("SSH key login").font(.headline)
            Text("RsyncDrop never types or stores passwords, so every SSH host needs key login:")
            VStack(alignment: .leading, spacing: 4) {
                Text("1. Enable SSH on the NAS for that user (Synology: Control Panel → Terminal & SNMP; TrueNAS: System → Services → SSH).")
                Text("2. Create a key here if this Mac has none.")
                Text("3. Press **Test**. If the key isn't on the NAS yet, **Set Up Key Login…** appears: it runs `ssh-copy-id` in Terminal, where you enter the NAS password once.")
                Text("4. Press **Test** again.")
            }
            Text("Or paste the key from **Copy Public Key** into the NAS user's SSH keys yourself.")
                .foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 360)
        .padding(16)
    }
}
