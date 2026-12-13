import Foundation
import Observation
import NimboCore

/// Localized strings of the transfer queue UI (table "Queue").
func qs(_ key: StaticString, _ value: String.LocalizationValue) -> String {
    String(localized: key, defaultValue: value, table: "Queue", bundle: .nimboResources)
}

enum QueueTab: String, CaseIterable, Identifiable {
    case queue, completed, failed, log
    var id: String { rawValue }
    var title: String {
        switch self {
        case .queue: qs("queue.tab.queue", "Cola")
        case .completed: qs("queue.tab.completed", "Completadas")
        case .failed: qs("queue.tab.failed", "Fallidas")
        case .log: qs("queue.tab.log", "Registro")
        }
    }
}

/// One row of the queue lists. Folder groups carry their children (shown as a disclosure group).
struct QueueRow: Identifiable {
    var snapshot: TransferSnapshot
    var children: [QueueRow]?
    /// Aggregated speed (groups sum their running children).
    var bytesPerSecond: Double
    var id: UUID { snapshot.id }

    /// Seconds left, when it can be estimated.
    var eta: TimeInterval? {
        guard snapshot.state == .running, bytesPerSecond > 1, let total = snapshot.totalBytes else { return nil }
        let remaining = Double(max(0, total - snapshot.transferredBytes))
        return remaining / bytesPerSecond
    }

    var fraction: Double? {
        guard let total = snapshot.totalBytes, total > 0 else { return nil }
        return min(1, Double(snapshot.transferredBytes) / Double(total))
    }
}

/// Subscribes to `TransferQueue.events()` and derives everything the queue panel needs: tab lists, totals,
/// ETA and completion counters (used to refresh the browsers after transfers finish).
@MainActor @Observable
final class TransferQueueModel {
    private static var instance: TransferQueueModel?

    /// One model per app: both the workspace and W5 (Dock badge, toolbar) obtain it here.
    static func shared(for services: AppServices) -> TransferQueueModel {
        if let instance, instance.services === services { return instance }
        let model = TransferQueueModel(services: services)
        instance = model
        return model
    }

    @ObservationIgnored let services: AppServices
    @ObservationIgnored private let queue: TransferQueue
    var logStore: ProtocolLogStore { services.logStore }

    /// Every snapshot, oldest first.
    private(set) var snapshots: [TransferSnapshot] = []
    private(set) var queueRows: [QueueRow] = []
    private(set) var completedRows: [QueueRow] = []
    private(set) var failedRows: [QueueRow] = []

    // Totals over the live (queue tab) top-level items.
    private(set) var runningCount = 0
    private(set) var waitingCount = 0
    private(set) var pausedCount = 0
    private(set) var totalBytes: Int64 = 0
    private(set) var transferredBytes: Int64 = 0
    private(set) var bytesPerSecond: Double = 0
    private(set) var eta: TimeInterval?
    private(set) var completionCounters: [CompletionKey: Int] = [:]

    struct CompletionKey: Hashable { var siteID: UUID; var direction: TransferDirection }

    @ObservationIgnored private var byID: [UUID: TransferSnapshot] = [:]
    @ObservationIgnored private var flushScheduled = false
    @ObservationIgnored private var eventTask: Task<Void, Never>?

    init(services: AppServices) {
        self.services = services
        self.queue = services.transferQueue
        services.conflictResolver = ConflictCoordinator.shared
        eventTask = Task { [weak self] in
            guard let stream = await self?.queue.events() else { return }
            for await event in stream {
                guard let self else { return }
                self.apply(event)
            }
        }
    }

    deinit { eventTask?.cancel() }

    /// Transfers that are running or waiting (for Dock badge / toolbar).
    var activeCount: Int { runningCount + waitingCount + pausedCount }
    var hasFinished: Bool { !completedRows.isEmpty || !failedRows.isEmpty }
    var overallFraction: Double? { totalBytes > 0 ? min(1, Double(transferredBytes) / Double(totalBytes)) : nil }

    func completionCount(siteID: UUID, direction: TransferDirection) -> Int {
        completionCounters[CompletionKey(siteID: siteID, direction: direction)] ?? 0
    }

    func rows(for tab: QueueTab) -> [QueueRow] {
        switch tab {
        case .queue: queueRows
        case .completed: completedRows
        case .failed: failedRows
        case .log: []
        }
    }

    func count(for tab: QueueTab) -> Int {
        switch tab {
        case .queue: queueRows.count
        case .completed: completedRows.count
        case .failed: failedRows.count
        case .log: 0
        }
    }

    // MARK: Concurrency setting

    var maxConcurrent: Int {
        get { services.transferSettings.maxConcurrent }
        set {
            let clamped = min(8, max(1, newValue))
            services.transferSettings.maxConcurrent = clamped   // AppServices forwards it to the queue
        }
    }

