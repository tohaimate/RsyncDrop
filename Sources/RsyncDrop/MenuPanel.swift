import SwiftUI

/// Menu bar panel content. A panel, not an NSMenu, so progress can update live.
struct MenuContent: View {
    @EnvironmentObject var t: TransferManager
    let close: () -> Void
    let onSize: (CGSize) -> Void
    @State private var queueOpen = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if let job = t.current {
                    progressCard(job)
                } else if let last = t.lastResult {
                    lastResultRow(last)
                } else {
                    Text("No transfers")
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 2)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            Divider().padding(.horizontal, 8)

            VStack(spacing: 0) {
                MenuRow("Send Finder Selection", icon: "arrow.up.doc", close: close) {
                    Coordinator.sendFinderSelection(requireFinderFront: false)
                }
                MenuRow("Choose Items to Send…", icon: "folder", close: close) { Coordinator.chooseItems() }
                Divider().padding(.vertical, 4).padding(.horizontal, 2)
                MenuRow("Check for Updates…", icon: "arrow.triangle.2.circlepath", close: close) { Updater.check(manual: true) }
                MenuRow("Settings…", icon: "gearshape", close: close) { SettingsWindow.show() }
                MenuRow("Quit RsyncDrop", icon: "power", close: close) { NSApp.terminate(nil) }
            }
            .padding(6)
        }
        .frame(width: 320)
        .fixedSize(horizontal: false, vertical: true)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.1)))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .background(GeometryReader { g in
            Color.clear
                .onAppear { onSize(g.size) }
                .onChange(of: g.size) { _, s in onSize(s) }
        })
    }

    private func progressCard(_ job: TransferManager.Job) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(job.itemsDescription)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button { t.cancelCurrent() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Cancel transfer (partial copy is removed from the NAS)")
            }
            Text("→ " + job.label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.head)

            if let p = t.percent, t.detail.isEmpty {
                ProgressView(value: Double(p), total: 100)
            } else {
                ProgressView().progressViewStyle(.linear)
            }

            HStack {
                if !t.detail.isEmpty {
                    Text(t.detail)
                } else {
                    Text([t.percent.map { "\($0)%" }, t.transferred.isEmpty ? nil : t.transferred]
                        .compactMap { $0 }.joined(separator: " · "))
                    Spacer()
                    Text([t.speed, t.eta].filter { !$0.isEmpty }.joined(separator: " · "))
                }
            }
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(.secondary)

            if !t.currentFile.isEmpty {
                Text(t.currentFile)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            if !t.queued.isEmpty {
                queueSection.padding(.top, 4)
            }
        }
    }

    private var queueSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Button {
                    queueOpen.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .rotationEffect(.degrees(queueOpen ? 90 : 0))
                        Text("\(t.queued.count) queued")
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Spacer()
                Button("Clear") { t.clearQueue() }
                    .buttonStyle(.link)
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            if queueOpen {
                ForEach(t.queued) { job in
                    HStack(spacing: 8) {
                        Image(systemName: job.deleteOriginals ? "arrow.right.doc.on.clipboard" : "doc.on.doc")
                            .foregroundStyle(.secondary)
                            .frame(width: 16)
                            .help(job.deleteOriginals ? "Move" : "Copy")
                        VStack(alignment: .leading, spacing: 1) {
                            Text(job.itemsDescription)
                                .font(.callout)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text("→ " + job.label)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                        Spacer()
                        Button { t.removeQueued(job.id) } label: {
                            Image(systemName: "xmark").font(.caption).foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Remove from queue")
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private func lastResultRow(_ text: String) -> some View {
        let failed = text.hasPrefix("Failed") || text.hasPrefix("Sent ")
        let cancelled = text.hasPrefix("Cancelled")
        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: failed ? "exclamationmark.triangle.fill" : cancelled ? "xmark.circle" : "checkmark.circle.fill")
                .foregroundStyle(failed ? Color.yellow : cancelled ? Color.secondary : Color.green)
            Text(text)
                .font(.callout)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Menu-item-style button.
struct MenuRow: View {
    let title: String
    let icon: String
    let close: () -> Void
    let action: () -> Void
    @State private var hover = false

    init(_ title: String, icon: String, close: @escaping () -> Void, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.close = close
        self.action = action
    }

    var body: some View {
        Button {
            close()
            action()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: icon).frame(width: 16)
                Text(title)
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .foregroundStyle(hover ? Color.white : Color.primary)
            .background(RoundedRectangle(cornerRadius: 6).fill(hover ? Color.accentColor : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}
