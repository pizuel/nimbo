import SwiftUI
import AppKit
import NimboCore

/// One transfer (or folder group) in the queue lists.
struct TransferRowView: View {
    let row: QueueRow
    let model: TransferQueueModel
    @StateObject private var hoverBox = Box(false)

    private var s: TransferSnapshot { row.snapshot }
    private var tint: Color { s.direction == .upload ? .blue : .green }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            icon
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(verbatim: s.displayName).font(.body.weight(.medium)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 8)
                    controls
                        .opacity(hoverBox.value || isFailure ? 1 : 0)
                }
                Text(verbatim: subtitle)
                    .font(.caption).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                if showsProgress {
                    ProgressView(value: row.fraction ?? 0)
                        .progressViewStyle(.linear)
                        .tint(progressTint)
                        .controlSize(.small)
                        .opacity(row.fraction == nil && s.state != .running ? 0.4 : 1)
                }
                Text(verbatim: detail)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(detailColor)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onHover { hoverBox.value = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(s.displayName), \(detail)")
    }

    // MARK: Pieces

    private var icon: some View {
        let symbol = s.isDirectory
            ? (s.direction == .upload ? "folder.badge.plus" : "folder.fill")
            : (s.direction == .upload ? "arrow.up" : "arrow.down")
        return Image(systemName: symbol)
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(tint)
            .frame(width: 28, height: 28)
            .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .accessibilityHidden(true)
    }

    private var isFailure: Bool {
        switch s.state {
        case .failed, .cancelled: true
        default: false
        }
    }

    private var showsProgress: Bool {
        switch s.state {
        case .running, .paused, .preparing, .queued: true
        default: false
        }
    }

    private var progressTint: Color {
        s.state == .paused ? .orange : tint
    }

    private var subtitle: String {
        let local = BrowserFormat.abbreviatedPath(s.localURL.path)
        let remote = "\(s.siteName):\(s.remotePath.string)"
        return s.direction == .upload ? "\(local) → \(remote)" : "\(remote) → \(local)"
    }

    private var detailColor: Color {
        switch s.state {
        case .failed: .red
        case .completed: .green
        case .paused: .orange
        default: .secondary
        }
    }

    private var detail: String {
        let done = BrowserFormat.bytes(s.transferredBytes)
        let total = s.totalBytes.map(BrowserFormat.bytes)
        let retry = s.attempt > 0 ? " · " + qs("queue.attempt", "intento \(s.attempt + 1)") : ""
        switch s.state {
        case .queued: return qs("queue.state.queued", "En cola") + retry
        case .preparing: return qs("queue.state.preparing", "Preparando…") + retry
        case .running:
            var parts = [total.map { qs("queue.progress", "\(done) de \($0)") } ?? done]
            if row.bytesPerSecond > 1 { parts.append(BrowserFormat.bytes(Int64(row.bytesPerSecond)) + "/s") }
            if let eta = row.eta { parts.append(QueueFormat.eta(eta)) }
            return parts.joined(separator: " · ") + retry
        case .paused:
            return qs("queue.state.paused", "En pausa") + (total.map { " · " + qs("queue.progress", "\(done) de \($0)") } ?? "")
        case .completed:
            return qs("queue.state.completed", "Completada") + (total.map { " · \($0)" } ?? "")
        case .failed(let error): return error.errorDescription ?? qs("queue.state.failed", "Error")
        case .cancelled: return qs("queue.state.cancelled", "Cancelada")
        case .skipped: return qs("queue.state.skipped", "Omitida (ya existe)")
        }
    }

    // MARK: Controls

    @ViewBuilder private var controls: some View {
        HStack(spacing: 2) {
            switch s.state {
            case .running, .preparing:
                iconButton("pause.fill", qs("queue.action.pause", "Pausar")) { model.pause(s.id) }
                iconButton("xmark", qs("queue.action.cancel", "Cancelar")) { model.cancel(s.id) }
            case .queued:
                iconButton("xmark", qs("queue.action.cancel", "Cancelar")) { model.cancel(s.id) }
            case .paused:
                iconButton("play.fill", qs("queue.action.resume", "Reanudar")) { model.resume(s.id) }
                iconButton("xmark", qs("queue.action.cancel", "Cancelar")) { model.cancel(s.id) }
            case .failed, .cancelled:
                iconButton("arrow.clockwise", qs("queue.action.retry", "Reintentar")) { model.retry(s.id) }
            case .completed, .skipped:
                if s.direction == .download {
                    iconButton("magnifyingglass", qs("queue.action.reveal", "Mostrar en Finder")) {
                        NSWorkspace.shared.activateFileViewerSelecting([s.localURL])
                    }
                }
            }
        }
    }

    private func iconButton(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).frame(width: 22, height: 22)
        }
        .buttonStyle(.borderless)
        .help(label)
        .accessibilityLabel(label)
    }
}