    // MARK: Actions

    func pause(_ id: UUID) { Task { await queue.pause([id]) } }
    func resume(_ id: UUID) { Task { await queue.resume([id]) } }
    func cancel(_ id: UUID) { Task { await queue.cancel([id]) } }
    func retry(_ id: UUID) { Task { await queue.retry([id]) } }
    func pauseAll() { Task { await queue.pauseAll() } }
    func resumeAll() { Task { await queue.resumeAll() } }
    func clearFinished() { Task { await queue.clearFinished() } }
    func retryAllFailed() {
        let ids = failedRows.filter { if case .failed = $0.snapshot.state { true } else { false } }.map(\.id)
        Task { await queue.retry(ids) }
    }
    func cancelAll() {
        let ids = queueRows.map(\.id)
        Task { await queue.cancel(ids) }
    }

    var anyPaused: Bool { pausedCount > 0 }
    var anyRunnable: Bool { runningCount + waitingCount > 0 }

    @discardableResult
    func enqueue(_ requests: [TransferRequest]) async -> UUID {
        await queue.enqueue(requests)
    }

    // MARK: Events

    private func apply(_ event: TransferEvent) {
        switch event {
        case .snapshot(let all):
            byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        case .upserted(let items):
            for s in items {
                if s.state == .completed, !s.isDirectory, byID[s.id]?.state != .completed {
                    completionCounters[CompletionKey(siteID: s.siteID, direction: s.direction), default: 0] += 1
                }
                byID[s.id] = s
            }
        case .removed(let ids):
            for id in ids { byID[id] = nil }
        }
        scheduleFlush()
    }

    /// The engine emits up to 10 Hz per job: coalesce into one UI refresh every ~150 ms.
    private func scheduleFlush() {
        guard !flushScheduled else { return }
        flushScheduled = true
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            self?.flush()
        }
    }

    private enum Bucket { case queue, completed, failed }

    private static func bucket(_ s: TransferState) -> Bucket {
        switch s {
        case .queued, .preparing, .running, .paused: .queue
        case .completed, .skipped: .completed
        case .failed, .cancelled: .failed
        }
    }

    private func flush() {
        flushScheduled = false
        let all = byID.values.sorted { $0.createdAt == $1.createdAt ? $0.id.uuidString < $1.id.uuidString : $0.createdAt < $1.createdAt }
        snapshots = all

        var childrenByParent: [UUID: [TransferSnapshot]] = [:]
        for s in all { if let p = s.parentID, byID[p] != nil { childrenByParent[p, default: []].append(s) } }
        let tops = all.filter { s in s.parentID == nil || byID[s.parentID!] == nil }

        func row(_ s: TransferSnapshot, bucket: Bucket) -> QueueRow {
            let kids = childrenByParent[s.id]
            var speed = s.bytesPerSecond
            var children: [QueueRow]?
            if let kids {
                speed = max(speed, kids.filter { $0.state == .running }.reduce(0) { $0 + $1.bytesPerSecond })
                let shown = kids.filter { Self.bucket($0.state) == bucket }
                children = shown.map { QueueRow(snapshot: $0, children: nil, bytesPerSecond: $0.bytesPerSecond) }
                if children?.isEmpty == true { children = nil }
            }
            return QueueRow(snapshot: s, children: children, bytesPerSecond: speed)
        }

        var q: [QueueRow] = [], c: [QueueRow] = [], f: [QueueRow] = []
        var running = 0, waiting = 0, paused = 0
        var total: Int64 = 0, done: Int64 = 0, speed = 0.0
        for s in tops {
            switch Self.bucket(s.state) {
            case .queue:
                let r = row(s, bucket: .queue)
                q.append(r)
                switch s.state {
                case .running, .preparing: running += 1
                case .paused: paused += 1
                default: waiting += 1
                }
                if let t = s.totalBytes {
                    total = total.addingClamped(t)
                    done = done.addingClamped(min(t, s.transferredBytes))
                }
                speed += r.bytesPerSecond
            case .completed: c.append(row(s, bucket: .completed))
            case .failed: f.append(row(s, bucket: .failed))
            }
        }
        // Newest finished first.
        c.sort { ($0.snapshot.finishedAt ?? .distantPast) > ($1.snapshot.finishedAt ?? .distantPast) }
        f.sort { ($0.snapshot.finishedAt ?? .distantPast) > ($1.snapshot.finishedAt ?? .distantPast) }

        queueRows = q; completedRows = c; failedRows = f
        runningCount = running; waitingCount = waiting; pausedCount = paused
        totalBytes = total; transferredBytes = done; bytesPerSecond = speed
        eta = (speed > 1 && total > done) ? Double(total - done) / speed : nil
    }
}
