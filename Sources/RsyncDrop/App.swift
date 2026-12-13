import SwiftUI
import UserNotifications

@main
struct RsyncDropApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        Settings { EmptyView() }
            .commands {
                CommandGroup(replacing: .appSettings) {
                    Button("Settings…") { SettingsWindow.show() }
                        .keyboardShortcut(",", modifiers: .command)
                }
            }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Rsync.ensureSSHDir()
        Notifier.setup()
        StatusController.shared.install()
        NSApp.servicesProvider = ServiceProvider.shared
        NSUpdateDynamicServices()
        Hotkey.shared.action = { Coordinator.sendFinderSelection() }
        Hotkey.shared.register(Prefs.shared.shortcut)
        Updater.start()
        if Prefs.shared.destinations.isEmpty { SettingsWindow.show() }
    }

    // Quitting mid-transfer cancels and removes the partial copy before exiting
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let t = TransferManager.shared
        guard t.current != nil else { return .terminateNow }
        t.clearQueue()
        t.whenIdle = { NSApp.reply(toApplicationShouldTerminate: true) }
        t.cancelCurrent()
        return .terminateLater
    }
}

// Finder right-click
final class ServiceProvider: NSObject {
    static let shared = ServiceProvider()

    @objc func sendToNAS(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = (pboard.readObjects(forClasses: [NSURL.self],
                                       options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        guard !urls.isEmpty else {
            error.pointee = "No files were passed to RsyncDrop." as NSString
            return
        }
        DispatchQueue.main.async { Coordinator.send(urls) }
    }
}

enum Coordinator {
    static func send(_ urls: [URL]) {
        guard !Prefs.shared.destinations.isEmpty else { SettingsWindow.show(); return }
        PickerController.shared.show(items: urls.map { $0.standardizedFileURL })
    }

    static func sendFinderSelection(requireFinderFront: Bool = true) {
        guard !Prefs.shared.destinations.isEmpty else { SettingsWindow.show(); return }
        // hotkey only acts on Finder
        if requireFinderFront,
           NSWorkspace.shared.frontmostApplication?.bundleIdentifier != "com.apple.finder" {
            NSSound.beep()
            return
        }
        switch Finder.selection() {
        case .success(let urls) where !urls.isEmpty:
            PickerController.shared.show(items: urls)
        case .success:
            NSSound.beep()
        case .failure(let e):
            Notifier.post("Couldn't read the Finder selection",
                          e.localizedDescription + "\nAllow RsyncDrop to control Finder in System Settings → Privacy & Security → Automation.")
        }
    }

    static func chooseItems() {
        guard !Prefs.shared.destinations.isEmpty else { SettingsWindow.show(); return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.prompt = "Choose"
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            PickerController.shared.show(items: panel.urls)
        }
    }
}

enum Finder {
    static func selection() -> Result<[URL], Error> {
        let source = """
        tell application "Finder"
            set sel to selection as alias list
            set out to ""
            repeat with a in sel
                set out to out & POSIX path of a & linefeed
            end repeat
            return out
        end tell
        """
        var errInfo: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&errInfo)
        if let errInfo {
            let msg = errInfo[NSAppleScript.errorMessage] as? String ?? "AppleScript error"
            let code = errInfo[NSAppleScript.errorNumber] as? Int ?? -1
            return .failure(NSError(domain: "Finder", code: code, userInfo: [NSLocalizedDescriptionKey: msg]))
        }
        let urls = (result?.stringValue ?? "")
            .split(separator: "\n")
            .map { p -> URL in
                var s = String(p)
                while s.count > 1 && s.hasSuffix("/") { s.removeLast() }
                return URL(fileURLWithPath: s)
            }
        return .success(urls)
    }
}

enum Notifier {
    private static let delegate = Delegate()

    static func setup() {
        let c = UNUserNotificationCenter.current()
        c.delegate = delegate
        c.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func post(_ title: String, _ body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    private final class Delegate: NSObject, UNUserNotificationCenterDelegate {
        func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
            completionHandler([.banner, .sound])
        }
    }
}
