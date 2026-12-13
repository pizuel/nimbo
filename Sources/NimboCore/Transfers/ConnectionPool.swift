import Foundation

/// Pool of transfer connections keyed by `ConnectionConfig.poolKey`.
/// Up to `maxPerKey` connections per key; when the limit is reached `lease` waits in FIFO order.
/// Idle connections are closed after `idleTimeout`.
actor ConnectionPool {
    struct Lease: Sendable {
        let key: String
        let connection: any RemoteFileSystem
    }

    private enum Grant: Sendable {
        case connection(any RemoteFileSystem)
        case createSlot          // a slot was reserved for the waiter, it must create its own connection
    }

    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Grant, any Error>
    }

    private struct Idle {
        let connection: any RemoteFileSystem
        let since: ContinuousClock.Instant
    }

    private final class Bucket {
        var idle: [Idle] = []
        var total = 0            // idle + leased + being created
        var waiters: [Waiter] = []
    }

    private var maxPerKey: Int
    private let idleTimeout: Duration
    private let make: @Sendable (ConnectionConfig) -> any RemoteFileSystem
    private var buckets: [String: Bucket] = [:]
    private var sweepTask: Task<Void, Never>?

    init(maxPerKey: Int, idleTimeout: Duration = .seconds(60),
         make: @escaping @Sendable (ConnectionConfig) -> any RemoteFileSystem) {
        self.maxPerKey = max(1, maxPerKey)
        self.idleTimeout = idleTimeout
        self.make = make
    }

    func setMaxPerKey(_ n: Int) {
        maxPerKey = max(1, n)
        for bucket in buckets.values {
            while bucket.total < maxPerKey, !bucket.waiters.isEmpty {
                let w = bucket.waiters.removeFirst()
                bucket.total += 1
                w.continuation.resume(returning: .createSlot)
            }
        }
    }

    private func bucket(_ key: String) -> Bucket {
        if let b = buckets[key] { return b }
        let b = Bucket()
        buckets[key] = b
        return b
    }

    // MARK: Lease / release

    func lease(_ config: ConnectionConfig) async throws -> Lease {
        let key = config.poolKey
        let bucket = bucket(key)
        if Task.isCancelled { throw RemoteError.cancelled }
        while let idle = bucket.idle.popLast() {
            if await idle.connection.isConnected { return Lease(key: key, connection: idle.connection) }
            bucket.total -= 1                      // died while idle
            await idle.connection.disconnect()
        }
        if bucket.total < maxPerKey {
            bucket.total += 1
            return try await create(config, bucket)
        }
        switch try await wait(in: bucket) {
        case .connection(let c): return Lease(key: key, connection: c)
        case .createSlot: return try await create(config, bucket)
        }
    }

    /// `total` must already include the slot being used.
    private func create(_ config: ConnectionConfig, _ bucket: Bucket) async throws -> Lease {
        let fs = make(config)
        do {
            try await fs.connect()
        } catch {
            freeSlot(bucket)
            await fs.disconnect()
            throw error
        }
        return Lease(key: config.poolKey, connection: fs)
    }

    private func wait(in bucket: Bucket) async throws -> Grant {
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Grant, any Error>) in
                if Task.isCancelled {
                    cont.resume(throwing: RemoteError.cancelled)
                } else {
                    bucket.waiters.append(Waiter(id: id, continuation: cont))
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    private func cancelWaiter(_ id: UUID) {
        for bucket in buckets.values {
            if let i = bucket.waiters.firstIndex(where: { $0.id == id }) {
                let w = bucket.waiters.remove(at: i)
                w.continuation.resume(throwing: RemoteError.cancelled)
                return
            }
        }
    }

    /// Gives a slot back; if somebody is waiting, they get it to create a new connection.
    private func freeSlot(_ bucket: Bucket) {
        if !bucket.waiters.isEmpty {
            let w = bucket.waiters.removeFirst()
            w.continuation.resume(returning: .createSlot)
        } else {
            bucket.total -= 1
        }
    }

    func release(_ lease: Lease, healthy: Bool) async {
        let bucket = bucket(lease.key)
        if healthy {
            if !bucket.waiters.isEmpty {
                let w = bucket.waiters.removeFirst()
                w.continuation.resume(returning: .connection(lease.connection))
            } else {
                bucket.idle.append(Idle(connection: lease.connection, since: .now))
                scheduleSweep()
            }
        } else {
            freeSlot(bucket)
            await lease.connection.disconnect()
        }
    }

    // MARK: Idle handling

    private func scheduleSweep() {
        guard sweepTask == nil else { return }
        let timeout = idleTimeout
        sweepTask = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            await self?.sweepTick()
        }
    }

    private func sweepTick() async {
        sweepTask = nil
        await sweep(now: .now)
        if buckets.values.contains(where: { !$0.idle.isEmpty }) { scheduleSweep() }
    }

    /// Closes idle connections that have been idle for at least `idleTimeout` at `now`.
    func sweep(now: ContinuousClock.Instant) async {
        var victims: [any RemoteFileSystem] = []
        for bucket in buckets.values {
            let (stale, fresh) = bucket.idle.reduce(into: ([Idle](), [Idle]())) { acc, item in
                if now - item.since >= idleTimeout { acc.0.append(item) } else { acc.1.append(item) }
            }
            bucket.idle = fresh
            bucket.total -= stale.count
            victims += stale.map(\.connection)
        }
        for v in victims { await v.disconnect() }
    }

    func closeAll() async {
        sweepTask?.cancel()
        sweepTask = nil
        var victims: [any RemoteFileSystem] = []
        for bucket in buckets.values {
            victims += bucket.idle.map(\.connection)
            bucket.total -= bucket.idle.count
            bucket.idle.removeAll()
        }
        for v in victims { await v.disconnect() }
    }

    // MARK: Introspection (tests)

    func stats(for key: String) -> (idle: Int, total: Int, waiters: Int) {
        guard let b = buckets[key] else { return (0, 0, 0) }
        return (b.idle.count, b.total, b.waiters.count)
    }
}
