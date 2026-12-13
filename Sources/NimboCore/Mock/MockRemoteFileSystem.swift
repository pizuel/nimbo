import Foundation
import Synchronization

/// In-memory "server" shared by every `MockRemoteFileSystem` connection that points at it
/// (so files uploaded through one connection are visible through another).
/// Also holds the knobs for latency, throughput cap and fault injection.
public final class MockServer: Sendable {
    struct Node: Sendable {
        var kind: FileKind
        var data: Data
        var modified: Date
        var permissions: UInt16
    }
    struct State: Sendable {
        var nodes: [String: Node] = [:]
        var latency: Duration = .zero
        var bytesPerSecond: Int64?
        var failAfterBytes: Int64?
        var failNextConnect = false
        var transientFailures = 0
    }

    let state: Mutex<State>

    /// Servers by pool key, used by the factory so every connection to "mock" sees the same tree.
    private static let shared = Mutex<[String: MockServer]>([:])
    public static func shared(for key: String) -> MockServer {
        shared.withLock { dict in
            if let s = dict[key] { return s }
            let s = MockServer()
            dict[key] = s
            return s
        }
    }
    public static func resetShared() { shared.withLock { $0.removeAll() } }

    public init(seeded: Bool = true) {
        var initial = State()
        initial.nodes["/"] = Node(kind: .directory, data: Data(), modified: Date(), permissions: 0o755)
        if seeded { Self.seed(&initial) }
        state = Mutex(initial)
    }

    // MARK: Knobs

    /// Simulated latency applied at the start of every operation.
    public func setLatency(_ d: Duration) { state.withLock { $0.latency = d } }
    /// Throughput cap for upload/download (bytes per second); nil = unlimited.
    public func setBytesPerSecond(_ v: Int64?) { state.withLock { $0.bytesPerSecond = v } }
    /// One-shot: the next upload/download fails with a transient error after moving this many bytes
    /// (the partial data stays on disk / on the mock server so resume can be tested).
    public func setFailAfterBytes(_ v: Int64?) { state.withLock { $0.failAfterBytes = v } }
    /// One-shot: the next `connect()` fails with `connectionFailed`.
    public func setFailNextConnect(_ v: Bool) { state.withLock { $0.failNextConnect = v } }
    /// The next `n` upload/download calls fail immediately with a transient error (`connectionFailed`).
    public func setTransientFailures(_ n: Int) { state.withLock { $0.transientFailures = n } }

    // MARK: Direct access for tests

    public func putFile(_ path: String, data: Data, modified: Date = Date()) {
        let p = RemotePath(path)
        state.withLock { s in
            var dir = p.parent
            var missing: [RemotePath] = []
            while s.nodes[dir.string] == nil { missing.append(dir); dir = dir.parent }
            for d in missing.reversed() {
                s.nodes[d.string] = Node(kind: .directory, data: Data(), modified: modified, permissions: 0o755)
            }
            s.nodes[p.string] = Node(kind: .file, data: data, modified: modified, permissions: 0o644)
        }
    }
    public func fileData(_ path: String) -> Data? {
        state.withLock { s in
            guard let n = s.nodes[RemotePath(path).string], n.kind == .file else { return nil }
            return n.data
        }
    }
    public func exists(_ path: String) -> Bool {
        state.withLock { $0.nodes[RemotePath(path).string] != nil }
    }

    // MARK: Seed

