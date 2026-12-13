import Foundation
import SwiftUI
import Observation
import NimboCore

// Shared contract between W5 (app shell) and W6 (browser + queue).
// Implementations live in: ConnectionSession -> Browser/ConnectionSession.swift (W6),
// ConnectedWorkspaceView -> Browser/ (W6), QueuePanelView/TransferQueueModel -> Queue/ (W6),
// AppServices -> App/AppServices.swift (W5). Only signatures here; do not put logic in this file
// except ProtocolLogStore.

/// Ring buffer (5000 entries) of protocol log lines. Conforms to `ProtocolLogger` so transports can write
/// to it from any thread; the observable `entries` array is published on the main actor.
final class ProtocolLogStore: ProtocolLogger, @unchecked Sendable {
    // @unchecked: `pending` is only touched under `lock`; `entries` only on the main actor.
    static let capacity = 5000
    private let lock = NSLock()
    private var pending: [LogEntry] = []
    private var flushScheduled = false

    @MainActor private(set) var entries: [LogEntry] = []
    @MainActor private(set) var revision = 0   // bump = observers refresh

    nonisolated func log(_ entry: LogEntry) {
        lock.lock()
        pending.append(entry)
        let schedule = !flushScheduled
        flushScheduled = true
        lock.unlock()
        if schedule {
            Task { @MainActor [self] in
                try? await Task.sleep(for: .milliseconds(100))   // coalesce bursts
                self.flush()
            }
        }
    }

    @MainActor private func flush() {
        lock.lock()
        let batch = pending
        pending.removeAll(keepingCapacity: true)
        flushScheduled = false
        lock.unlock()
        entries.append(contentsOf: batch)
        if entries.count > Self.capacity { entries.removeFirst(entries.count - Self.capacity) }
        revision += 1
    }

    @MainActor func clear() {
        entries.removeAll()
        revision += 1
    }
}

// ConnectionSession (@MainActor @Observable final class, W6):
//   enum Status: Equatable { case disconnected, connecting, connected, failed(String) }
//   let site: Site; private(set) var status: Status
//   init(site: Site, services: AppServices); func connect(password: String?) async; func disconnect() async
// ConnectedWorkspaceView: View { let session: ConnectionSession }   (W6; W5 embeds it)
// QueuePanelView: View { let model: TransferQueueModel }            (W6)
// AppServices (@MainActor @Observable final class, W5):
//   let siteStore: SiteStore; let knownHosts: KnownHostsStore; let transferQueue: TransferQueue
//   let logStore: ProtocolLogStore; let hostKeyVerifier: any HostKeyVerifier; var conflictResolver: any ConflictResolver
//   private(set) var sites: [Site]; var transferSettings: TransferSettings
//   func saveSite(_ s: Site) async throws; func deleteSite(_ id: UUID) async throws
//   func connectionConfig(for s: Site, password: String?) async throws -> ConnectionConfig
//   func makeFileSystem(_ c: ConnectionConfig) -> any RemoteFileSystem
