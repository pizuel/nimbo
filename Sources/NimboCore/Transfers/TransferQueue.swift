import Foundation

/// Transfer queue engine: scheduler, connection pool, folder expansion, conflict handling,
/// partial files, pause/resume/cancel/retry and throttled progress events.
public actor TransferQueue {
    private enum Completion { case completed, skipped }

    private struct ChildSpec: Sendable {
        var local: URL
        var remote: RemotePath
        var size: Int64?
        var modified: Date?
    }

    private static let speedAlpha = 0.3
    private static let tickInterval: Duration = .milliseconds(100)
    private static let ticksPerSpeedSample = 5          // 500 ms

    private var settings: TransferSettings
    private let resolver: any ConflictResolver
    private let pool: ConnectionPool

    private var jobs: [UUID: Job] = [:]
    private var seqCounter = 0
    private var continuations: [UUID: AsyncStream<TransferEvent>.Continuation] = [:]

    private var pending: [UUID] = []
    private var pendingHead = 0
    private var delayed: Set<UUID> = []
    private var wakeTask: Task<Void, Never>?
    private var wakeAt: ContinuousClock.Instant?
    private var activeCount = 0
    private var activeProgress: Set<UUID> = []
    private var ticker: Task<Void, Never>?
    private var tickCount = 0

    private var batchPolicy: [UUID: ConflictPolicy] = [:]
    private var asking = false
    private var askWaiters: [CheckedContinuation<Void, Never>] = []

    public init(settings: TransferSettings, resolver: any ConflictResolver,
                makeConnection: @escaping @Sendable (ConnectionConfig) -> any RemoteFileSystem) {
        self.settings = settings
        self.resolver = resolver
        self.pool = ConnectionPool(maxPerKey: settings.maxConcurrent, make: makeConnection)
    }

    // MARK: - Public API

    /// First element is `.snapshot(all)`; progress updates are throttled to <= 10 Hz.
    public func events() -> AsyncStream<TransferEvent> {
        let (stream, continuation) = AsyncStream<TransferEvent>.makeStream(bufferingPolicy: .unbounded)
        let id = UUID()
        continuations[id] = continuation
        continuation.yield(.snapshot(allSnapshots()))
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeContinuation(id) }
        }
        return stream
    }

    private func removeContinuation(_ id: UUID) { continuations[id] = nil }

    /// Queues the requests as one batch. Folder requests become a group that is expanded asynchronously.
    /// For files `localURL`/`remotePath` are the full source and destination paths; for folders they are
    /// the source folder and the destination folder itself (not its parent).
    @discardableResult
    public func enqueue(_ requests: [TransferRequest]) async -> UUID {
        let batchID = UUID()
        var created: [UUID] = []
        var expansions: [UUID] = []
        for r in requests {
            let name = r.direction == .upload ? r.localURL.lastPathComponent : r.remotePath.name
            var snap = TransferSnapshot(
                batchID: batchID, siteID: r.siteID, siteName: r.siteName, direction: r.direction,
                localURL: r.localURL, remotePath: r.remotePath, displayName: name, isDirectory: r.isDirectory)
            if r.isDirectory {
                snap.state = .preparing
            } else if r.direction == .upload,
                      let size = (try? FileManager.default.attributesOfItem(atPath: r.localURL.path))?[.size] as? NSNumber {
                snap.totalBytes = size.int64Value
            }
            seqCounter += 1
            var job = Job(snap: snap, config: r.config, seq: seqCounter)
            job.expanding = r.isDirectory
            jobs[snap.id] = job
            created.append(snap.id)
            if r.isDirectory { expansions.append(snap.id) } else { pending.append(snap.id) }
        }
        publish(created)
        for g in expansions { startExpansion(g) }
        schedule()
        return batchID
    }

    public func pause(_ ids: [UUID]) { ids.forEach(pauseJob) }
    public func resume(_ ids: [UUID]) { ids.forEach(resumeJob); schedule() }
    public func cancel(_ ids: [UUID]) { ids.forEach(cancelJob) }
    public func retry(_ ids: [UUID]) { ids.forEach(retryJob); schedule() }

    public func pauseAll() {
        for (id, j) in jobs {
            if j.isGroup {
                if j.expanding { jobs[id]?.groupPaused = true }
            } else {
                pauseJob(id)
            }
        }
    }

    public func resumeAll() {
        for (id, j) in jobs {
            if j.isGroup {
                if j.expanding { jobs[id]?.groupPaused = false }
            } else {
                resumeJob(id)
            }
        }
        schedule()
    }

    /// Removes every finished entry (completed, failed, cancelled, skipped) together with its group children.
    public func clearFinished() {
        var remove: [UUID] = []
        for (id, j) in jobs where j.snap.parentID == nil && j.snap.state.isTerminal {
            remove.append(id)
            remove += j.children
        }
        guard !remove.isEmpty else { return }
        for id in remove { jobs[id] = nil; delayed.remove(id) }
        let live = Set(jobs.values.map(\.snap.batchID))
        batchPolicy = batchPolicy.filter { live.contains($0.key) }
        emit(.removed(remove))
    }

    public func updateSettings(_ s: TransferSettings) {
        settings = s
        let limit = s.maxConcurrent
        Task { await self.pool.setMaxPerKey(limit) }
        schedule()
    }

    // MARK: - Events

    private func emit(_ event: TransferEvent) {
        for c in continuations.values { c.yield(event) }
    }

    private func allSnapshots() -> [TransferSnapshot] {
        jobs.values.sorted { $0.seq < $1.seq }.map(\.snap)
    }

    private func publish(_ ids: some Sequence<UUID>) {
        var seen = Set<UUID>()
        var list: [Job] = []
        for id in ids where seen.insert(id).inserted {
            if let j = jobs[id] { list.append(j) }
        }
        guard !list.isEmpty else { return }
        emit(.upserted(list.sorted { $0.seq < $1.seq }.map(\.snap)))
    }

    /// Mutates a job, keeps the parent group's aggregate in sync, and optionally publishes job + parent.
    @discardableResult
    private func mutate(_ id: UUID, emit doEmit: Bool = true, _ body: (inout Job) -> Void) -> Bool {
        guard var job = jobs[id] else { return false }
        let before = job.snap
        body(&job)
        jobs[id] = job
        let changed = before != job.snap
        if changed, let pid = job.snap.parentID, var parent = jobs[pid] {
            parent.agg.apply(old: before, new: job.snap)
            jobs[pid] = parent
            refreshGroup(pid)
        }
        if doEmit, changed {
            if let pid = job.snap.parentID { publish([id, pid]) } else { publish([id]) }
        }
        return changed
    }

    // MARK: - Groups

    private func refreshGroup(_ pid: UUID) {
        guard var g = jobs[pid] else { return }
        var s = g.snap
        s.transferredBytes = g.agg.transferred
        s.totalBytes = g.children.isEmpty ? nil : g.agg.total
        s.bytesPerSecond = max(0, g.agg.speed)
        s.state = groupState(g)
        s.finishedAt = s.state.isTerminal ? (s.finishedAt ?? Date()) : nil
        if s.state.isTerminal { s.bytesPerSecond = 0 }
        g.snap = s
        jobs[pid] = g
    }

    private func groupState(_ g: Job) -> TransferState {
        if let r = g.expansionResult, g.children.isEmpty { return r }
        if g.expanding { return .preparing }
        if g.children.isEmpty { return .completed }
        let a = g.agg
        let finished = a.completed + a.failed + a.cancelled + a.skipped
        if a.active > 0 { return .running }
        if a.queued > 0 { return finished > 0 ? .running : .queued }
        if a.paused > 0 { return .paused }
        if a.failed > 0 {
            for cid in g.children {
                if case .failed(let e)? = jobs[cid]?.snap.state { return .failed(e) }
            }
            return .failed(.cancelled)
        }
        if a.cancelled > 0 { return .cancelled }
        if a.completed > 0 { return .completed }
        return .skipped
    }

    private func startExpansion(_ gid: UUID) {
        let task = Task { await self.runExpansion(gid) }
        jobs[gid]?.task = task
    }

    private func runExpansion(_ gid: UUID) async {
        var attempt = 0
        while true {
            do {
                let specs = try await expandOnce(gid)
                addChildren(gid, specs)
                return
            } catch {
                let e = remoteError(from: error)
                if Task.isCancelled || e == .cancelled { finishExpansion(gid, .cancelled); return }
                if RetryPolicy.shouldRetry(e, attempt: attempt, maxRetries: settings.maxRetries) {
                    do { try await Task.sleep(for: RetryPolicy.delay(base: settings.retryBaseDelay, attempt: attempt)) }
                    catch { finishExpansion(gid, .cancelled); return }
                    attempt += 1
                    continue
                }
                finishExpansion(gid, .failed(e))
                return
            }
        }
    }

    private func finishExpansion(_ gid: UUID, _ result: TransferState) {
        guard var g = jobs[gid] else { return }
        g.expanding = false
        g.expansionResult = result
        g.task = nil
        jobs[gid] = g
        refreshGroup(gid)
        publish([gid])
    }

    private func expandOnce(_ gid: UUID) async throws -> [ChildSpec] {
        guard let g = jobs[gid] else { throw RemoteError.cancelled }
        let root = g.snap
        let uploadTree = root.direction == .upload ? try await DirectoryExpander.scanLocal(root.localURL) : nil
        let lease = try await pool.lease(g.config)
        do {
            let specs: [ChildSpec]
            switch root.direction {
            case .upload:
                let tree = uploadTree ?? DirectoryExpander.Tree()
                try await Self.ensureRemoteDirectory(lease.connection, root.remotePath)
                for d in tree.directories {
                    try Task.checkCancellation()
                    try await Self.ensureRemoteDirectory(lease.connection, DirectoryExpander.join(root.remotePath, d))
                }
                specs = tree.files.map {
                    ChildSpec(local: DirectoryExpander.join(root.localURL, $0.relativePath),
                              remote: DirectoryExpander.join(root.remotePath, $0.relativePath),
                              size: $0.size, modified: $0.modified)
                }
            case .download:
                let tree = try await DirectoryExpander.scanRemote(root.remotePath, using: lease.connection)
                try Self.ensureLocalDirectory(root.localURL)
                for d in tree.directories {
                    try Task.checkCancellation()
                    try Self.ensureLocalDirectory(DirectoryExpander.join(root.localURL, d))
                }
                specs = tree.files.map {
                    ChildSpec(local: DirectoryExpander.join(root.localURL, $0.relativePath),
                              remote: DirectoryExpander.join(root.remotePath, $0.relativePath),
                              size: $0.size, modified: $0.modified)
                }
            }
            await pool.release(lease, healthy: true)
            return specs
        } catch {
            await pool.release(lease, healthy: RetryPolicy.connectionSurvives(remoteError(from: error)))
            throw error
        }
    }

    private static func ensureRemoteDirectory(_ fs: any RemoteFileSystem, _ path: RemotePath) async throws {
        if let st = try await fs.stat(path) {
            if st.kind == .directory { return }
            throw RemoteError.alreadyExists(path.string)
        }
        do { try await fs.createDirectory(path) }
        catch RemoteError.alreadyExists { }
    }

    private static func ensureLocalDirectory(_ url: URL) throws {
        let existed = FileManager.default.fileExists(atPath: url.path)
        do { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        catch { throw RemoteError.localIO(error.localizedDescription) }
        if !existed { Quarantine.mark(url) }
    }

    private func addChildren(_ gid: UUID, _ specs: [ChildSpec]) {
        guard var g = jobs[gid] else { return }
        var ids: [UUID] = [gid]
        let paused = g.groupPaused
        for spec in specs {
            let name = g.snap.direction == .upload ? spec.local.lastPathComponent : spec.remote.name
            var snap = TransferSnapshot(
                batchID: g.snap.batchID, parentID: gid, siteID: g.snap.siteID, siteName: g.snap.siteName,
                direction: g.snap.direction, localURL: spec.local, remotePath: spec.remote, displayName: name,
                isDirectory: false, totalBytes: spec.size, state: paused ? .paused : .queued)
            snap.createdAt = Date()
            seqCounter += 1
            jobs[snap.id] = Job(snap: snap, config: g.config, seq: seqCounter)
            g.children.append(snap.id)
            g.agg.add(snap)
            ids.append(snap.id)
            if !paused { pending.append(snap.id) }
        }
        g.expanding = false
        g.task = nil
        jobs[gid] = g
        refreshGroup(gid)
        publish(ids)
        schedule()
    }

    // MARK: - Scheduling

    private func schedule() {
        while activeCount < settings.maxConcurrent, let id = nextStartable() { start(id) }
    }

    private func nextStartable() -> UUID? {
        let now = ContinuousClock.now
        defer {
            if pendingHead > 1024, pendingHead * 2 > pending.count {
                pending.removeFirst(pendingHead)
                pendingHead = 0
            }
        }
        while pendingHead < pending.count {
            let id = pending[pendingHead]
            pendingHead += 1
            guard let j = jobs[id], j.snap.state == .queued, !j.isGroup else { continue }
            if let nb = j.notBefore, nb > now {
                delayed.insert(id)
                armWake(nb)
                continue
            }
            return id
        }
        return nil
    }

    private func armWake(_ at: ContinuousClock.Instant) {
        if wakeTask != nil, let w = wakeAt, w <= at { return }
        wakeTask?.cancel()
        wakeAt = at
        wakeTask = Task { [weak self] in
            do { try await Task.sleep(until: at, clock: .continuous) } catch { return }
            await self?.wake()
        }
    }

    private func wake() {
        wakeTask = nil
        wakeAt = nil
        let now = ContinuousClock.now
        var earliest: ContinuousClock.Instant?
        for id in delayed {
            guard let j = jobs[id], j.snap.state == .queued else { delayed.remove(id); continue }
            if let nb = j.notBefore, nb > now {
                earliest = earliest.map { min($0, nb) } ?? nb
            } else {
                delayed.remove(id)
                pending.append(id)
            }
        }
        if let earliest { armWake(earliest) }
        schedule()
    }

    private func start(_ id: UUID) {
        mutate(id) {
            $0.snap.state = .preparing
            $0.snap.bytesPerSecond = 0
            $0.snap.finishedAt = nil
            $0.intent = .none
            $0.requeueAfterStop = false
            $0.notBefore = nil
        }
        activeCount += 1
        let task = Task { await self.runFile(id) }
        jobs[id]?.task = task
    }

    // MARK: - Ticker (progress throttling and speed)

    private func ensureTicker() {
        guard ticker == nil else { return }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: TransferQueue.tickInterval)
                guard let self else { return }
                if await !self.tick() { return }
            }
        }
    }

    private func tick() -> Bool {
        guard !activeProgress.isEmpty else {
            ticker = nil
            return false
        }
        tickCount += 1
        let sample = tickCount % Self.ticksPerSpeedSample == 0
        let now = ContinuousClock.now
        var touched: [UUID] = []
        for id in activeProgress {
            guard let box = jobs[id]?.progress else { continue }
            let pos = box.value
            let changed = mutate(id, emit: false) { j in
                j.snap.transferredBytes = pos
                if sample {
                    let c = (now - j.sampleTime).components
                    let dt = Double(c.seconds) + Double(c.attoseconds) / 1e18
                    if dt > 0 {
                        let instant = Double(pos - j.sampleBase) / dt
                        j.snap.bytesPerSecond = Self.speedAlpha * instant + (1 - Self.speedAlpha) * j.snap.bytesPerSecond
                    }
                    j.sampleBase = pos
                    j.sampleTime = now
                }
            }
            if changed {
                touched.append(id)
                if let pid = jobs[id]?.snap.parentID { touched.append(pid) }
            }
        }
        publish(touched)
        return true
    }

    private func flushProgress(_ id: UUID) {
        if let box = jobs[id]?.progress {
            let pos = box.value
            mutate(id, emit: false) { $0.snap.transferredBytes = max($0.snap.transferredBytes, pos) }
        }
    }

    // MARK: - User actions

    private func pauseJob(_ id: UUID) {
        guard let j = jobs[id] else { return }
        if j.isGroup {
            jobs[id]?.groupPaused = true
            for cid in j.children { pauseJob(cid) }
            return
        }
        switch j.snap.state {
        case .queued:
            mutate(id) { $0.snap.state = .paused; $0.snap.bytesPerSecond = 0 }
        case .preparing, .running:
            guard j.intent != .cancel else { return }
            jobs[id]?.intent = .pause
            jobs[id]?.requeueAfterStop = false
            j.task?.cancel()
        default: break
        }
    }

    private func resumeJob(_ id: UUID) {
        guard let j = jobs[id] else { return }
        if j.isGroup {
            jobs[id]?.groupPaused = false
            for cid in j.children { resumeJob(cid) }
            return
        }
        switch j.snap.state {
        case .paused:
            mutate(id) { $0.snap.state = .queued; $0.notBefore = nil }
            pending.append(id)
        case .preparing, .running:
            if j.intent == .pause { jobs[id]?.requeueAfterStop = true }
        default: break
        }
    }

    private func cancelJob(_ id: UUID) {
        guard let j = jobs[id] else { return }
        if j.isGroup {
            if j.expanding {
                j.task?.cancel()
                jobs[id]?.groupPaused = false
            }
            for cid in j.children { cancelJob(cid) }
            return
        }
        switch j.snap.state {
        case .queued, .paused:
            cleanupLocal(j)
            if j.snap.direction == .upload, j.createdRemoteFile {
                let config = j.config, path = j.snap.remotePath
                Task { await self.removeRemote(config, path) }
            }
            mutate(id) {
                $0.snap.state = .cancelled
                $0.snap.bytesPerSecond = 0
                $0.snap.finishedAt = Date()
                $0.ownsRemotePartial = false
                $0.createdRemoteFile = false
            }
        case .preparing, .running:
            jobs[id]?.intent = .cancel
            j.task?.cancel()
        default: break
        }
    }

    private func retryJob(_ id: UUID) {
        guard let j = jobs[id] else { return }
        if j.isGroup {
            if j.children.isEmpty, !j.expanding, let r = j.expansionResult, r != .completed {
                jobs[id]?.expansionResult = nil
                jobs[id]?.expanding = true
                refreshGroup(id)
                publish([id])
                startExpansion(id)
            } else {
                for cid in j.children { retryJob(cid) }
            }
            return
        }
        let wasCancelled = j.snap.state == .cancelled
        switch j.snap.state {
        case .failed, .cancelled:
            mutate(id) {
                $0.snap.state = .queued
                $0.snap.attempt = 0
                $0.snap.finishedAt = nil
                $0.snap.bytesPerSecond = 0
                $0.notBefore = nil
                $0.intent = .none
                if wasCancelled {
                    $0.snap.transferredBytes = 0
                    $0.conflictHandled = false
                    $0.ownsRemotePartial = false
                    $0.createdRemoteFile = false
                    $0.adoptedLength = nil
                }
            }
            pending.append(id)
        default: break
        }
    }

    // MARK: - Running a file job

    private func runFile(_ id: UUID) async {
        guard let config = jobs[id]?.config else {
            activeCount -= 1
            return
        }
        var lease: ConnectionPool.Lease?
        let outcome: Result<Completion, any Error>
        do {
            let l = try await pool.lease(config)
            lease = l
            switch jobs[id]?.snap.direction {
            case .upload?: outcome = .success(try await transferUpload(id, fs: l.connection))
            case .download?: outcome = .success(try await transferDownload(id, fs: l.connection))
            case nil: throw RemoteError.cancelled
            }
        } catch {
            outcome = .failure(error)
        }
        await conclude(id, outcome, lease)
    }

    private func conclude(_ id: UUID, _ outcome: Result<Completion, any Error>, _ lease: ConnectionPool.Lease?) async {
        flushProgress(id)
        var failure: RemoteError?
        var completion: Completion?
        switch outcome {
        case .success(let c): completion = c
        case .failure(let e): failure = remoteError(from: e)
        }
        if let lease {
            await pool.release(lease, healthy: failure.map(RetryPolicy.connectionSurvives) ?? true)
        }
        activeProgress.remove(id)
        defer {
            activeCount -= 1
            schedule()
        }
        guard let job = jobs[id] else { return }

        if let completion {
            mutate(id) {
                $0.snap.state = completion == .completed ? .completed : .skipped
                if completion == .completed, let t = $0.snap.totalBytes { $0.snap.transferredBytes = t }
                Self.settle(&$0)
            }
            return
        }
        let error = failure ?? .cancelled
        if job.intent == .cancel || (job.intent == .none && error == .cancelled) {
            await cleanupAfterCancel(job)
            mutate(id) {
                $0.snap.state = .cancelled
                $0.ownsRemotePartial = false
                $0.createdRemoteFile = false
                $0.adoptedLength = nil
                Self.settle(&$0)
            }
        } else if job.intent == .pause {
            let requeue = job.requeueAfterStop
            mutate(id) {
                $0.snap.state = requeue ? .queued : .paused
                $0.notBefore = nil
                Self.settle(&$0, finished: false)
            }
            if requeue { pending.append(id) }
        } else if RetryPolicy.shouldRetry(error, attempt: job.snap.attempt, maxRetries: settings.maxRetries) {
            let delay = RetryPolicy.delay(base: settings.retryBaseDelay, attempt: job.snap.attempt)
            mutate(id) {
                $0.snap.attempt += 1
                $0.snap.state = .queued
                $0.notBefore = .now + delay
                Self.settle(&$0, finished: false)
            }
            pending.append(id)
        } else {
            mutate(id) {
                $0.snap.state = .failed(error)
                Self.settle(&$0)
            }
        }
    }

    /// Clears the per-run fields once a run ends.
    private static func settle(_ j: inout Job, finished: Bool = true) {
        j.snap.bytesPerSecond = 0
        j.snap.finishedAt = finished ? Date() : nil
        j.progress = nil
        j.task = nil
        j.intent = .none
        j.requeueAfterStop = false
    }

    // MARK: Cleanup of partial data

    /// Removes the local `.nimbopart` (restoring an adopted file to its original length).
    private func cleanupLocal(_ j: Job) {
        guard j.snap.direction == .download else { return }
        let fm = FileManager.default
        let final = j.snap.localURL
        let partial = TransferNaming.partialURL(for: final)
        if let len = j.adoptedLength, fm.fileExists(atPath: partial.path), !fm.fileExists(atPath: final.path) {
            if let h = try? FileHandle(forWritingTo: partial) {
                try? h.truncate(atOffset: UInt64(len))
                try? h.close()
            }
            try? fm.moveItem(at: partial, to: final)
        } else {
            try? fm.removeItem(at: partial)
        }
    }

    private func cleanupAfterCancel(_ j: Job) async {
        cleanupLocal(j)
        if j.snap.direction == .upload, j.createdRemoteFile {
            let config = j.config, path = j.snap.remotePath
            // Unstructured task: the calling task is already cancelled and would abort the removal.
            await Task { await self.removeRemote(config, path) }.value
        }
    }

    private func removeRemote(_ config: ConnectionConfig, _ path: RemotePath) async {
        guard let lease = try? await pool.lease(config) else { return }
        do {
            try await lease.connection.removeFile(path)
            await pool.release(lease, healthy: true)
        } catch {
            await pool.release(lease, healthy: RetryPolicy.connectionSurvives(remoteError(from: error)))
        }
    }

    // MARK: Conflicts

    private func acquireAsk() async {
        if !asking { asking = true; return }
        await withCheckedContinuation { askWaiters.append($0) }
    }

    private func releaseAsk() {
        if askWaiters.isEmpty { asking = false } else { askWaiters.removeFirst().resume() }
    }

    private func resolvePolicy(_ id: UUID, existing: FileEntry, incomingSize: Int64?, incomingModified: Date?) async -> ConflictPolicy {
        guard let job = jobs[id] else { return .skip }
        let batch = job.snap.batchID
        if let p = batchPolicy[batch] { return p }
        if settings.defaultConflictPolicy != .ask { return settings.defaultConflictPolicy }
        await acquireAsk()
        defer { releaseAsk() }
        if let p = batchPolicy[batch] { return p }
        let decision = await resolver.resolve(TransferConflict(
            transferID: id, batchID: batch, destinationName: job.snap.displayName, existing: existing,
            incomingSize: incomingSize, incomingModified: incomingModified))
        let policy: ConflictPolicy = decision.policy == .ask ? .skip : decision.policy
        if decision.applyToBatch { batchPolicy[batch] = policy }
        return policy
    }

    // MARK: Upload

    private func localInfo(_ url: URL) throws -> (size: Int64, modified: Date?) {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              (attrs[.type] as? FileAttributeType) == .typeRegular,
              let size = (attrs[.size] as? NSNumber)?.int64Value else {
            throw RemoteError.localIO(url.path)
        }
        return (size, attrs[.modificationDate] as? Date)
    }

    private func beginRunning(_ id: UUID, offset: Int64) -> ProgressBox {
        let box = ProgressBox(offset)
        mutate(id) {
            $0.progress = box
            $0.snap.state = .running
            $0.snap.transferredBytes = offset
            $0.snap.bytesPerSecond = 0
            $0.sampleBase = offset
            $0.sampleTime = .now
        }
        activeProgress.insert(id)
        ensureTicker()
        return box
    }

    private func transferUpload(_ id: UUID, fs: any RemoteFileSystem) async throws -> Completion {
        guard let job = jobs[id] else { throw RemoteError.cancelled }
        let local = job.snap.localURL
        var remote = job.snap.remotePath
        let info = try localInfo(local)
        mutate(id) { $0.snap.totalBytes = info.size }
        let caps = await fs.capabilities
        var offset: Int64 = 0

        if job.ownsRemotePartial {
            if caps.contains(.resumeUpload), let st = try await fs.stat(remote),
               st.kind == .file, let s = st.size, s <= info.size {
                offset = s
            }
        } else if !job.conflictHandled {
            var createsFile = true
            if let existing = try await fs.stat(remote) {
                createsFile = false
                let policy = await resolvePolicy(id, existing: existing, incomingSize: info.size, incomingModified: info.modified)
                if Task.isCancelled { throw RemoteError.cancelled }
                if existing.kind == .directory, policy != .rename, policy != .skip {
                    throw RemoteError.alreadyExists(remote.string)
                }
                switch policy {
                case .ask, .skip:
                    return .skipped
                case .overwrite:
                    break
                case .resume:
                    if caps.contains(.resumeUpload), let s = existing.size {
                        if s == info.size { return .skipped }
                        if s < info.size { offset = s }
                    }
                case .rename:
                    remote = try await uniqueRemote(fs, remote)
                    createsFile = true
                    mutate(id) { $0.snap.remotePath = remote; $0.snap.displayName = remote.name }
                case .overwriteIfNewer:
                    if let m = info.modified, let em = existing.modified, m <= em { return .skipped }
                }
            }
            jobs[id]?.conflictHandled = true
            jobs[id]?.createdRemoteFile = createsFile
        }
        if Task.isCancelled { throw RemoteError.cancelled }

        jobs[id]?.ownsRemotePartial = true
        let box = beginRunning(id, offset: offset)
        try await fs.upload(local, to: remote, offset: offset, progress: { box.set($0) })
        return .completed
    }

    private func uniqueRemote(_ fs: any RemoteFileSystem, _ path: RemotePath) async throws -> RemotePath {
        var n = 2
        while true {
            let candidate = path.parent.appending(TransferNaming.numbered(path.name, n))
            if try await fs.stat(candidate) == nil { return candidate }
            n += 1
        }
    }

    // MARK: Download

    private func transferDownload(_ id: UUID, fs: any RemoteFileSystem) async throws -> Completion {
        guard let job = jobs[id] else { throw RemoteError.cancelled }
        let fm = FileManager.default
        let remote = job.snap.remotePath
        var final = job.snap.localURL
        guard let st = try await fs.stat(remote) else { throw RemoteError.notFound(remote.string) }
        guard st.kind == .file else { throw RemoteError.unsupported(remote.string) }
        let size = st.size
        mutate(id) { $0.snap.totalBytes = size }
        let caps = await fs.capabilities
        try Self.ensureLocalDirectory(final.deletingLastPathComponent())
        var partial = TransferNaming.partialURL(for: final)
        var offset: Int64?                       // nil = derive from an existing partial file

        if !job.conflictHandled {
            if fm.fileExists(atPath: final.path) {
                let attrs = (try? fm.attributesOfItem(atPath: final.path)) ?? [:]
                let isDir = (attrs[.type] as? FileAttributeType) == .typeDirectory
                let localSize = (attrs[.size] as? NSNumber)?.int64Value
                let localModified = attrs[.modificationDate] as? Date
                let existing = FileEntry(path: final.path, name: final.lastPathComponent, kind: isDir ? .directory : .file,
                                         size: isDir ? nil : localSize, modified: localModified)
                let policy = await resolvePolicy(id, existing: existing, incomingSize: size, incomingModified: st.modified)
                if Task.isCancelled { throw RemoteError.cancelled }
                if isDir, policy != .rename, policy != .skip { throw RemoteError.alreadyExists(final.path) }
                switch policy {
                case .ask, .skip:
                    return .skipped
                case .overwrite:
                    try? fm.removeItem(at: partial)
                    offset = 0
                case .resume:
                    if caps.contains(.resumeDownload), let s = localSize, let size {
                        if s == size { return .skipped }
                        if s < size {
                            try? fm.removeItem(at: partial)
                            do { try fm.moveItem(at: final, to: partial) }
                            catch { throw RemoteError.localIO(error.localizedDescription) }
                            jobs[id]?.adoptedLength = s
                            offset = s
                        } else {
                            try? fm.removeItem(at: partial)
                            offset = 0
                        }
                    } else {
                        try? fm.removeItem(at: partial)
                        offset = 0
                    }
                case .rename:
                    final = Self.uniqueLocal(final)
                    partial = TransferNaming.partialURL(for: final)
                    mutate(id) { $0.snap.localURL = final; $0.snap.displayName = final.lastPathComponent }
                case .overwriteIfNewer:
                    if let rm = st.modified, let lm = localModified, rm <= lm { return .skipped }
                    try? fm.removeItem(at: partial)
                    offset = 0
                }
            }
            jobs[id]?.conflictHandled = true
        }
        if Task.isCancelled { throw RemoteError.cancelled }

        let start: Int64
        if let offset {
            start = offset
        } else if caps.contains(.resumeDownload),
                  let s = (try? fm.attributesOfItem(atPath: partial.path))?[.size] as? NSNumber,
                  s.int64Value <= (size ?? Int64.max) {
            start = s.int64Value
        } else {
            start = 0
        }

        let box = beginRunning(id, offset: start)
        try await fs.download(remote, to: partial, offset: start, progress: { box.set($0) })

        do {
            if fm.fileExists(atPath: final.path) {
                _ = try fm.replaceItemAt(final, withItemAt: partial)
            } else {
                try fm.moveItem(at: partial, to: final)
            }
        } catch {
            throw RemoteError.localIO(error.localizedDescription)
        }
        jobs[id]?.adoptedLength = nil
        Quarantine.mark(final)
        if settings.preserveModificationDates, let m = st.modified {
            try? fm.setAttributes([.modificationDate: m], ofItemAtPath: final.path)
        }
        return .completed
    }

    private static func uniqueLocal(_ url: URL) -> URL {
        let fm = FileManager.default
        var n = 2
        while true {
            let candidate = url.deletingLastPathComponent().appending(path: TransferNaming.numbered(url.lastPathComponent, n))
            if !fm.fileExists(atPath: candidate.path), !fm.fileExists(atPath: TransferNaming.partialURL(for: candidate).path) {
                return candidate
            }
            n += 1
        }
    }
}
