import Foundation
import CoreTransferable
import UniformTypeIdentifiers
import Synchronization
import NimboCore

/// Payload dragged out of the remote pane. Inside the app it travels as a small Codable record
/// (drop on the local pane enqueues a download). Dropped on Finder, the file representation asks the
/// `DragExportCoordinator` to download the item to a temporary folder first.
nonisolated struct RemoteDragItem: Codable, Sendable, Hashable, Transferable {
    var siteID: UUID
    var path: String
    var name: String
    var isDirectory: Bool

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .nimboRemoteItem)
        FileRepresentation(exportedContentType: .data) { item in
            SentTransferredFile(try await DragExportCoordinator.export(item), allowAccessingOriginalFile: false)
        }
        .suggestedFileName { $0.name }
        FileRepresentation(exportedContentType: .folder) { item in
            SentTransferredFile(try await DragExportCoordinator.export(item), allowAccessingOriginalFile: false)
        }
        .suggestedFileName { $0.name }
    }
}

/// Downloads remote items into a temporary folder so they can be handed over to Finder (or any other app)
/// when a remote row is dragged out of the window. Each connected session registers one provider.
nonisolated enum DragExportCoordinator {
    typealias Provider = @Sendable (RemoteDragItem, URL) async throws -> URL

    private static let providers = Mutex<[UUID: Provider]>([:])

    static func register(siteID: UUID, provider: @escaping Provider) {
        providers.withLock { $0[siteID] = provider }
    }

    static func unregister(siteID: UUID) {
        providers.withLock { _ = $0.removeValue(forKey: siteID) }
    }

    static func export(_ item: RemoteDragItem) async throws -> URL {
        guard let provider = providers.withLock({ $0[item.siteID] }) else { throw RemoteError.notConnected }
        let dir = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return try await provider(item, dir)
    }

    static var root: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("Nimbo-drag", isDirectory: true)
    }

    /// Removes exports older than an hour (called when a session starts).
    static func cleanStale() {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.creationDateKey]) else { return }
        for u in items {
            let created = (try? u.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
            if Date().timeIntervalSince(created) > 3600 { try? fm.removeItem(at: u) }
        }
    }

    /// Recursively downloads `remote` into `destination` (a file path when `isDirectory` is false).
    static func download(_ fs: any RemoteFileSystem, remote: RemotePath, isDirectory: Bool, to destination: URL) async throws {
        if !isDirectory {
            try await fs.download(remote, to: destination, offset: 0, progress: { _ in })
            Quarantine.mark(destination)
            return
        }
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        Quarantine.mark(destination)
        for child in try await fs.list(remote) where SafeName.isSafe(child.name) {
            try Task.checkCancellation()
            try await download(fs, remote: remote.appending(child.name), isDirectory: child.kind == .directory,
                               to: destination.appendingPathComponent(child.name, isDirectory: child.kind == .directory))
        }
    }
}
