import SwiftUI
import NimboCore

/// Bottom panel: tabs Cola / Completadas / Fallidas / Registro, totals and global controls.
struct QueuePanelView: View {
    let model: TransferQueueModel
    @StateObject private var tabBox = Box(QueueTab.queue)

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
        }
        .background(.background)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(qs("queue.panel.label", "Cola de transferencias"))
    }

    private var tab: QueueTab { tabBox.value }

    // MARK: Header

    private var header: some View {
        VStack(spacing: 6) {
            HStack(spacing: 12) {
                Picker("", selection: $tabBox.value) {
                    ForEach(QueueTab.allCases) { t in
                        Text(model.count(for: t) > 0 && t != .log ? "\(t.title) (\(model.count(for: t)))" : t.title).tag(t)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 420)

                Spacer(minLength: 8)
                controls
            }
            if tab == .queue, model.activeCount > 0 { totals }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var controls: some View {
        HStack(spacing: 6) {
            Stepper(value: Binding(get: { model.maxConcurrent }, set: { model.maxConcurrent = $0 }), in: 1...8) {
                Label(qs("queue.concurrency", "Simultáneas: \(model.maxConcurrent)"), systemImage: "arrow.triangle.branch")
                    .font(.caption)
                    .monospacedDigit()
            }
            .controlSize(.small)
            .help(qs("queue.concurrency.help", "Transferencias simultáneas"))

            if model.anyPaused {
                Button { model.resumeAll() } label: { Label(qs("queue.resumeAll", "Reanudar todo"), systemImage: "play.fill") }
            }
            if model.runningCount + model.waitingCount > 0 {
                Button { model.pauseAll() } label: { Label(qs("queue.pauseAll", "Pausar todo"), systemImage: "pause.fill") }
            }
            Button { model.clearFinished() } label: { Label(qs("queue.clear", "Limpiar"), systemImage: "trash") }
                .disabled(!model.hasFinished)
                .help(qs("queue.clear.help", "Limpiar completadas y fallidas"))
        }
        .controlSize(.small)
        .buttonStyle(.bordered)
    }

    private var totals: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(summary).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
            }
            if let f = model.overallFraction {
                ProgressView(value: f).progressViewStyle(.linear).controlSize(.small)
            }
        }
    }

    private var summary: String {
        var parts: [String] = []
        if model.runningCount > 0 { parts.append(qs("queue.summary.active", "\(model.runningCount) activas")) }
        if model.waitingCount > 0 { parts.append(qs("queue.summary.waiting", "\(model.waitingCount) en cola")) }
        if model.pausedCount > 0 { parts.append(qs("queue.summary.paused", "\(model.pausedCount) en pausa")) }
        if model.totalBytes > 0 {
            parts.append("\(BrowserFormat.bytes(model.transferredBytes)) / \(BrowserFormat.bytes(model.totalBytes))")
        }
        if model.bytesPerSecond > 1 { parts.append(BrowserFormat.bytes(Int64(model.bytesPerSecond)) + "/s") }
        if let eta = model.eta { parts.append(QueueFormat.eta(eta)) }
        return parts.joined(separator: " · ")
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        if tab == .log {
            LogView(store: model.logStore)
        } else {
            let rows = model.rows(for: tab)
            if rows.isEmpty {
                emptyState
            } else {
                List(rows, children: \.children) { row in
                    TransferRowView(row: row, model: model)
                        .listRowInsets(EdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10))
                }
                .listStyle(.plain)
                .alternatingRowBackgrounds(.disabled)
            }
        }
    }

    private var emptyState: some View {
        let (title, symbol, text): (String, String, String) = switch tab {
        case .queue: (qs("queue.empty.queue", "Sin transferencias"), "tray", qs("queue.empty.queue.hint", "Arrastra ficheros entre los paneles para empezar."))
        case .completed: (qs("queue.empty.completed", "Nada completado todavía"), "checkmark.circle", "")
        case .failed: (qs("queue.empty.failed", "Sin errores"), "checkmark.seal", "")
        case .log: ("", "", "")
        }
        return ContentUnavailableView(title, systemImage: symbol, description: text.isEmpty ? nil : Text(text))
    }
}

enum QueueFormat {
    static func duration(_ seconds: TimeInterval) -> String {
        let f = DateComponentsFormatter()
        f.unitsStyle = .abbreviated
        f.maximumUnitCount = 2
        f.allowedUnits = seconds >= 3600 ? [.hour, .minute] : (seconds >= 60 ? [.minute, .second] : [.second])
        return f.string(from: max(1, seconds.rounded())) ?? ""
    }

    static func eta(_ seconds: TimeInterval) -> String {
        qs("queue.eta", "quedan \(duration(seconds))")
    }
}
