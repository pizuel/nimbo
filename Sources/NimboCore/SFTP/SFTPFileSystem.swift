import Foundation
import Darwin
import CLibSSH2

/// SFTP over libssh2 (static, with OpenSSL). One SSH session per instance, blocking mode: every call runs on
/// the actor's own serial queue so the cooperative thread pool is never blocked. Never use one instance for
/// two concurrent transfers (the transfer engine leases one connection per job).
public actor SFTPFileSystem: RemoteFileSystem {
    public nonisolated let config: ConnectionConfig
    private let hostKeys: any HostKeyVerifier
    private let knownHosts: KnownHostsStore
    private let logger: any ProtocolLogger

    private let queue = DispatchSerialQueue(label: "app.nimbo.client.sftp")
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private var conn: SSHSession?
    private var broken = false

    private static let bufferSize = 256 * 1024
    private static let operationTimeoutMs: Int = 60_000

    public init(config: ConnectionConfig, hostKeys: any HostKeyVerifier,
                knownHosts: KnownHostsStore, logger: any ProtocolLogger) {
        self.config = config
        self.hostKeys = hostKeys
        self.knownHosts = knownHosts
        self.logger = logger
    }

    public var isConnected: Bool { conn != nil && !broken }
    public var capabilities: RemoteCapabilities { [.chmod, .resumeDownload, .resumeUpload, .atomicRename, .symlinks] }

    // MARK: - Connection

    public func connect() async throws {
        if conn != nil { await disconnect() }
        broken = false
        let flag = CancellationFlag()
        try await withTaskCancellationHandler {
            try await performConnect(flag)
        } onCancel: {
            flag.cancel()
        }
    }

    public func disconnect() async {
        if conn != nil { log(.info, "SSH disconnect") }
        conn?.close()
        conn = nil
        broken = false
    }

    private func performConnect(_ flag: CancellationFlag) async throws {
        guard SSHGlobal.initialized else { throw RemoteError.connectionFailed(SFTPText.tr("sftp.initFailed", "No se pudo inicializar libssh2.")) }
        log(.info, "Connecting to \(config.host):\(config.port)")
        let fd = try SocketConnector.connect(host: config.host, port: config.port,
                                             timeout: config.connectTimeout, cancellation: flag)
        guard let raw = nimbo_session_init() else {
            Darwin.close(fd)
            throw RemoteError.connectionFailed(SFTPText.tr("sftp.initFailed", "No se pudo inicializar libssh2."))
        }
        let ssh = SSHSession(fd: fd, session: raw)
        var succeeded = false
        defer { if !succeeded { ssh.close() } }

        libssh2_session_set_blocking(raw, 1)
        libssh2_session_set_timeout(raw, Int(SocketConnector.milliseconds(config.connectTimeout)))
        if flag.isCancelled { throw RemoteError.cancelled }
        let rc = libssh2_session_handshake(raw, fd)
        guard rc == 0 else {
            let e = ssh.lastError()
            let err = SFTPErrorMapper.map(sessionError: rc, message: e.message)
            log(.error, "SSH handshake failed: \(e.message)")
            throw err
        }
        if let banner = libssh2_session_banner_get(raw) { log(.reply, "Server: \(String(cString: banner))") }

        try await verifyHostKey(ssh)
        if flag.isCancelled { throw RemoteError.cancelled }
        try authenticate(ssh)

        guard let sftp = libssh2_sftp_init(raw) else {
            let err = failure(ssh, path: "")
            log(.error, "SFTP subsystem failed: \(err.localizedDescription)")
            throw err
        }
        ssh.sftp = sftp
        libssh2_keepalive_config(raw, 1, 30)
        libssh2_session_set_timeout(raw, Self.operationTimeoutMs)
        conn = ssh
        succeeded = true
        log(.info, "SFTP session ready")
    }

    private func verifyHostKey(_ ssh: SSHSession) async throws {
        guard let raw = ssh.session else { throw RemoteError.notConnected }
        var length = 0
        var type: Int32 = 0
        guard libssh2_session_hostkey(raw, &length, &type) != nil,
              let hash = libssh2_hostkey_hash(raw, LIBSSH2_HOSTKEY_HASH_SHA256) else {
            throw RemoteError.connectionFailed(SFTPText.tr("sftp.noHostKey", "El servidor no presentó ninguna clave de host."))
        }
        let digest = hash.withMemoryRebound(to: UInt8.self, capacity: 32) { Array(UnsafeBufferPointer(start: $0, count: 32)) }
        let info = HostKeyInfo(host: config.host, port: config.port,
                               keyType: SSHFingerprint.keyTypeName(type),
                               fingerprintSHA256: SSHFingerprint.format(sha256: digest))
        log(.info, "Host key \(info.keyType) \(info.fingerprintSHA256)")

        let known = await knownHosts.fingerprint(host: config.host, port: config.port)
        if let known {
            guard known == info.fingerprintSHA256 else {
                log(.error, "HOST KEY CHANGED: expected \(known), received \(info.fingerprintSHA256)")
                throw RemoteError.hostKeyMismatch(expected: known, actual: info.fingerprintSHA256)
            }
            return
        }
        switch await hostKeys.verify(info, known: nil) {
        case .reject: throw RemoteError.hostKeyRejected
        case .trustOnce: break
        case .trustAndRemember: await knownHosts.remember(info)
        }
    }

    private enum AuthAttempt { case password, keyboardInteractive, publicKey }

    private func authenticate(_ ssh: SSHSession) throws {
        guard let raw = ssh.session else { throw RemoteError.notConnected }
        let user = config.username
        guard let listPtr = nimbo_userauth_list(raw, user) else {
            if libssh2_userauth_authenticated(raw) != 0 { log(.info, "Authenticated (none)"); return }
            let e = ssh.lastError()
            throw SFTPErrorMapper.map(sessionError: e.code, message: e.message)
        }
        let methods = Set(String(cString: listPtr).split(separator: ",").map(String.init))
        log(.reply, "Auth methods: \(methods.sorted().joined(separator: ","))")

        var attempts: [AuthAttempt] = []
        let hasKey = config.privateKeyURL != nil
        if config.sshAuth == .privateKey, hasKey { attempts.append(.publicKey) }
        if config.password != nil { attempts += [.password, .keyboardInteractive] }
        if config.sshAuth != .privateKey, hasKey { attempts.append(.publicKey) }

        for attempt in attempts {
            let rc: Int32
            switch attempt {
            case .password:
                guard methods.contains("password"), let pw = config.password else { continue }
                log(.command, "AUTH password for \(user)")
                rc = nimbo_userauth_password(raw, user, pw)
            case .keyboardInteractive:
                guard methods.contains("keyboard-interactive"), let pw = config.password else { continue }
                log(.command, "AUTH keyboard-interactive for \(user)")
                rc = nimbo_userauth_kbdint_password(raw, user, pw)
            case .publicKey:
                guard methods.contains("publickey"), let keyURL = config.privateKeyURL else { continue }
                log(.command, "AUTH publickey for \(user) (\(keyURL.lastPathComponent))")
                rc = nimbo_userauth_publickey_file(raw, user, keyURL.path, config.privateKeyPassphrase)
            }
            if rc == 0 { log(.reply, "Authenticated"); return }
            let e = ssh.lastError()
            let err = SFTPErrorMapper.map(sessionError: rc, message: e.message)
            log(.error, "Auth failed: \(e.message)")
            if err != .authenticationFailed { throw err }
        }
        throw RemoteError.authenticationFailed
    }

    // MARK: - Metadata operations

    public func homeDirectory() async throws -> RemotePath {
        let (ssh, sftp) = try ready()
        log(.command, "REALPATH .")
        var buffer = [CChar](repeating: 0, count: 4096)
        let n = nimbo_sftp_realpath(sftp, ".", &buffer, UInt32(buffer.count))
        guard n >= 0 else { throw failure(ssh, path: ".") }
        return RemotePath(SFTPAttributeDecoder.string(fromCBuffer: buffer))
    }

    public func list(_ path: RemotePath) async throws -> [FileEntry] {
        let (ssh, sftp) = try ready()
        log(.command, "READDIR \(path.string)")
        guard let dir = nimbo_sftp_opendir(sftp, path.string) else { throw failure(ssh, path: path.string) }
        defer { _ = nimbo_sftp_close(dir) }

        var entries: [FileEntry] = []
        var nameBuf = [CChar](repeating: 0, count: 4096)
        var longBuf = [CChar](repeating: 0, count: 4096)
        while true {
            if Task.isCancelled { throw RemoteError.cancelled }
            var attrs = LIBSSH2_SFTP_ATTRIBUTES()
            let n = libssh2_sftp_readdir_ex(dir, &nameBuf, nameBuf.count, &longBuf, longBuf.count, &attrs)
            if n == 0 { break }
            guard n > 0 else { throw failure(ssh, path: path.string) }
            let name = nameBuf.withUnsafeBytes { String(decoding: $0.prefix(Int(n)), as: UTF8.self) }
            if name == "." || name == ".." { continue }
            let long = SFTPAttributeDecoder.string(fromCBuffer: longBuf)
            let full = path.appending(name)
            var entry = makeEntry(path: full.string, name: name, attrs: attrs, longEntry: long)
            if entry.kind == .symlink { entry.symlinkTarget = readLink(sftp, full.string) }
            entries.append(entry)
        }
        log(.reply, "\(entries.count) entries")
        return entries
    }

    public func stat(_ path: RemotePath) async throws -> FileEntry? {
        let (ssh, sftp) = try ready()
        var attrs = LIBSSH2_SFTP_ATTRIBUTES()
        guard nimbo_sftp_lstat(sftp, path.string, &attrs) == 0 else {
            let err = failure(ssh, path: path.string)
            if case .notFound = err { return nil }
            throw err
        }
        var entry = makeEntry(path: path.string, name: path.name, attrs: attrs, longEntry: "")
        if entry.kind == .symlink {
            entry.symlinkTarget = readLink(sftp, path.string)
            var target = LIBSSH2_SFTP_ATTRIBUTES()
            if nimbo_sftp_stat(sftp, path.string, &target) == 0, target.flags & UInt(LIBSSH2_SFTP_ATTR_SIZE) != 0 {
                entry.size = Int64(clamping: target.filesize)
            }
        }
        return entry
    }

    public func createDirectory(_ path: RemotePath) async throws {
        let (ssh, sftp) = try ready()
        log(.command, "MKDIR \(path.string)")
        guard nimbo_sftp_mkdir(sftp, path.string, 0o755) == 0 else {
            let err = failure(ssh, path: path.string)
            // OpenSSH answers SSH_FX_FAILURE when the directory already exists.
            if case .protocolError = err, (try? statEntry(sftp, path.string)) != nil { throw RemoteError.alreadyExists(path.string) }
            throw err
        }
    }

    public func removeFile(_ path: RemotePath) async throws {
        let (ssh, sftp) = try ready()
        log(.command, "REMOVE \(path.string)")
        guard nimbo_sftp_unlink(sftp, path.string) == 0 else { throw failure(ssh, path: path.string) }
    }

    public func removeDirectory(_ path: RemotePath) async throws {
        let (ssh, sftp) = try ready()
        log(.command, "RMDIR \(path.string)")
        guard nimbo_sftp_rmdir(sftp, path.string) == 0 else {
            let err = failure(ssh, path: path.string)
            // OpenSSH answers SSH_FX_FAILURE for a non-empty directory.
            if case .protocolError = err, directoryHasChildren(sftp, path.string) { throw RemoteError.notEmpty(path.string) }
            throw err
        }
    }

    public func rename(_ from: RemotePath, to: RemotePath) async throws {
        let (ssh, sftp) = try ready()
        log(.command, "RENAME \(from.string) \(to.string)")
        if nimbo_sftp_rename(sftp, from.string, to.string, 1) == 0 { return }
        let firstError = failure(ssh, path: from.string)
        guard !isConnectionError(firstError), let existing = try? statEntry(sftp, to.string) else { throw firstError }
        // Destination exists and the server ignored the OVERWRITE flag (SFTP v3): replace files only.
        guard existing.kind != .directory, from != to else { throw RemoteError.alreadyExists(to.string) }
        if nimbo_sftp_posix_rename(sftp, from.string, to.string) == 0 { return }
        log(.info, "posix-rename unavailable, replacing by delete + rename")
        guard nimbo_sftp_unlink(sftp, to.string) == 0 else { throw failure(ssh, path: to.string) }
        guard nimbo_sftp_rename(sftp, from.string, to.string, 0) == 0 else { throw failure(ssh, path: from.string) }
    }

    public func setPermissions(_ path: RemotePath, mode: UInt16) async throws {
        let (ssh, sftp) = try ready()
        log(.command, "CHMOD \(String(mode, radix: 8)) \(path.string)")
        var attrs = LIBSSH2_SFTP_ATTRIBUTES()
        attrs.flags = UInt(LIBSSH2_SFTP_ATTR_PERMISSIONS)
        attrs.permissions = UInt(mode & 0o7777)
        guard nimbo_sftp_setstat(sftp, path.string, &attrs) == 0 else { throw failure(ssh, path: path.string) }
    }

    // MARK: - Transfers

    public func download(_ remote: RemotePath, to localURL: URL, offset: Int64, progress: ProgressHandler) async throws {
        let (ssh, sftp) = try ready()
        let flag = CancellationFlag()
        try await withTaskCancellationHandler {
            try performDownload(ssh, sftp, remote, localURL, offset, flag, progress)
        } onCancel: {
            flag.cancel()
        }
    }

    public func upload(_ localURL: URL, to remote: RemotePath, offset: Int64, progress: ProgressHandler) async throws {
        let (ssh, sftp) = try ready()
        let flag = CancellationFlag()
        try await withTaskCancellationHandler {
            try performUpload(ssh, sftp, localURL, remote, offset, flag, progress)
        } onCancel: {
            flag.cancel()
        }
    }

    private func performDownload(_ ssh: SSHSession, _ sftp: OpaquePointer, _ remote: RemotePath, _ localURL: URL,
                                 _ offset: Int64, _ flag: CancellationFlag, _ progress: ProgressHandler) throws {
        log(.command, "RETR \(remote.string) from \(offset)")
        let lfd = Darwin.open(localURL.path, O_WRONLY | O_CREAT, 0o644)
        guard lfd >= 0 else { throw RemoteError.localIO(Self.errnoText()) }
        defer { Darwin.close(lfd) }
        var st = Darwin.stat()
        if fstat(lfd, &st) == 0, Int64(st.st_size) < offset {
            throw RemoteError.localIO(SFTPText.tr("sftp.partialShort", "El archivo parcial es más corto que el punto de reanudación."))
        }
        guard ftruncate(lfd, off_t(offset)) == 0, lseek(lfd, off_t(offset), SEEK_SET) >= 0 else {
            throw RemoteError.localIO(Self.errnoText())
        }

        guard let file = nimbo_sftp_open(sftp, remote.string, UInt(LIBSSH2_FXF_READ), 0) else {
            throw failure(ssh, path: remote.string)
        }
        defer { _ = nimbo_sftp_close(file) }
        if offset > 0 { libssh2_sftp_seek64(file, UInt64(offset)) }

        let buffer = UnsafeMutablePointer<CChar>.allocate(capacity: Self.bufferSize)
        defer { buffer.deallocate() }
        var position = offset
        while true {
            if flag.isCancelled || Task.isCancelled { throw RemoteError.cancelled }
            let n = libssh2_sftp_read(file, buffer, Self.bufferSize)
            if n == 0 { break }
            guard n > 0 else { throw failure(ssh, path: remote.string) }
            var written = 0
            while written < n {
                let w = Darwin.write(lfd, buffer + written, n - written)
                if w < 0 { if errno == EINTR { continue }; throw RemoteError.localIO(Self.errnoText()) }
                written += w
            }
            position += Int64(n)
            progress(position)
        }
        log(.reply, "Downloaded \(position - offset) bytes")
    }

    private func performUpload(_ ssh: SSHSession, _ sftp: OpaquePointer, _ localURL: URL, _ remote: RemotePath,
                               _ offset: Int64, _ flag: CancellationFlag, _ progress: ProgressHandler) throws {
        log(.command, "STOR \(remote.string) from \(offset)")
        let lfd = Darwin.open(localURL.path, O_RDONLY)
        guard lfd >= 0 else { throw RemoteError.localIO(Self.errnoText()) }
        defer { Darwin.close(lfd) }
        guard lseek(lfd, off_t(offset), SEEK_SET) >= 0 else { throw RemoteError.localIO(Self.errnoText()) }

        var flags = UInt(LIBSSH2_FXF_WRITE | LIBSSH2_FXF_CREAT)
        if offset == 0 { flags |= UInt(LIBSSH2_FXF_TRUNC) }
        guard let opened = nimbo_sftp_open(sftp, remote.string, flags, 0o644) else {
            throw failure(ssh, path: remote.string)
        }
        var handle: OpaquePointer? = opened
        defer { if let handle { _ = nimbo_sftp_close(handle) } }
        if offset > 0 { libssh2_sftp_seek64(opened, UInt64(offset)) }

        let buffer = UnsafeMutablePointer<CChar>.allocate(capacity: Self.bufferSize)
        defer { buffer.deallocate() }
        var position = offset
        while true {
            if flag.isCancelled || Task.isCancelled { throw RemoteError.cancelled }
            let n = Darwin.read(lfd, buffer, Self.bufferSize)
            if n < 0 { if errno == EINTR { continue }; throw RemoteError.localIO(Self.errnoText()) }
            if n == 0 { break }
            var sent = 0
            while sent < n {
                if flag.isCancelled { throw RemoteError.cancelled }
                let w = libssh2_sftp_write(opened, buffer + sent, n - sent)
                guard w >= 0 else { throw failure(ssh, path: remote.string) }
                sent += w
            }
            position += Int64(n)
            progress(position)
        }
        handle = nil
        guard nimbo_sftp_close(opened) == 0 else { throw failure(ssh, path: remote.string) }
        log(.reply, "Uploaded \(position - offset) bytes")
    }

    // MARK: - Helpers

    private func ready() throws -> (SSHSession, OpaquePointer) {
        guard let ssh = conn, let sftp = ssh.sftp, !broken, let raw = ssh.session else { throw RemoteError.notConnected }
        var next: Int32 = 0
        _ = libssh2_keepalive_send(raw, &next)
        return (ssh, sftp)
    }

    /// Builds the `RemoteError` for the last failed libssh2 call and invalidates the session when it died.
    private func failure(_ ssh: SSHSession, path: String) -> RemoteError {
        let e = ssh.lastError()
        let err: RemoteError
        if e.code == LIBSSH2_ERROR_SFTP_PROTOCOL {
            err = SFTPErrorMapper.map(sftpStatus: ssh.sftpStatus(), path: path, message: e.message)
        } else {
            err = SFTPErrorMapper.map(sessionError: e.code, message: e.message)
        }
        if SFTPErrorMapper.invalidatesSession(err) { broken = true }
        log(.error, "\(err.localizedDescription)")
        return err
    }

    private func isConnectionError(_ error: RemoteError) -> Bool { SFTPErrorMapper.invalidatesSession(error) }

    private func makeEntry(path: String, name: String, attrs: LIBSSH2_SFTP_ATTRIBUTES, longEntry: String) -> FileEntry {
        let hasPerm = attrs.flags & UInt(LIBSSH2_SFTP_ATTR_PERMISSIONS) != 0
        let kind = hasPerm ? SFTPAttributeDecoder.kind(forMode: attrs.permissions) : .other
        var entry = FileEntry(path: path, name: name, kind: kind)
        if attrs.flags & UInt(LIBSSH2_SFTP_ATTR_SIZE) != 0 { entry.size = Int64(clamping: attrs.filesize) }
        if attrs.flags & UInt(LIBSSH2_SFTP_ATTR_ACMODTIME) != 0 { entry.modified = Date(timeIntervalSince1970: TimeInterval(attrs.mtime)) }
        if hasPerm { entry.permissions = UInt16(attrs.permissions & 0o7777) }
        if let og = SFTPAttributeDecoder.ownerGroup(fromLongEntry: longEntry) {
            entry.owner = og.owner
            entry.group = og.group
        } else if attrs.flags & UInt(LIBSSH2_SFTP_ATTR_UIDGID) != 0 {
            entry.owner = String(attrs.uid)
            entry.group = String(attrs.gid)
        }
        return entry
    }

    private func statEntry(_ sftp: OpaquePointer, _ path: String) throws -> FileEntry {
        var attrs = LIBSSH2_SFTP_ATTRIBUTES()
        guard nimbo_sftp_lstat(sftp, path, &attrs) == 0 else { throw RemoteError.notFound(path) }
        return makeEntry(path: path, name: RemotePath(path).name, attrs: attrs, longEntry: "")
    }

    private func readLink(_ sftp: OpaquePointer, _ path: String) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        let n = nimbo_sftp_readlink(sftp, path, &buffer, UInt32(buffer.count))
        return n >= 0 ? SFTPAttributeDecoder.string(fromCBuffer: buffer) : nil
    }

    private func directoryHasChildren(_ sftp: OpaquePointer, _ path: String) -> Bool {
        guard let dir = nimbo_sftp_opendir(sftp, path) else { return false }
        defer { _ = nimbo_sftp_close(dir) }
        var nameBuf = [CChar](repeating: 0, count: 4096)
        while true {
            var attrs = LIBSSH2_SFTP_ATTRIBUTES()
            let n = libssh2_sftp_readdir_ex(dir, &nameBuf, nameBuf.count, nil, 0, &attrs)
            if n <= 0 { return false }
            let name = nameBuf.withUnsafeBytes { String(decoding: $0.prefix(Int(n)), as: UTF8.self) }
            if name != "." && name != ".." { return true }
        }
    }

    private static func errnoText() -> String { String(cString: strerror(errno)) }

    private func log(_ kind: LogEntry.Kind, _ text: String) {
        logger.log(LogEntry(connection: config.poolKey, kind: kind, text: text))
    }
}
