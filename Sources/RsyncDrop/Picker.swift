import SwiftUI

final class PickerModel: ObservableObject {
    let items: [URL]
    @Published var destIndex: Int
    @Published var path: [String] = []
    @Published var folders: [String] = []
    @Published var highlighted = 0 {        // 0 = "Send here"
        didSet { if highlighted != oldValue { schedulePrefetch() } }
    }
    @Published var loading = false
    @Published var error: String?
    @Published var newFolder = ""
    @Published var deleteOriginals = Prefs.shared.deleteByDefault
    @Published var conflicts: [String] = []
    @Published var checking = false
    @Published var notice: String?
    var conflictsIncludeQueued = false
    var onClose: (() -> Void)?
    private var loadToken = 0
    private var prefetchWork: DispatchWorkItem?

    init(items: [URL]) {
        self.items = items
        let dests = Prefs.shared.destinations
        destIndex = dests.firstIndex { $0.id == Prefs.shared.lastDestination } ?? 0
        path = Prefs.shared.initialPath(for: dests[destIndex])
    }

    var dest: Destination { Prefs.shared.destinations[destIndex] }

    /// Shows the cached listing, then refreshes.
    func load(highlight name: String? = nil, fallbackToRoot: Bool = true) {
        loadToken += 1
        let token = loadToken
        error = nil
        let dest = self.dest, comps = path
        if let cached = Lister.shared.cached(dest, comps) {
            loading = false
            apply(cached, highlight: name)
        } else {
            loading = true
            folders = []
            highlighted = 0
        }
        Task {
            do {
                let f = try await Lister.shared.list(dest, comps)
                await MainActor.run {
                    guard token == self.loadToken else { return }
                    self.loading = false
                    if f != self.folders {
                        let current = self.highlighted > 0 && self.highlighted <= self.folders.count
                            ? self.folders[self.highlighted - 1] : name
                        self.apply(f, highlight: current)
                    }
                    self.prefetchParent()
                }
            } catch {
                await MainActor.run {
                    guard token == self.loadToken else { return }
                    // Remembered folder is gone: fall back once.
                    if fallbackToRoot && self.path != self.dest.startComponents {
                        self.path = self.dest.startComponents
                        self.load(fallbackToRoot: false)
                        return
                    }
                    self.loading = false
                    self.error = error.localizedDescription
                }
            }
        }
    }

