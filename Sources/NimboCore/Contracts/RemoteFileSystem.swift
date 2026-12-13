import Foundation

public typealias ProgressHandler = @Sendable (_ totalBytesTransferred: Int64) -> Void

public protocol RemoteFileSystem: Actor {
    nonisolated var config: ConnectionConfig { get }
    var isConnected: Bool { get }
    var capabilities: RemoteCapabilities { get }
    func connect() async throws
    func disconnect() async
    func homeDirectory() async throws -> RemotePath
    func list(_ path: RemotePath) async throws -> [FileEntry]   // sin "." ni ".."
    func stat(_ path: RemotePath) async throws -> FileEntry?    // nil si no existe
    func createDirectory(_ path: RemotePath) async throws
    func removeFile(_ path: RemotePath) async throws
    func removeDirectory(_ path: RemotePath) async throws       // solo vacio; la recursion vive en TransferQueue/BrowserModel
    func rename(_ from: RemotePath, to: RemotePath) async throws
    func setPermissions(_ path: RemotePath, mode: UInt16) async throws
    /// Escribe bytes remotos [offset...] en localURL, truncando localURL a `offset` antes.
    func download(_ remote: RemotePath, to localURL: URL, offset: Int64, progress: ProgressHandler) async throws
    /// Envia bytes locales [offset...]; offset > 0 hace append (APPE / open sin truncar + seek).
    func upload(_ localURL: URL, to remote: RemotePath, offset: Int64, progress: ProgressHandler) async throws
}
