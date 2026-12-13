import Testing
import Foundation
@testable import NimboCore

/// Needs `Scripts/test-servers/start.sh` (or ftp_server.py) running and `NIMBO_IT=1`.
/// Ports: FTP 2121, FTPS explicit 2122, FTPS implicit 2990; user/password test/test; fixtures in the server root.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["NIMBO_IT"] == "1"))
struct FTPIntegrationTests {
    enum Mode: String, CaseIterable, CustomTestStringConvertible {
        case plain, explicit, implicit
        var testDescription: String { rawValue }
        var config: ConnectionConfig {
            switch self {
            case .plain: ConnectionConfig(kind: .ftp, host: "127.0.0.1", port: 2121, username: "test", password: "test")
            case .explicit: ConnectionConfig(kind: .ftps, host: "127.0.0.1", port: 2122, username: "test", password: "test",
                                             ftpsMode: .explicit, allowInvalidCertificates: true)
            case .implicit: ConnectionConfig(kind: .ftps, host: "127.0.0.1", port: 2990, username: "test", password: "test",
                                             ftpsMode: .implicit, allowInvalidCertificates: true)
            }
        }
    }

    final class Recorder: ProtocolLogger, @unchecked Sendable {   // lock-protected array
        private let lock = NSLock()
        private var items: [LogEntry] = []
        func log(_ entry: LogEntry) { lock.lock(); items.append(entry); lock.unlock() }
        var entries: [LogEntry] { lock.lock(); defer { lock.unlock() }; return items }
    }

    final class Progress: @unchecked Sendable {   // lock-protected array
        private let lock = NSLock()
        private var values: [Int64] = []
        func add(_ v: Int64) { lock.lock(); values.append(v); lock.unlock() }
        var all: [Int64] { lock.lock(); defer { lock.unlock() }; return values }
    }