    private static func seed(_ s: inout State) {
        let now = Date()
        func dir(_ p: String, _ perms: UInt16 = 0o755) {
            s.nodes[p] = Node(kind: .directory, data: Data(), modified: now.addingTimeInterval(-86_400 * 3), permissions: perms)
        }
        func file(_ p: String, _ text: String, age: TimeInterval = 86_400) {
            s.nodes[p] = Node(kind: .file, data: Data(text.utf8), modified: now.addingTimeInterval(-age), permissions: 0o644)
        }
        for d in ["/home", "/home/demo", "/home/demo/Documentos", "/home/demo/Imágenes", "/home/demo/Carpeta con espacios",
                  "/home/demo/ñandú", "/home/demo/.config", "/var", "/var/www", "/var/www/html", "/tmp"] { dir(d) }
        file("/home/demo/leeme.txt", "Bienvenido al servidor de demostración de Nimbo.\n")
        file("/home/demo/.bashrc", "export PS1='\\u@mock:\\w$ '\n", age: 86_400 * 40)
        file("/home/demo/.config/settings.json", "{\"theme\": \"auto\"}\n")
        file("/home/demo/Documentos/informe final.txt", "Informe final con espacios en el nombre.\n")
        file("/home/demo/Documentos/presupuesto 2026.csv", "concepto;importe\nhosting;120,50\ndominio;12\n")
        file("/home/demo/Documentos/Reunión ñandú.md", "# Reunión\n\n- acentos: áéíóú ü ñ\n")
        file("/home/demo/Carpeta con espacios/archivo con espacios.txt", "contenido\n")
        file("/home/demo/ñandú/canción.txt", "la ñ y el acento\n")
        file("/home/demo/Imágenes/foto 1.jpg", String(repeating: "JPEG", count: 2_048))
        file("/var/www/html/index.html", "<!doctype html><title>Mock</title><h1>Hola</h1>\n")
        s.nodes["/home/demo/grande.bin"] = Node(
            kind: .file, data: Data((0..<(2 * 1024 * 1024)).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ ($0 >> 8)) }),
            modified: now.addingTimeInterval(-3_600), permissions: 0o644)
        s.nodes["/home/demo/script.sh"] = Node(kind: .file, data: Data("#!/bin/sh\necho hola\n".utf8),
                                               modified: now, permissions: 0o755)
    }
}

