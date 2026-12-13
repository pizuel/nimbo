import SwiftUI
import AppKit
import NimboCore

/// Protocol log: monospaced, newest at the bottom, filter by text / connection, errors only toggle.
struct LogView: View {
    let store: ProtocolLogStore
    @StateObject private var filterBox = Box("")
    @StateObject private var errorsBox = Box(false)

    private static let time: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "line.3.horizontal.decrease").foregroundStyle(.secondary).font(.caption)
                TextField(qs("queue.log.filter", "Filtrar por texto o conexión"), text: $filterBox.value)
                    .textFieldStyle(.plain)
                Toggle(qs("queue.log.errorsOnly", "Solo errores"), isOn: $errorsBox.value)
                    .toggleStyle(.checkbox).controlSize(.small)
                Button { copy() } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.borderless).help(qs("queue.log.copy", "Copiar registro"))
                    .accessibilityLabel(qs("queue.log.copy", "Copiar registro"))
                Button { store.clear() } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless).help(qs("queue.log.clear", "Vaciar registro"))
                    .accessibilityLabel(qs("queue.log.clear", "Vaciar registro"))
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            Divider()
            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                let items = filtered
                if items.isEmpty {
                    ContentUnavailableView(qs("queue.log.empty", "Registro vacío"), systemImage: "text.alignleft")
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 1) {
                                ForEach(items) { entry in
                                    line(entry).id(entry.id)
                                }
                            }
                            .padding(.horizontal, 12).padding(.vertical, 6)
                        }
                        .onChange(of: items.last?.id) { _, id in if let id { proxy.scrollTo(id, anchor: .bottom) } }
                        .onAppear { if let id = items.last?.id { proxy.scrollTo(id, anchor: .bottom) } }
                    }
                }
            }
        }
    }

    private var filtered: [LogEntry] {
        let needle = filterBox.value.trimmingCharacters(in: .whitespaces)
        return store.entries.filter { e in
            if errorsBox.value, e.kind != .error { return false }
            if needle.isEmpty { return true }
            return e.text.localizedCaseInsensitiveContains(needle) || e.connection.localizedCaseInsensitiveContains(needle)
        }
    }

    private func line(_ e: LogEntry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: Self.time.string(from: e.date)).foregroundStyle(.tertiary)
            Text(verbatim: prefix(e.kind)).foregroundStyle(color(e.kind)).frame(width: 14)
            Text(verbatim: e.text).foregroundStyle(e.kind == .error ? Color.red : Color.primary)
                .textSelection(.enabled)
        }
        .font(.system(size: 11, design: .monospaced))
    }

    private func prefix(_ k: LogEntry.Kind) -> String {
        switch k {
        case .command: ">"
        case .reply: "<"
        case .info: "·"
        case .error: "!"
        }
    }

    private func color(_ k: LogEntry.Kind) -> Color {
        switch k {
        case .command: .blue
        case .reply: .green
        case .info: .secondary
        case .error: .red
        }
    }

    private func copy() {
        let text = filtered.map { "\(Self.time.string(from: $0.date)) \(prefix($0.kind)) \($0.text)" }.joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