    static func tempFile(bytes: Int) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("nimbo-it-\(UUID().uuidString)")
        var data = Data(count: bytes)
        data.withUnsafeMutableBytes { buf in for i in 0..<buf.count { buf[i] = UInt8(truncatingIfNeeded: i &* 31 &+ i >> 8) } }
        try data.write(to: url)
        return url
    }

    @Test(arguments: Mode.allCases)
    func fullRoundTrip(_ mode: Mode) async throws {
        let log = Recorder()
        let fs = FTPFileSystem(config: mode.config, logger: log)
        try await fs.connect()
        #expect(await fs.isConnected)
        let home = try await fs.homeDirectory()
        #expect(home == .root)

        // listing of the fixtures (names with accents and spaces)
        let names = try await fs.list(.root).map(\.name)
        #expect(names.contains("ñandú"))
        #expect(names.contains("archivo con espacios.txt"))
        #expect(try await fs.stat(.root.appending("hello.txt"))?.kind == .file)
        #expect(try await fs.stat(.root.appending("nada-\(UUID().uuidString)")) == nil)

        let base = RemotePath.root.appending("it ñ \(UUID().uuidString.prefix(8))")
        try await fs.createDirectory(base)
        defer { Task { try? await fs.removeDirectory(base) } }
        await #expect(throws: RemoteError.self) { try await fs.createDirectory(base) }

        // upload + absolute progress + download
        let size = 3_000_000
        let local = try Self.tempFile(bytes: size)
        defer { try? FileManager.default.removeItem(at: local) }
        let remote = base.appending("fichero con espacios.bin")
        let up = Progress()
        try await fs.upload(local, to: remote, offset: 0) { up.add($0) }
        #expect(up.all.last == Int64(size))
        #expect(try await fs.stat(remote)?.size == Int64(size))

        let dl = FileManager.default.temporaryDirectory.appendingPathComponent("nimbo-dl-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dl) }
        let down = Progress()
        try await fs.download(remote, to: dl, offset: 0) { down.add($0) }
        #expect(try Data(contentsOf: dl) == Data(contentsOf: local))
        #expect(down.all.last == Int64(size))
        #expect(zip(down.all, down.all.dropFirst()).allSatisfy { $0 <= $1 })

        // resume download from the middle of a truncated copy
        let half = size / 2
        try Data(contentsOf: local).prefix(half).write(to: dl)
        let resumed = Progress()
        try await fs.download(remote, to: dl, offset: Int64(half)) { resumed.add($0) }
        #expect(try Data(contentsOf: dl) == Data(contentsOf: local))
        #expect((resumed.all.first ?? 0) >= Int64(half))
        #expect(resumed.all.last == Int64(size))

        // resume upload: send the first third, then append the rest
        let third = size / 3
        let partial = try Self.tempFile(bytes: 1)
        try Data(contentsOf: local).prefix(third).write(to: partial)
        defer { try? FileManager.default.removeItem(at: partial) }
        let remote2 = base.appending("parcial.bin")
        try await fs.upload(partial, to: remote2, offset: 0) { _ in }
        let ru = Progress()
        try await fs.upload(local, to: remote2, offset: Int64(third)) { ru.add($0) }
        #expect(ru.all.last == Int64(size))
        #expect(try await fs.stat(remote2)?.size == Int64(size))
        let dl2 = dl.appendingPathExtension("2")
        defer { try? FileManager.default.removeItem(at: dl2) }
        try await fs.download(remote2, to: dl2, offset: 0) { _ in }
        #expect(try Data(contentsOf: dl2) == Data(contentsOf: local))

        // rename, chmod, delete
        let renamed = base.appending("renombrado ñ.bin")
        try await fs.rename(remote2, to: renamed)
        #expect(try await fs.stat(remote2) == nil)
        #expect(try await fs.stat(renamed) != nil)
        do {
            try await fs.setPermissions(renamed, mode: 0o600)
            #expect(try await fs.stat(renamed)?.permissions == 0o600)
        } catch RemoteError.unsupported {
            // server without SITE CHMOD is acceptable
        }
        try await fs.removeFile(renamed)
        try await fs.removeFile(remote)
        await #expect(throws: RemoteError.notFound(remote.string)) { try await fs.removeFile(remote) }
        await #expect(throws: RemoteError.notFound("/no/existe")) { _ = try await fs.list(RemotePath("/no/existe")) }
        try await fs.removeDirectory(base)
        #expect(try await fs.stat(base) == nil)

        // protocol log never leaks the password
        let commands = log.entries.filter { $0.kind == .command }.map(\.text)
        #expect(commands.contains { $0.hasPrefix("USER") })
        #expect(commands.contains("PASS ********"))
        #expect(!log.entries.contains { $0.text.contains("PASS test") })
        await fs.disconnect()
        #expect(await !fs.isConnected)
    }

    @Test(arguments: Mode.allCases)
    func cancellationStopsTransfer(_ mode: Mode) async throws {
        let fs = FTPFileSystem(config: mode.config, logger: NullProtocolLogger())
        try await fs.connect()
        let dl = FileManager.default.temporaryDirectory.appendingPathComponent("nimbo-cancel-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dl) }
        let task = Task { try await fs.download(RemotePath("/big_50MB.bin"), to: dl, offset: 0) { _ in } }
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()
        do { try await task.value; Issue.record("download finished before cancellation (fast machine?)") }
        catch { #expect(error as? RemoteError == .cancelled) }
    }

    @Test func wrongPasswordIsAuthenticationFailed() async throws {
        var cfg = Mode.plain.config
        cfg.password = "mal"
        let fs = FTPFileSystem(config: cfg, logger: NullProtocolLogger())
        await #expect(throws: RemoteError.authenticationFailed) { try await fs.connect() }
        #expect(await !fs.isConnected)
    }

    @Test func plainClientAgainstTLSOnlyServerFails() async throws {
        var cfg = Mode.explicit.config
        cfg.kind = .ftp   // no AUTH TLS although the server requires it
        let fs = FTPFileSystem(config: cfg, logger: NullProtocolLogger())
        await #expect(throws: RemoteError.self) { try await fs.connect() }
    }

    @Test func invalidCertificateRejectedByDefault() async throws {
        var cfg = Mode.explicit.config
        cfg.allowInvalidCertificates = false
        let fs = FTPFileSystem(config: cfg, logger: NullProtocolLogger())
        do { try await fs.connect(); Issue.record("should have failed") }
        catch { if case RemoteError.tlsFailure = error {} else { Issue.record("expected tlsFailure, got \(error)") } }
    }

    /// Needs a second server: `ftp_server.py --no-mlsd --port 2131 --explicit-port 2132 --implicit-port 2991`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["NIMBO_IT_NOMLSD"] == "1"))
    func listFallsBackToLIST() async throws {
        let log = Recorder()
        let cfg = ConnectionConfig(kind: .ftp, host: "127.0.0.1", port: 2131, username: "test", password: "test")
        let fs = FTPFileSystem(config: cfg, logger: log)
        try await fs.connect()
        let first = try await fs.list(.root)
        #expect(first.map(\.name).contains("ñandú"))
        #expect(first.contains { $0.name == "archivo con espacios.txt" && $0.kind == .file })
        #expect(first.first { $0.name == "ñandú" }?.kind == .directory)
        _ = try await fs.list(.root)
        let mlsdTries = log.entries.filter { $0.kind == .command && $0.text.hasPrefix("MLSD") }.count
        #expect(mlsdTries == 1, "MLSD must be attempted only once and cached as unsupported")
    }
}