    private func apply(_ f: [String], highlight name: String?) {
        folders = f
        highlighted = name.flatMap { f.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
    }

    /// Prefetch so → is instant.
    private func schedulePrefetch() {
        prefetchWork?.cancel()
        guard highlighted > 0, highlighted <= folders.count else { return }
        let dest = self.dest, comps = path + [folders[highlighted - 1]]
        guard Lister.shared.cached(dest, comps) == nil else { return }
        let work = DispatchWorkItem { Task { _ = try? await Lister.shared.list(dest, comps) } }
        prefetchWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    /// Prefetch so ← is instant.
    private func prefetchParent() {
        guard !path.isEmpty else { return }
        let dest = self.dest, comps = Array(path.dropLast())
        guard Lister.shared.cached(dest, comps) == nil else { return }
        Task { _ = try? await Lister.shared.list(dest, comps) }
    }

    func move(_ delta: Int) { highlighted = max(0, min(folders.count, highlighted + delta)) }

    func open(_ index: Int? = nil) {
        let i = index ?? highlighted
        guard i > 0, i <= folders.count else { return }
        path.append(folders[i - 1])
        load()
    }

    func up() {
        guard let last = path.popLast() else { return }
        load(highlight: last)
    }

    func goTo(depth: Int) {
        guard depth < path.count else { return }
        let child = path[depth]
        path = Array(path.prefix(depth))
        load(highlight: child)
    }

    func selectDest(_ i: Int) {
        guard i != destIndex, Prefs.shared.destinations.indices.contains(i) else { return }
        destIndex = i
        path = Prefs.shared.initialPath(for: dest)
        load()
    }

    var targetComponents: [String] {
        var comps = path
        if highlighted > 0 && highlighted <= folders.count { comps.append(folders[highlighted - 1]) }
        comps += newFolder.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return comps
    }

    func send() {
        guard !checking, conflicts.isEmpty, notice == nil else { return }
        let busy = TransferManager.shared.inFlight(items)
        if !busy.isEmpty && busy.count == items.count {
            notice = items.count == 1 ? "“\(items[0].lastPathComponent)” is already being sent." : "These items are already being sent."
            return
        }
        let dest = self.dest, dir = Lister.path(targetComponents)
        let names = sendable.map { $0.lastPathComponent }
        let queuedHere = TransferManager.shared.pendingNames(dest, dir: dir)
        checking = true
        Task {
            // If this check fails, finalize still keeps both.
            let existing = (try? await Remote.conflicts(dest, dir: dir, names: names)) ?? []
            let found = existing + names.filter { queuedHere.contains($0) && !existing.contains($0) }
            await MainActor.run {
                self.checking = false
                self.conflictsIncludeQueued = names.contains { queuedHere.contains($0) }
                if found.isEmpty { self.enqueue(.keepBoth) } else { self.conflicts = found }
            }
        }
    }

    var sendable: [URL] {
        let busy = Set(TransferManager.shared.inFlight(items))
        return items.filter { !busy.contains($0) }
    }

    func resolve(_ policy: Remote.Policy) {
        conflicts = []
        enqueue(policy)
    }

    private func enqueue(_ policy: Remote.Policy) {
        let comps = targetComponents
        Prefs.shared.lastDestination = dest.id
        Prefs.shared.setLastPath(path, for: dest)
        TransferManager.shared.enqueue(.init(
            sources: sendable,
            dest: dest,
            dir: Lister.path(comps),
            label: Rsync.display(dest, comps),
            deleteOriginals: deleteOriginals,
            policy: policy))
        onClose?()
    }

    var conflictMessage: String {
        let folder = targetComponents.last ?? "/"
        let verb = conflictsIncludeQueued ? "already exists or is queued for" : "already exists in"
        return conflicts.count == 1
            ? "“\(conflicts[0])” \(verb) “\(folder)”."
            : "\(conflicts.count) items \(verb.replacingOccurrences(of: "exists", with: "exist").replacingOccurrences(of: "is queued", with: "are queued")) “\(folder)”."
    }

    func cancel() { onClose?() }
}

struct PickerView: View {
    @ObservedObject var m: PickerModel
    @ObservedObject var prefs = Prefs.shared

    /// Segments up to 4 destinations, then a dropdown.
    @ViewBuilder private var destinationSwitcher: some View {
        let dests = prefs.destinations
        let selection = Binding(get: { m.destIndex }, set: { m.selectDest($0) })
        if dests.count > 4 {
            // Real key equivalents so macOS draws ⌘1–9 in the menu.
            Menu {
                ForEach(dests.indices, id: \.self) { i in
                    let item = Toggle(dests[i].name, isOn: Binding(get: { m.destIndex == i },
                                                                    set: { if $0 { m.selectDest(i) } }))
                    if i < 9 {
                        item.keyboardShortcut(KeyEquivalent(Character(String(i + 1))), modifiers: .command)
                    } else {
                        item
                    }
                }
            } label: {
                Text(dests.indices.contains(m.destIndex) ? dests[m.destIndex].name : "")
            }
            .frame(maxWidth: .infinity)
        } else if dests.count > 1 {
            Picker("", selection: selection) {
                ForEach(dests.indices, id: \.self) { i in
                    Text(dests[i].name).tag(i)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            destinationSwitcher
            breadcrumb
            list
            TextField("New subfolder (optional)", text: $m.newFolder)
                .textFieldStyle(.roundedBorder)
            if let notice = m.notice {
                HStack {
                    Image(systemName: "info.circle.fill").foregroundStyle(.secondary)
                    Text(notice).lineLimit(2)
                    Spacer()
                    Button("OK") { m.cancel() }
                        .buttonStyle(.borderedProminent)
                }
            } else if m.conflicts.isEmpty {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Toggle("Delete originals", isOn: $m.deleteOriginals)
                        if m.deleteOriginals {
                            Text(prefs.permanentDelete ? "Permanently, after a successful transfer" : "To the Trash, after a successful transfer")
                                .font(.caption)
                                .foregroundStyle(prefs.permanentDelete ? .red : .secondary)
                        }
                    }
                    Spacer()
                    if m.checking { ProgressView().controlSize(.small) }
                    Button("Cancel") { m.cancel() }
                    Button(m.deleteOriginals ? "Move" : "Copy") { m.send() }
                        .buttonStyle(.borderedProminent)
                        .disabled(m.checking)
                }
            } else {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                    Text(m.conflictMessage)
                        .lineLimit(2)
                        .truncationMode(.middle)
                    Spacer()
                    Button("Back") { m.conflicts = [] }
                    Button("Replace") { m.resolve(.replace) }
                    Button("Keep Both") { m.resolve(.keepBoth) }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(16)
        .frame(width: 460)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.1)))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: m.items[0].path))
                .resizable()
                .frame(width: 36, height: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(m.items.count == 1 ? m.items[0].lastPathComponent : "\(m.items.count) items")
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("→ " + Rsync.display(m.dest, m.targetComponents))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
        }
    }

    private var breadcrumb: some View {
        HStack(spacing: 3) {
            crumb("\(m.dest.name):/", current: m.path.isEmpty) { m.goTo(depth: 0) }
            ForEach(Array(m.path.enumerated()), id: \.offset) { i, name in
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                crumb(name, current: i == m.path.count - 1) { m.goTo(depth: i + 1) }
            }
            Spacer()
        }
        .font(.callout)
        .lineLimit(1)
    }

    private func crumb(_ title: String, current: Bool, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .foregroundStyle(current ? .primary : .secondary)
            .fontWeight(current ? .semibold : .regular)
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    row(0, icon: "arrow.down.to.line", name: m.path.last.map { "Into “\($0)”" } ?? "Into /", chevron: false)
                    ForEach(Array(m.folders.enumerated()), id: \.offset) { i, name in
                        row(i + 1, icon: "folder", name: name, chevron: true)
                    }
                }
                .padding(4)
            }
            .frame(height: 230)
            .background(RoundedRectangle(cornerRadius: 8).fill(.background.opacity(0.6)))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
            .overlay {
                if m.loading { ProgressView().controlSize(.small) }
                else if let e = m.error {
                    Text(e).font(.caption).foregroundStyle(.red).multilineTextAlignment(.center).padding()
                }
            }
            .onChange(of: m.highlighted) { _, new in proxy.scrollTo(new) }
        }
    }

    private func row(_ i: Int, icon: String, name: String, chevron: Bool) -> some View {
        let on = m.highlighted == i
        return HStack(spacing: 8) {
            Image(systemName: icon).frame(width: 16)
            Text(name).lineLimit(1).truncationMode(.middle)
            Spacer()
            if chevron { Image(systemName: "chevron.right").font(.caption).opacity(0.5) }
        }
        .fontWeight(i == 0 ? .semibold : .regular)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .foregroundStyle(on ? Color.white : Color.primary)
        .background(RoundedRectangle(cornerRadius: 5).fill(on ? Color.accentColor : .clear))
        .contentShape(Rectangle())
        .id(i)
        // clickCount, so single clicks don't wait for the double-click delay.
        .onTapGesture {
            if (NSApp.currentEvent?.clickCount ?? 1) >= 2 { i == 0 ? m.send() : m.open(i) }
            else { m.highlighted = i }
        }
    }
}