/// Fully working in-memory `RemoteFileSystem`. Used for host == "mock" in DEBUG builds and by tests.
public actor MockRemoteFileSystem: RemoteFileSystem {
    public nonisolated let config: ConnectionConfig
    public nonisolated let server: MockServer
    private let logger: any ProtocolLogger
    private var connected = false
    private static let chunkSize = 64 * 1024

    public init(config: ConnectionConfig, logger: any ProtocolLogger = NullProtocolLogger(), server: MockServer? = nil) {
        self.config = config
        self.logger = logger
        self.server = server ?? MockServer.shared(for: config.poolKey)
    }

    public var isConnected: Bool { connected }
    public var capabilities: RemoteCapabilities { [.chmod, .resumeDownload, .resumeUpload, .atomicRename, .symlinks] }

    // MARK: Helpers

    private func note(_ kind: LogEntry.Kind, _ text: String) {
        logger.log(LogEntry(connection: config.poolKey, kind: kind, text: text))
    }

    private func beginOperation(_ name: String) async throws {
        guard connected else { throw RemoteError.notConnected }
        note(.command, name)
        let latency = server.state.withLock { $0.latency }
        if latency > .zero { try await sleep(latency) }
        try checkCancelled()
    }

    private func sleep(_ d: Duration) async throws {
        do { try await Task.sleep(for: d) } catch { throw RemoteError.cancelled }
    }

    private func checkCancelled() throws {
        if Task.isCancelled { throw RemoteError.cancelled }
    }

    private func entry(_ path: String, _ node: MockServer.Node) -> FileEntry {
        let rp = RemotePath(path)
        return FileEntry(path: rp.string, name: rp.name, kind: node.kind,
                         size: node.kind == .file ? Int64(node.data.count) : nil,
                         modified: node.modified, permissions: node.permissions, owner: "demo", group: "demo")
    }

    // MARK: Connection

    public func connect() async throws {
        note(.info, "connect \(config.host):\(config.port)")
        let (latency, fail) = server.state.withLock { s -> (Duration, Bool) in
            let f = s.failNextConnect
            s.failNextConnect = false
            return (s.latency, f)
        }
        if latency > .zero { try await sleep(latency) }
        if fail { throw RemoteError.connectionFailed("Simulated connection failure") }
        connected = true
    }

    public func disconnect() async {
        if connected { note(.info, "disconnect") }
        connected = false
    }

    public func homeDirectory() async throws -> RemotePath {
        try await beginOperation("PWD")
        return RemotePath("/home/demo")
    }

    // MARK: Namespace

    public func list(_ path: RemotePath) async throws -> [FileEntry] {
        try await beginOperation("LIST \(path)")
        return try server.state.withLock { s in
            guard let node = s.nodes[path.string] else { throw RemoteError.notFound(path.string) }
            guard node.kind == .directory else { throw RemoteError.protocolError(code: 550, message: "Not a directory") }
            let prefix = path.isRoot ? "/" : path.string + "/"
            return s.nodes.compactMap { key, value -> FileEntry? in
                guard key != path.string, key.hasPrefix(prefix),
                      !key.dropFirst(prefix.count).contains("/") else { return nil }
                return entry(key, value)
            }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    public func stat(_ path: RemotePath) async throws -> FileEntry? {
        try await beginOperation("STAT \(path)")
        return server.state.withLock { s in s.nodes[path.string].map { entry(path.string, $0) } }
    }

    public func createDirectory(_ path: RemotePath) async throws {
        try await beginOperation("MKD \(path)")
        try server.state.withLock { s in
            if s.nodes[path.string] != nil { throw RemoteError.alreadyExists(path.string) }
            guard s.nodes[path.parent.string]?.kind == .directory else { throw RemoteError.notFound(path.parent.string) }
            s.nodes[path.string] = MockServer.Node(kind: .directory, data: Data(), modified: Date(), permissions: 0o755)
        }
    }

    public func removeFile(_ path: RemotePath) async throws {
        try await beginOperation("DELE \(path)")
        try server.state.withLock { s in
            guard let n = s.nodes[path.string] else { throw RemoteError.notFound(path.string) }
            guard n.kind != .directory else { throw RemoteError.protocolError(code: 550, message: "Is a directory") }
            s.nodes[path.string] = nil
        }
    }

    public func removeDirectory(_ path: RemotePath) async throws {
        try await beginOperation("RMD \(path)")
        try server.state.withLock { s in
            guard let n = s.nodes[path.string] else { throw RemoteError.notFound(path.string) }
            guard n.kind == .directory, !path.isRoot else { throw RemoteError.protocolError(code: 550, message: "Not a directory") }
            let prefix = path.string + "/"
            if s.nodes.keys.contains(where: { $0.hasPrefix(prefix) }) { throw RemoteError.notEmpty(path.string) }
            s.nodes[path.string] = nil
        }
    }

    public func rename(_ from: RemotePath, to: RemotePath) async throws {
        try await beginOperation("RNFR \(from) / RNTO \(to)")
        try server.state.withLock { s in
            guard let src = s.nodes[from.string] else { throw RemoteError.notFound(from.string) }
            guard s.nodes[to.parent.string]?.kind == .directory else { throw RemoteError.notFound(to.parent.string) }
            if let dst = s.nodes[to.string] {
                guard src.kind == .file, dst.kind == .file else { throw RemoteError.alreadyExists(to.string) }
            }
            if src.kind == .directory {
                let prefix = from.string + "/"
                if to.string.hasPrefix(prefix) { throw RemoteError.protocolError(code: 553, message: "Cannot move into itself") }
                for key in s.nodes.keys where key.hasPrefix(prefix) {
                    s.nodes[to.string + "/" + key.dropFirst(prefix.count)] = s.nodes[key]
                    s.nodes[key] = nil
                }
            }
            s.nodes[to.string] = src
            s.nodes[from.string] = nil
        }
    }

    public func setPermissions(_ path: RemotePath, mode: UInt16) async throws {
        try await beginOperation("SITE CHMOD \(String(mode, radix: 8)) \(path)")
        try server.state.withLock { s in
            guard s.nodes[path.string] != nil else { throw RemoteError.notFound(path.string) }
            s.nodes[path.string]?.permissions = mode & 0o7777
        }
    }

    // MARK: Transfers

    /// Consumes one pending transient failure, if any.
    private func consumeTransientFailure() throws {
        let fail = server.state.withLock { s -> Bool in
            guard s.transientFailures > 0 else { return false }
            s.transientFailures -= 1
            return true
        }
        if fail { throw RemoteError.connectionFailed("Simulated transient failure") }
    }

    private func takeTransferKnobs() -> (bps: Int64?, failAfter: Int64?) {
        server.state.withLock { s in
            let k = (s.bytesPerSecond, s.failAfterBytes)
            s.failAfterBytes = nil
            return k
        }
    }

    private func throttle(_ bytes: Int, bps: Int64?) async throws {
        if let bps, bps > 0 {
            try await sleep(.seconds(Double(bytes) / Double(bps)))
        } else {
            await Task.yield()
        }
        try checkCancelled()
    }

    /// `progress` reports the ABSOLUTE position in the file (resume offset + bytes moved in this call).
    public func download(_ remote: RemotePath, to localURL: URL, offset: Int64, progress: ProgressHandler) async throws {
        try await beginOperation("RETR \(remote) @\(offset)")
        try consumeTransientFailure()
        let data: Data = try server.state.withLock { s in
            guard let n = s.nodes[remote.string] else { throw RemoteError.notFound(remote.string) }
            guard n.kind == .file else { throw RemoteError.protocolError(code: 550, message: "Not a file") }
            return n.data
        }
        guard offset >= 0, offset <= Int64(data.count) else { throw RemoteError.protocolError(code: 554, message: "Invalid restart offset") }
        let knobs = takeTransferKnobs()
        let handle: FileHandle
        do {
            if !FileManager.default.fileExists(atPath: localURL.path) {
                guard FileManager.default.createFile(atPath: localURL.path, contents: nil) else {
                    throw RemoteError.localIO(localURL.path)
                }
            }
            handle = try FileHandle(forWritingTo: localURL)
            try handle.truncate(atOffset: UInt64(offset))
            try handle.seekToEnd()
        } catch let e as RemoteError { throw e } catch { throw RemoteError.localIO(error.localizedDescription) }
        defer { try? handle.close() }

        var position = Int(offset)
        var moved: Int64 = 0
        progress(Int64(position))
        while position < data.count {
            var size = min(Self.chunkSize, data.count - position)
            if let limit = knobs.failAfter { size = Int(min(Int64(size), max(limit - moved, 0))) }
            if size > 0 {
                do { try handle.write(contentsOf: data[position ..< position + size]) }
                catch { throw RemoteError.localIO(error.localizedDescription) }
                position += size
                moved += Int64(size)
                progress(Int64(position))
                try await throttle(size, bps: knobs.bps)
            }
            if let limit = knobs.failAfter, moved >= limit { throw RemoteError.connectionFailed("Simulated drop after \(moved) bytes") }
        }
    }

    /// `progress` reports the ABSOLUTE position in the file (resume offset + bytes moved in this call).
    public func upload(_ localURL: URL, to remote: RemotePath, offset: Int64, progress: ProgressHandler) async throws {
        try await beginOperation("STOR \(remote) @\(offset)")
        try consumeTransientFailure()
        let local: Data
        do { local = try Data(contentsOf: localURL, options: .mappedIfSafe) }
        catch { throw RemoteError.localIO(error.localizedDescription) }
        guard offset >= 0, offset <= Int64(local.count) else { throw RemoteError.localIO("Invalid offset") }
        try server.state.withLock { s in
            guard s.nodes[remote.parent.string]?.kind == .directory else { throw RemoteError.notFound(remote.parent.string) }
            if let n = s.nodes[remote.string] {
                guard n.kind == .file else { throw RemoteError.alreadyExists(remote.string) }
                if offset == 0 {
                    s.nodes[remote.string]?.data = Data()
                } else {
                    guard Int64(n.data.count) >= offset else { throw RemoteError.protocolError(code: 554, message: "Remote shorter than offset") }
                    s.nodes[remote.string]?.data = n.data.prefix(Int(offset))
                }
                s.nodes[remote.string]?.modified = Date()
            } else {
                guard offset == 0 else { throw RemoteError.notFound(remote.string) }
                s.nodes[remote.string] = MockServer.Node(kind: .file, data: Data(), modified: Date(), permissions: 0o644)
            }
        }
        let knobs = takeTransferKnobs()
        var position = Int(offset)
        var moved: Int64 = 0
        progress(Int64(position))
        while position < local.count {
            var size = min(Self.chunkSize, local.count - position)
            if let limit = knobs.failAfter { size = Int(min(Int64(size), max(limit - moved, 0))) }
            if size > 0 {
                let chunk = local[position ..< position + size]
                server.state.withLock { $0.nodes[remote.string]?.data.append(chunk) }
                position += size
                moved += Int64(size)
                progress(Int64(position))
                try await throttle(size, bps: knobs.bps)
            }
            if let limit = knobs.failAfter, moved >= limit { throw RemoteError.connectionFailed("Simulated drop after \(moved) bytes") }
        }
    }
}
