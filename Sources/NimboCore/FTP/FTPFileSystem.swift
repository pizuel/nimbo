import Foundation
import Dispatch

/// FTP / FTPS (explicit and implicit) over the system libcurl.
///
/// One instance = one control connection = one curl easy handle. All blocking curl calls run on the actor's own
/// serial dispatch queue (its executor), so they never occupy the cooperative thread pool. Cancellation sets a
/// `CancellationFlag` that curl's progress/read/write callbacks poll.
public actor FTPFileSystem: RemoteFileSystem {
    public nonisolated let config: ConnectionConfig
    private let logger: any ProtocolLogger
    private let queue: DispatchSerialQueue
    private let label: String

    private var handle: CurlHandle?
    private var connected = false
    private var home = RemotePath.root
    /// nil = unknown, false = server rejected MLSD (use LIST -a from now on).
    private var mlsdSupported: Bool?

    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    public init(config: ConnectionConfig, logger: any ProtocolLogger) {
        self.config = config
        self.logger = logger
        self.label = config.poolKey
        self.queue = DispatchSerialQueue(label: "app.nimbo.client.ftp.\(config.host):\(config.port)", qos: .userInitiated)
    }

    public var isConnected: Bool { connected }
    public var capabilities: RemoteCapabilities { [.chmod, .resumeDownload, .resumeUpload] }

    // MARK: connection

    public func connect() async throws {
        guard config.kind == .ftp || config.kind == .ftps else { throw RemoteError.unsupported(FTPStrings.wrongProtocol) }
        handle = nil
        connected = false
        guard let h = CurlHandle() else { throw RemoteError.connectionFailed(FTPStrings.libcurlInit) }
        handle = h
        var req = CurlRequest(url: FTPURL.base(config))
        req.noBody = true
        // "*" = ignore failure (servers without those options); OPTS MLST asks for unix mode/owner facts; PWD gives the login directory.
        req.quote = Self.utf8Quote + [Self.mlstQuote, "PWD"]
        let outcome = try await execute(req, handle: h, setup: { _ in })
        if outcome.code != 0 {
            handle = nil
            throw FTPErrorMapping.map(curlCode: outcome.code, reply: outcome.reply, message: outcome.message,
                                      path: nil, operation: .connect)
        }
        if let line = outcome.replyLines.first(where: { $0.hasPrefix("257 ") }),
           let dir = FTPErrorMapping.parsePWDReply(line) {
            home = RemotePath(dir)
        } else {
            home = .root
        }
        connected = true
        logger.log(LogEntry(connection: label, kind: .info, text: "Connected, home = \(home.string)"))
    }

    public func disconnect() async {
        handle = nil          // CurlHandle.deinit closes the connection
        connected = false
    }

    public func homeDirectory() async throws -> RemotePath {
        guard connected else { throw RemoteError.notConnected }
        return home
    }

    /// OPTS settings are per control connection and curl may silently reconnect after an error, so they are
    /// re-sent (failures ignored, hence the `*`) with every request whose result depends on them.
    private static let utf8Quote = ["*OPTS UTF8 ON"]
    private static let mlstQuote = "*OPTS MLST type;size;modify;perm;unix.mode;unix.owner;unix.group;unix.uid;unix.gid;"

    // MARK: core runner

    /// Runs one curl call on this actor's queue with cooperative cancellation. Never throws for curl failures
    /// (returns the outcome) except for cancellation of the surrounding task.
    private func execute(_ request: CurlRequest, handle: CurlHandle, setup: (CurlOp) -> Void) async throws -> CurlOutcome {
        let flag = CancellationFlag()
        let op = CurlOp(cancel: flag, logger: logger, label: label)
        setup(op)
        let outcome = await withTaskCancellationHandler {
            let result = handle.perform(request, config: config, op: op)
            // Release the callbacks now: they may capture `op` (cycle) and, for transfers, a non-escaping progress handler.
            op.onProgress = nil; op.onWrite = nil; op.onRead = nil
            return result
        } onCancel: {
            flag.cancel()
        }
        if flag.isCancelled && outcome.code != 0 { throw RemoteError.cancelled }
        return outcome
    }

    /// `execute` + error mapping. Connection-level failures drop the connected state.
    private func run(_ request: CurlRequest, operation: FTPOperation, path: String?,
                     setup: (CurlOp) -> Void = { _ in }) async throws -> CurlOutcome {
        guard connected, let handle else { throw RemoteError.notConnected }
        let outcome = try await execute(request, handle: handle, setup: setup)
        if outcome.code != 0 { throw failure(outcome, operation: operation, path: path) }
        return outcome
    }

    private func failure(_ outcome: CurlOutcome, operation: FTPOperation, path: String?) -> RemoteError {
        if let local = outcome.localError, outcome.code != CurlCode.ok { 
            return .localIO(local)
        }
        let error = FTPErrorMapping.map(curlCode: outcome.code, reply: outcome.reply, message: outcome.message,
                                        path: path, operation: operation)
        switch error {
        case .connectionFailed, .timeout, .tlsFailure, .authenticationFailed, .notConnected:
            connected = false
        default: break
        }
        logger.log(LogEntry(connection: label, kind: .error, text: "\(outcome.message) (curl \(outcome.code))"))
        return error
    }

    private func checkName(_ values: String...) throws {
        if values.contains(where: FTPURL.containsControlCharacters) { throw RemoteError.unsupported(FTPStrings.invalidName) }
    }

    private func commandRequest(_ commands: [String]) -> CurlRequest {
        var req = CurlRequest(url: FTPURL.base(config))
        req.noBody = true
        req.quote = commands
        return req
    }

    // MARK: listing

    public func list(_ path: RemotePath) async throws -> [FileEntry] {
        guard connected, let handle else { throw RemoteError.notConnected }
        try checkName(path.string)
        let url = FTPURL.directory(config, path)

        func attempt(_ command: String, _ format: FTPListingParser.Format) async throws -> (CurlOutcome, [FileEntry]) {
            var req = CurlRequest(url: url)
            req.quote = Self.utf8Quote + (format == .mlsd ? [Self.mlstQuote] : [])
            req.customRequest = command
            req.isTransfer = true
            let box = DataBox()
            let outcome = try await execute(req, handle: handle) { op in
                op.onWrite = { box.append($0); return true }
            }
            guard outcome.code == 0 else { return (outcome, []) }
            let text = String(data: box.data, encoding: .utf8) ?? String(decoding: box.data, as: UTF8.self)
            let isoText = text.contains("\u{FFFD}") ? (String(data: box.data, encoding: .isoLatin1) ?? text) : text
            return (outcome, FTPListingParser.parse(isoText, format: format, directory: path)
                .filter { $0.name != "." && $0.name != ".." })
        }

        if mlsdSupported != false {
            let (outcome, entries) = try await attempt("MLSD", .mlsd)
            if outcome.code == 0 { mlsdSupported = true; return entries }
            if let code = outcome.reply?.code, [500, 501, 502, 504, 202].contains(code) {
                mlsdSupported = false
                logger.log(LogEntry(connection: label, kind: .info, text: "MLSD not supported, falling back to LIST -a"))
            } else {
                throw failure(outcome, operation: .list, path: path.string)
            }
        }
        var (outcome, entries) = try await attempt("LIST -a", .list)
        if outcome.code != 0, let code = outcome.reply?.code, [500, 501, 502, 504].contains(code) {
            (outcome, entries) = try await attempt("LIST", .list)
        }
        if outcome.code != 0 { throw failure(outcome, operation: .list, path: path.string) }
        return entries
    }

    public func stat(_ path: RemotePath) async throws -> FileEntry? {
        guard connected else { throw RemoteError.notConnected }
        if path.isRoot {
            return FileEntry(path: "/", name: "/", kind: .directory)
        }
        do {
            return try await list(path.parent).first { $0.name == path.name }
        } catch RemoteError.notFound {
            return nil
        }
    }

    // MARK: commands

    public func createDirectory(_ path: RemotePath) async throws {
        try checkName(path.string)
        _ = try await run(commandRequest(["MKD \(path.string)"]), operation: .mkdir, path: path.string)
    }

    public func removeFile(_ path: RemotePath) async throws {
        try checkName(path.string)
        _ = try await run(commandRequest(["DELE \(path.string)"]), operation: .removeFile, path: path.string)
    }

    public func removeDirectory(_ path: RemotePath) async throws {
        try checkName(path.string)
        _ = try await run(commandRequest(["RMD \(path.string)"]), operation: .removeDirectory, path: path.string)
    }

    public func rename(_ from: RemotePath, to: RemotePath) async throws {
        try checkName(from.string, to.string)
        _ = try await run(commandRequest(["RNFR \(from.string)", "RNTO \(to.string)"]),
                          operation: .rename, path: from.string)
    }

    public func setPermissions(_ path: RemotePath, mode: UInt16) async throws {
        try checkName(path.string)
        var octal = String(mode & 0o7777, radix: 8)
        while octal.count < 3 { octal = "0" + octal }
        _ = try await run(commandRequest(["SITE CHMOD \(octal) \(path.string)"]), operation: .chmod, path: path.string)
    }

    // MARK: transfers

    public func download(_ remote: RemotePath, to localURL: URL, offset: Int64, progress: ProgressHandler) async throws {
        guard connected, let handle else { throw RemoteError.notConnected }
        try checkName(remote.string)
        let fd = open(localURL.path, O_WRONLY | O_CREAT, 0o644)
        guard fd >= 0 else { throw RemoteError.localIO(String(cString: strerror(errno))) }
        defer { close(fd) }
        guard ftruncate(fd, off_t(offset)) == 0, lseek(fd, off_t(offset), SEEK_SET) >= 0 else {
            throw RemoteError.localIO(String(cString: strerror(errno)))
        }
        var req = CurlRequest(url: FTPURL.file(config, remote))
        req.quote = Self.utf8Quote
        req.isTransfer = true
        req.resumeFrom = offset
        let outcome: CurlOutcome = try await withoutActuallyEscaping(progress) { escaping in
            try await execute(req, handle: handle) { op in
                op.progressBase = offset
                op.onProgress = escaping
                op.onWrite = { buf in
                    var written = 0
                    while written < buf.count {
                        let n = write(fd, buf.baseAddress! + written, buf.count - written)
                        if n < 0 { if errno == EINTR { continue }; op.localError = String(cString: strerror(errno)); return false }
                        written += n
                    }
                    return true
                }
            }
        }
        if outcome.code != 0 { throw failure(outcome, operation: .download, path: remote.string) }
    }

    public func upload(_ localURL: URL, to remote: RemotePath, offset: Int64, progress: ProgressHandler) async throws {
        guard connected, let handle else { throw RemoteError.notConnected }
        try checkName(remote.string)
        let fd = open(localURL.path, O_RDONLY)
        guard fd >= 0 else { throw RemoteError.localIO(String(cString: strerror(errno))) }
        defer { close(fd) }
        var st = Darwin.stat()
        guard fstat(fd, &st) == 0 else { throw RemoteError.localIO(String(cString: strerror(errno))) }
        let size = Int64(st.st_size)
        guard offset <= size else { throw RemoteError.localIO(FTPStrings.offsetBeyondEnd) }
        guard lseek(fd, off_t(offset), SEEK_SET) >= 0 else { throw RemoteError.localIO(String(cString: strerror(errno))) }

        var req = CurlRequest(url: FTPURL.file(config, remote))
        req.quote = Self.utf8Quote
        req.isTransfer = true
        req.upload = true
        req.append = offset > 0
        req.inFileSize = size - offset
        let outcome: CurlOutcome = try await withoutActuallyEscaping(progress) { escaping in
            try await execute(req, handle: handle) { op in
                op.progressBase = offset
                op.onProgress = escaping
                op.onRead = { buf in
                    while true {
                        let n = read(fd, buf.baseAddress, buf.count)
                        if n < 0 { if errno == EINTR { continue }; op.localError = String(cString: strerror(errno)); return -1 }
                        return n
                    }
                }
            }
        }
        if outcome.code != 0 { throw failure(outcome, operation: .upload, path: remote.string) }
    }
}

/// Accumulates listing bytes from the curl write callback (single-threaded use on the connection queue).
private final class DataBox {
    var data = Data()
    func append(_ buf: UnsafeRawBufferPointer) { data.append(contentsOf: buf) }
}
