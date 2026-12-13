import SwiftUI
import Observation
import NimboCore

/// Real `HostKeyVerifier`: unknown or changed host keys are shown to the user in a sheet
/// (SHA256 fingerprint, trust always / once / cancel). Requests are served one at a time.
@MainActor @Observable
final class HostKeyPromptCoordinator: HostKeyVerifier {
    struct Request: Identifiable {
        let id = UUID()
        let key: HostKeyInfo
        let known: String?
        var isChanged: Bool { known != nil }
    }

    private(set) var pending: Request?
    @ObservationIgnored private var waiting: [(Request, CheckedContinuation<HostKeyDecision, Never>)] = []
    @ObservationIgnored private var current: CheckedContinuation<HostKeyDecision, Never>?
    private let knownHosts: KnownHostsStore

    init(knownHosts: KnownHostsStore) {
        self.knownHosts = knownHosts
    }

    nonisolated func verify(_ key: HostKeyInfo, known: String?) async -> HostKeyDecision {
        if known == key.fingerprintSHA256 { return .trustOnce }   // already trusted: no prompt
        return await present(Request(key: key, known: known))
    }

    private func present(_ request: Request) async -> HostKeyDecision {
        await withCheckedContinuation { continuation in
            if pending == nil {
                pending = request
                current = continuation
            } else {
                waiting.append((request, continuation))
            }
        }
    }

    func resolve(_ decision: HostKeyDecision) {
        guard let request = pending, let continuation = current else { return }
        if case .trustAndRemember = decision {
            let key = request.key
            let store = knownHosts
            Task { await store.remember(key) }
        }
        pending = nil
        current = nil
        continuation.resume(returning: decision)
        if !waiting.isEmpty {
            let next = waiting.removeFirst()
            pending = next.0
            current = next.1
        }
    }
}

/// Shows the host key sheet from the view it is attached to. `isEnabled` lets a parent hand the sheet
/// over to a presented editor sheet (SwiftUI cannot stack two sheets on the same view).
private struct HostKeyPromptModifier: ViewModifier {
    let coordinator: HostKeyPromptCoordinator
    var isEnabled: Bool

    func body(content: Content) -> some View {
        content.sheet(item: Binding(
            get: { isEnabled ? coordinator.pending : nil },
            set: { if $0 == nil, isEnabled, coordinator.pending != nil { coordinator.resolve(.reject) } }
        )) { request in
            HostKeyPromptView(request: request) { coordinator.resolve($0) }
                .interactiveDismissDisabled(true)   // only the buttons decide; a spurious dismissal must not reject
        }
    }
}

extension View {
    func hostKeyPrompt(_ coordinator: HostKeyPromptCoordinator, isEnabled: Bool = true) -> some View {
        modifier(HostKeyPromptModifier(coordinator: coordinator, isEnabled: isEnabled))
    }
}