final class PickerController {
    static let shared = PickerController()
    private var panel: NSPanel?
    private var model: PickerModel?
    private var keyMonitor: Any?
    private var resignObserver: Any?
    private var frameObservers: [Any] = []
    private var top: CGFloat = 0   // fixed top edge while the panel resizes

    func show(items: [URL]) {
        close(hideApp: false)
        let m = PickerModel(items: items)
        m.onClose = { [weak self] in self?.close() }
        model = m

        let hc = NSHostingController(rootView: PickerView(m: m))
        hc.sizingOptions = [.preferredContentSize]
        let p = KeyPanel(contentViewController: hc)
        p.styleMask = [.borderless, .fullSizeContentView]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isMovableByWindowBackground = true
        p.level = .floating
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        panel = p

        NSApp.activate(ignoringOtherApps: true)
        p.setContentSize(hc.view.fittingSize)
        placeInitially(p)
        p.makeKeyAndOrderFront(nil)
        frameObservers = [
            NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: p, queue: .main) { [weak self, weak p] _ in
                guard let self, let p else { return }
                self.keepOnScreen(p)
            },
            NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: p, queue: .main) { [weak self, weak p] _ in
                guard let self, let p else { return }
                self.top = p.frame.maxY   // user dragged it
            },
        ]

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            self?.handle(e) ?? e
        }
        // Clicking away closes it.
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: p, queue: .main
        ) { [weak self] _ in self?.close() }

        m.load()
    }

    private func handle(_ e: NSEvent) -> NSEvent? {
        guard let m = model, let panel, e.window === panel else { return e }
        let editingText = panel.firstResponder is NSTextView
        let typing = editingText && !m.newFolder.isEmpty
        if m.notice != nil {
            if [36, 76, 53].contains(e.keyCode) { m.cancel() }
            return nil
        }
        if !m.conflicts.isEmpty {   // ⏎ keep both, esc back
            switch e.keyCode {
            case 36, 76: m.resolve(.keepBoth); return nil
            case 53: m.conflicts = []; return nil
            default: return nil
            }
        }
        let mods = e.modifierFlags.intersection(.deviceIndependentFlagsMask)

        if mods.contains(.command) {
            if let c = e.charactersIgnoringModifiers, let n = Int(c), n >= 1 {
                m.selectDest(n - 1); return nil
            }
            if e.charactersIgnoringModifiers == "d" { m.deleteOriginals.toggle(); return nil }
            return e
        }
        switch e.keyCode {
        case 36, 76: m.send(); return nil             // return / enter
        case 53: m.cancel(); return nil               // esc
        case 125: m.move(1); return nil               // down
        case 126: m.move(-1); return nil              // up
        case 124: if typing { return e }; m.open(); return nil   // right
        case 123: if typing { return e }; m.up(); return nil     // left
        default: return e
        }
    }

    /// Centered, a fifth of the way down the screen with the mouse.
    private func placeInitially(_ p: NSPanel) {
        let mouse = NSEvent.mouseLocation
        guard let vf = (NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main)?.visibleFrame else {
            p.center(); return
        }
        top = vf.maxY - vf.height * 0.2
        p.setFrameOrigin(CGPoint(x: vf.midX - p.frame.width / 2, y: top - p.frame.height))
        keepOnScreen(p)
    }

    /// Keeps the top edge fixed and the panel on screen.
    private func keepOnScreen(_ p: NSPanel) {
        var f = p.frame
        f.origin.y = top - f.height
        if let vf = (p.screen ?? NSScreen.main)?.visibleFrame {
            f.origin.x = min(max(f.minX, vf.minX + 8), vf.maxX - f.width - 8)
            f.origin.y = min(max(f.minY, vf.minY + 8), vf.maxY - f.height - 8)
        }
        if f.origin != p.frame.origin { p.setFrameOrigin(f.origin) }
        top = f.maxY
    }

    func close(hideApp: Bool = true) {
        frameObservers.forEach(NotificationCenter.default.removeObserver)
        frameObservers = []
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        keyMonitor = nil
        resignObserver = nil
        let p = panel
        panel = nil
        model = nil
        p?.orderOut(nil)
        p?.close()
        // Give focus back to Finder.
        if hideApp && p != nil && !SettingsWindow.isVisible { NSApp.hide(nil) }
    }
}

final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}
