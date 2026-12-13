import Foundation
import Synchronization

/// Absolute position of a running transfer, written by the transport's progress callback (any thread)
/// and sampled by the queue's ticker.
final class ProgressBox: Sendable {
    private let storage = Atomic<Int64>(0)
    init(_ initial: Int64 = 0) { storage.store(initial, ordering: .relaxed) }
    var value: Int64 { storage.load(ordering: .acquiring) }
    func set(_ v: Int64) { storage.store(v, ordering: .releasing) }
}

/// Counters of a folder group, maintained incrementally so that thousands of children stay O(1) per update.
struct GroupAggregate {
    var queued = 0, active = 0, paused = 0, completed = 0, failed = 0, cancelled = 0, skipped = 0
    var transferred: Int64 = 0
    var total: Int64 = 0
    var speed: Double = 0
    var count: Int { queued + active + paused + completed + failed + cancelled + skipped }

    private mutating func bump(_ state: TransferState, by d: Int) {
        switch state {
        case .queued: queued += d
        case .preparing, .running: active += d
        case .paused: paused += d
        case .completed: completed += d
        case .failed: failed += d
        case .cancelled: cancelled += d
        case .skipped: skipped += d
        }
    }

    mutating func add(_ s: TransferSnapshot) {
        bump(s.state, by: 1)
        transferred = transferred.addingClamped(s.transferredBytes)
        total = total.addingClamped(s.totalBytes ?? 0)
        speed += s.bytesPerSecond
    }

    mutating func apply(old: TransferSnapshot, new: TransferSnapshot) {
        bump(old.state, by: -1)
        bump(new.state, by: 1)
        transferred = transferred.addingClamped(new.transferredBytes - old.transferredBytes)
        total = total.addingClamped((new.totalBytes ?? 0) - (old.totalBytes ?? 0))
        speed += new.bytesPerSecond - old.bytesPerSecond
    }
}

/// What the owner asked while a task was in flight.
enum JobIntent: Equatable { case none, pause, cancel }

/// Internal bookkeeping for one queue entry (file job or folder group). Confined to the `TransferQueue` actor.
struct Job {
    var snap: TransferSnapshot
    let config: ConnectionConfig
    let seq: Int

    var task: Task<Void, Never>?
    var intent: JobIntent = .none
    var requeueAfterStop = false
    var conflictHandled = false
    var ownsRemotePartial = false
    /// The destination did not exist before this job: only then may cancelling delete it.
    var createdRemoteFile = false
    /// Download resumed from an existing final file that was renamed to `.nimbopart`; its original length.
    var adoptedLength: Int64?
    var notBefore: ContinuousClock.Instant?
    var progress: ProgressBox?
    var sampleBase: Int64 = 0
    var sampleTime: ContinuousClock.Instant = .now

    // Groups only
    var children: [UUID] = []
    var agg = GroupAggregate()
    var expanding = false
    var groupPaused = false
    var expansionResult: TransferState?

    var isGroup: Bool { snap.isDirectory }
}

extension TransferState {
    var isTerminal: Bool {
        switch self {
        case .completed, .failed, .cancelled, .skipped: true
        default: false
        }
    }
    var isActive: Bool { self == .preparing || self == .running }
}

/// File names for conflict renames and partial downloads.
enum TransferNaming {
    static let partialExtension = "nimbopart"

    static func partialURL(for final: URL) -> URL {
        final.deletingLastPathComponent().appending(path: final.lastPathComponent + "." + partialExtension)
    }

    /// "report.txt" -> "report (2).txt"
    static func numbered(_ name: String, _ n: Int) -> String {
        let ns = name as NSString
        let ext = ns.pathExtension
        let stem = ext.isEmpty ? name : ns.deletingPathExtension
        guard !stem.isEmpty else { return name + " (\(n))" }
        return ext.isEmpty ? "\(stem) (\(n))" : "\(stem) (\(n)).\(ext)"
    }
}
