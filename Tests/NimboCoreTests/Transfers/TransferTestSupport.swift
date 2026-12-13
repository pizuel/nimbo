import Foundation
import Synchronization
import Testing
@testable import NimboCore

final class RecordingLogger: ProtocolLogger {
    private let lines = Mutex<[String]>([])
    func log(_ entry: LogEntry) { lines.withLock { $0.append(entry.text) } }
    var commands: [String] { lines.withLock { $0 } }
}

final class StubResolver: ConflictResolver {
    private let state = Mutex<(decisions: [ConflictDecision], calls: Int)>(([], 0))
    let fallback: ConflictDecision
    init(_ decisions: [ConflictDecision] = [], fallback: ConflictDecision = ConflictDecision(policy: .skip)) {
        state.withLock { $0.decisions = decisions }
        self.fallback = fallback
    }
    var calls: Int { state.withLock { $0.calls } }
    func resolve(_ c: TransferConflict) async -> ConflictDecision {
        state.withLock { s in
            s.calls += 1
            return s.decisions.isEmpty ? fallback : s.decisions.removeFirst()
        }
    }
}

/// Counts connections created and the maximum alive at once.
final class ConnectionCounter: Sendable {
    let created = Atomic<Int>(0)
}

struct Harness {
    let server: MockServer
    let logger = RecordingLogger()
    let counter = ConnectionCounter()
    let queue: TransferQueue
    let observer: QueueObserver
    let tmp: URL
    let config = ConnectionConfig(kind: .sftp, host: "mock", username: "demo")

    init(settings: TransferSettings = Harness.fastSettings(), resolver: any ConflictResolver = StubResolver(),
         server: MockServer = MockServer(seeded: false)) async throws {
        self.server = server
        let logger = self.logger, counter = self.counter
        let q = TransferQueue(settings: settings, resolver: resolver) { config in
            counter.created.add(1, ordering: .relaxed)
            return MockRemoteFileSystem(config: config, logger: logger, server: server)
        }
        queue = q
        let obs = QueueObserver()
        await obs.start(await q.events())
        await obs.awaitFirst()
        observer = obs
        tmp = FileManager.default.temporaryDirectory.appending(path: "nimbo-q-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    static func fastSettings() -> TransferSettings {
        var s = TransferSettings()
        s.retryBaseDelay = .milliseconds(5)
        return s
    }

    func cleanup() { try? FileManager.default.removeItem(at: tmp) }

    func request(_ dir: TransferDirection, local: URL, remote: String, folder: Bool = false) -> TransferRequest {
        TransferRequest(siteID: UUID(), siteName: "mock", config: config, direction: dir,
                        localURL: local, remotePath: RemotePath(remote), isDirectory: folder)
    }

    func write(_ name: String, _ data: Data) throws -> URL {
        let url = tmp.appending(path: name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    static func payload(_ n: Int, seed: Int = 7) -> Data {
        Data((0..<n).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ seed &+ ($0 >> 8)) })
    }
}

/// Keeps the latest snapshot of every job from the event stream and lets tests await conditions.
actor QueueObserver {
    private(set) var snapshots: [UUID: TransferSnapshot] = [:]
    private(set) var history: [[TransferSnapshot]] = []
    private(set) var firstWasSnapshot = false
    private(set) var removed: [UUID] = []
    private var waiters: [(UUID, @Sendable ([UUID: TransferSnapshot]) -> Bool, CheckedContinuation<Bool, Never>)] = []
    private var task: Task<Void, Never>?
    private var seenFirst = false

    init() {}

    func start(_ stream: AsyncStream<TransferEvent>) {
        task = Task { [weak self] in
            for await e in stream { await self?.apply(e) }
        }
    }

    func awaitFirst() async {
        while !seenFirst { await Task.yield() }
    }

    deinit { task?.cancel() }

    private func apply(_ e: TransferEvent) {
        switch e {
        case .snapshot(let all):
            if !seenFirst { firstWasSnapshot = true }
            snapshots = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
        case .upserted(let list):
            for s in list { snapshots[s.id] = s }
            history.append(list)
        case .removed(let ids):
            for id in ids { snapshots[id] = nil }
            removed += ids
        }
        seenFirst = true
        var remaining: [(UUID, @Sendable ([UUID: TransferSnapshot]) -> Bool, CheckedContinuation<Bool, Never>)] = []
        for w in waiters {
            if w.1(snapshots) { w.2.resume(returning: true) } else { remaining.append(w) }
        }
        waiters = remaining
    }

    private func register(_ id: UUID, _ pred: @escaping @Sendable ([UUID: TransferSnapshot]) -> Bool,
                          _ cont: CheckedContinuation<Bool, Never>) {
        if pred(snapshots) { cont.resume(returning: true) } else { waiters.append((id, pred, cont)) }
    }

    private func expire(_ id: UUID) {
        if let i = waiters.firstIndex(where: { $0.0 == id }) {
            waiters.remove(at: i).2.resume(returning: false)
        }
    }

    /// Returns false on timeout.
    @discardableResult
    func waitUntil(timeout: Duration = .seconds(15), _ pred: @escaping @Sendable ([UUID: TransferSnapshot]) -> Bool) async -> Bool {
        let id = UUID()
        let timer = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            await self?.expire(id)
        }
        let ok = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            register(id, pred, cont)
        }
        timer.cancel()
        return ok
    }

    func state(_ id: UUID) -> TransferState? { snapshots[id]?.state }
    func snapshot(_ id: UUID) -> TransferSnapshot? { snapshots[id] }
    func files(batch: UUID) -> [TransferSnapshot] {
        snapshots.values.filter { $0.batchID == batch && !$0.isDirectory }.sorted { $0.createdAt < $1.createdAt }
    }
    func all(batch: UUID) -> [TransferSnapshot] { snapshots.values.filter { $0.batchID == batch } }
}

/// Waits until every job of the batch is terminal; fails the test on timeout.
func waitBatchDone(_ h: Harness, _ batch: UUID, count: Int? = nil, sourceLocation: SourceLocation = #_sourceLocation) async {
    let ok = await h.observer.waitUntil { snaps in
        let b = snaps.values.filter { $0.batchID == batch }
        return !b.isEmpty && (count == nil || b.count >= count!) && b.allSatisfy { $0.state.isTerminal }
    }
    #expect(ok, "timed out waiting for batch", sourceLocation: sourceLocation)
}

func waitState(_ h: Harness, _ id: UUID, _ state: TransferState, sourceLocation: SourceLocation = #_sourceLocation) async {
    let ok = await h.observer.waitUntil { $0[id]?.state == state }
    #expect(ok, "timed out waiting for \(state)", sourceLocation: sourceLocation)
}
