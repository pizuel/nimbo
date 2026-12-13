import Foundation

public enum TransferDirection: String, Sendable, Codable { case upload, download }
public enum TransferState: Sendable, Equatable { case queued, preparing, running, paused, completed, failed(RemoteError), cancelled, skipped }
public enum ConflictPolicy: String, Sendable, Codable, CaseIterable { case ask, overwrite, resume, skip, rename, overwriteIfNewer }

public struct TransferConflict: Sendable {
    public var transferID: UUID
    public var batchID: UUID
    public var destinationName: String
    public var existing: FileEntry
    public var incomingSize: Int64?
    public var incomingModified: Date?
    public init(transferID: UUID, batchID: UUID, destinationName: String, existing: FileEntry,
                incomingSize: Int64? = nil, incomingModified: Date? = nil) {
        self.transferID = transferID
        self.batchID = batchID
        self.destinationName = destinationName
        self.existing = existing
        self.incomingSize = incomingSize
        self.incomingModified = incomingModified
    }
}

/// `policy` != .ask
public struct ConflictDecision: Sendable {
    public var policy: ConflictPolicy
    public var applyToBatch: Bool
    public init(policy: ConflictPolicy, applyToBatch: Bool = false) {
        self.policy = policy
        self.applyToBatch = applyToBatch
    }
}

public protocol ConflictResolver: Sendable { func resolve(_ c: TransferConflict) async -> ConflictDecision }

public struct TransferRequest: Sendable {
    public var siteID: UUID
    public var siteName: String
    public var config: ConnectionConfig
    public var direction: TransferDirection
    public var localURL: URL
    public var remotePath: RemotePath
    public var isDirectory: Bool
    public init(siteID: UUID, siteName: String, config: ConnectionConfig, direction: TransferDirection,
                localURL: URL, remotePath: RemotePath, isDirectory: Bool) {
        self.siteID = siteID
        self.siteName = siteName
        self.config = config
        self.direction = direction
        self.localURL = localURL
        self.remotePath = remotePath
        self.isDirectory = isDirectory
    }
}

public struct TransferSnapshot: Identifiable, Sendable, Equatable {
    public var id: UUID
    public var batchID: UUID
    public var parentID: UUID?   // parentID = grupo de carpeta
    public var siteID: UUID
    public var siteName: String
    public var direction: TransferDirection
    public var localURL: URL
    public var remotePath: RemotePath
    public var displayName: String
    public var isDirectory: Bool
    public var totalBytes: Int64?
    public var transferredBytes: Int64
    public var bytesPerSecond: Double
    public var state: TransferState
    public var attempt: Int
    public var createdAt: Date
    public var finishedAt: Date?

    public init(id: UUID = UUID(), batchID: UUID, parentID: UUID? = nil, siteID: UUID, siteName: String,
                direction: TransferDirection, localURL: URL, remotePath: RemotePath, displayName: String,
                isDirectory: Bool, totalBytes: Int64? = nil, transferredBytes: Int64 = 0,
                bytesPerSecond: Double = 0, state: TransferState = .queued, attempt: Int = 0,
                createdAt: Date = Date(), finishedAt: Date? = nil) {
        self.id = id
        self.batchID = batchID
        self.parentID = parentID
        self.siteID = siteID
        self.siteName = siteName
        self.direction = direction
        self.localURL = localURL
        self.remotePath = remotePath
        self.displayName = displayName
        self.isDirectory = isDirectory
        self.totalBytes = totalBytes
        self.transferredBytes = transferredBytes
        self.bytesPerSecond = bytesPerSecond
        self.state = state
        self.attempt = attempt
        self.createdAt = createdAt
        self.finishedAt = finishedAt
    }
}

public enum TransferEvent: Sendable { case snapshot([TransferSnapshot]), upserted([TransferSnapshot]), removed([UUID]) }

public struct TransferSettings: Sendable {
    public var maxConcurrent = 3
    public var maxRetries = 3
    public var retryBaseDelay: Duration = .seconds(2)
    public var defaultConflictPolicy: ConflictPolicy = .ask
    public var preserveModificationDates = true
    public init() {}
}
