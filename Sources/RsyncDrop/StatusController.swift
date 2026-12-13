import SwiftUI
import Combine

/// Menu bar item and panel. AppKit, not MenuBarExtra, so the panel resizes cleanly.
final class StatusController {
    static let shared = StatusController()

    private var item: NSStatusItem?
    private var panel: KeyPanel?
    private var resignObserver: Any?
    private var subs = Set<AnyCancellable>()

    func install() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.target = self
        item.button?.action = #selector(toggle)
        item.button?.imagePosition = .imageLeading
        self.item = item

        let t = TransferManager.shared
        t.$current.combineLatest(t.$percent)
            .receive(on: RunLoop.main)
            .sink { [weak self] current, percent in self?.updateButton(active: current != nil, percent: percent) }
            .store(in: &subs)
    }

    private func updateButton(active: Bool, percent: Int?) {
        guard let b = item?.button else { return }
        let symbol = active ? "arrow.up.circle" : "externaldrive"
        b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "RsyncDrop")
        b.title = active ? " " + (percent.map { "\($0)%" } ?? "…") : ""
        b.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
    }

    @objc private func toggle() {
        if panel != nil { close() } else { open() }
    }

    func open() {
        guard let button = item?.button, let buttonWindow = button.window else { return }
        let p = KeyPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .statusBar
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false

        let anchor = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let root = MenuContent(close: { [weak self] in self?.close() }, onSize: { [weak self, weak p] size in
            guard let self, let p else { return }
            self.place(p, size: size, under: anchor)
        })
        .environmentObject(TransferManager.shared)
        p.contentView = NSHostingView(rootView: root)
        panel = p

        place(p, size: p.contentView!.fittingSize, under: anchor)
        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)
        button.highlight(true)

        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: p, queue: .main
        ) { [weak self] _ in self?.close() }
    }

    /// Pins the panel under the menu bar item.
    private func place(_ p: NSPanel, size: CGSize, under anchor: CGRect) {
        guard size.width > 0, size.height > 0 else { return }
        let screen = NSScreen.screens.first { $0.frame.contains(anchor.origin) } ?? NSScreen.main
        var x = anchor.minX
        if let vf = screen?.visibleFrame { x = min(max(x, vf.minX + 8), vf.maxX - size.width - 8) }
        let frame = CGRect(x: x, y: anchor.minY - 6 - size.height, width: size.width, height: size.height)
        if p.frame != frame { p.setFrame(frame, display: true) }
    }

    func close() {
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        panel?.orderOut(nil)
        panel = nil
        item?.button?.highlight(false)
    }
}
