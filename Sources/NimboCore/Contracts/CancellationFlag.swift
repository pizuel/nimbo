import Synchronization

/// Flag de cancelacion compartible entre la Task de Swift y el codigo C bloqueante
/// (progress callback de curl, bucles de libssh2).
public final class CancellationFlag: Sendable {
    private let storage = Atomic<Bool>(false)
    public init() {}
    public var isCancelled: Bool { storage.load(ordering: .acquiring) }
    public func cancel() { storage.store(true, ordering: .releasing) }
    public func reset() { storage.store(false, ordering: .releasing) }
}
