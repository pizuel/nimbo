import SwiftUI
import Observation
import NimboCore

/// Implements `ConflictResolver` for the transfer queue: each conflict is shown in a sheet (one at a time) and the
/// engine awaits the user's choice. "Aplicar a todos" is returned as `applyToBatch`.
final class ConflictCoordinator {
    static let shared = ConflictCoordinator()
    let presenter = ConflictPresenter()
}

extension ConflictCoordinator: nonisolated ConflictResolver {
    nonisolated func resolve(_ c: TransferConflict) async -> ConflictDecision {
        await MainActor.run { presenter }.present(c)
    }
}

@MainActor @Observable
final class ConflictPresenter {
    private(set) var current: TransferConflict?
    @ObservationIgnored private var waiting: [(TransferConflict, CheckedContinuation<ConflictDecision, Never>)] = []
    @ObservationIgnored private var active: CheckedContinuation<ConflictDecision, Never>?

    func present(_ c: TransferConflict) async -> ConflictDecision {
        await withCheckedContinuation { cont in
            if current == nil {
                current = c
                active = cont
            } else {
                waiting.append((c, cont))
            }
        }
    }

    func answer(_ decision: ConflictDecision) {
        active?.resume(returning: decision)
        active = nil
        current = nil
        if !waiting.isEmpty {
            let next = waiting.removeFirst()
            current = next.0
            active = next.1
        }
    }

    /// Skips everything pending (e.g. the window is closing).
    func skipAll() {
        answer(ConflictDecision(policy: .skip, applyToBatch: true))
        while current != nil { answer(ConflictDecision(policy: .skip, applyToBatch: true)) }
    }
}

extension View {
    /// Presents the conflict sheet over this view. Attach once, on the workspace.
    func conflictSheet() -> some View { modifier(ConflictSheetModifier(presenter: ConflictCoordinator.shared.presenter)) }
}

private struct ConflictSheetModifier: ViewModifier {
    let presenter: ConflictPresenter
    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding(get: { presenter.current != nil }, set: { _ in })) {
            if let c = presenter.current {
                ConflictSheet(conflict: c, presenter: presenter).id(c.transferID).interactiveDismissDisabled()
            }
        }
    }
}

struct ConflictSheet: View {
    let conflict: TransferConflict
    let presenter: ConflictPresenter
    @StateObject private var applyBox = Box(false)
    private var applyToAll: Bool { applyBox.value }

    private var canResume: Bool {
        guard let incoming = conflict.incomingSize, let existing = conflict.existing.size else { return false }
        return existing < incoming && existing > 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 30))
                    .symbolRenderingMode(.multicolor)
                VStack(alignment: .leading, spacing: 4) {
                    Text(qs("queue.conflict.title", "«\(conflict.destinationName)» ya existe"))
                        .font(.headline)
                    Text(qs("queue.conflict.subtitle", "Elige qué hacer con este fichero."))
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 12) {
                comparison(title: qs("queue.conflict.existing", "Ya existente"),
                           size: conflict.existing.size, date: conflict.existing.modified)
                Image(systemName: "arrow.left.arrow.right").foregroundStyle(.tertiary)
                comparison(title: qs("queue.conflict.incoming", "Nuevo"),
                           size: conflict.incomingSize, date: conflict.incomingModified)
            }

            VStack(spacing: 8) {
                choice(qs("queue.conflict.overwrite", "Reemplazar"), "arrow.triangle.2.circlepath", .overwrite)
                choice(qs("queue.conflict.keepBoth", "Mantener ambos"), "plus.square.on.square", .rename)
                if canResume { choice(qs("queue.conflict.resume", "Reanudar"), "play.circle", .resume) }
                choice(qs("queue.conflict.newer", "Reemplazar si es más reciente"), "clock.arrow.circlepath", .overwriteIfNewer)
                choice(qs("queue.conflict.skip", "Omitir"), "arrow.uturn.forward", .skip)
            }

            Toggle(qs("queue.conflict.applyAll", "Aplicar a todos los conflictos de este lote"), isOn: $applyBox.value)
                .toggleStyle(.checkbox)
        }
        .padding(24)
        .frame(width: 440)
    }

    private func comparison(title: String, size: Int64?, date: Date?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(size.map(BrowserFormat.bytes) ?? "—").font(.body.monospacedDigit())
            Text(BrowserFormat.modified(date)).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func choice(_ title: String, _ symbol: String, _ policy: ConflictPolicy) -> some View {
        Button {
            presenter.answer(ConflictDecision(policy: policy, applyToBatch: applyToAll))
        } label: {
            Label(title, systemImage: symbol)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .controlSize(.large)
        .buttonStyle(.bordered)
    }
}
