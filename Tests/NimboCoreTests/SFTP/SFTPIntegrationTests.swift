import Testing
import Foundation
@testable import NimboCore

/// Needs `Scripts/test-servers/start.sh` (SFTP on 127.0.0.1:2222) and `NIMBO_IT=1`.
private final class RecordingVerifier: HostKeyVerifier, @unchecked Sendable {
    // Invariant: all mutable state is guarded by `lock`.
    private let lock = NSLock()
    private var _calls: [(HostKeyInfo, String?)] = []
    let decision: HostKeyDecision
    init(_ decision: HostKeyDecision) { self.decision = decision }
    var calls: [(HostKeyInfo, String?)] { lock.withLock { _calls } }
    func verify(_ key: HostKeyInfo, known: String?) async -> HostKeyDecision {
        lock.withLock { _calls.append((key, known)) }
        return decision
    }
}

private func projectRoot() -> URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
}

private func makeFS(password: String? = "test", key: Bool = false, verifier: any HostKeyVerifier = AcceptAll(),
                    store: KnownHostsStore? = nil) -> SFTPFileSystem {
    let cfg = ConnectionConfig(kind: .sftp, host: "127.0.0.1", port: 2222, username: "test",
                               password: password, sshAuth: key ? .privateKey : .password,
                               privateKeyURL: key ? projectRoot().appending(path: ".testenv/keys/test_ed25519") : nil,
                               connectTimeout: .seconds(10))
    let hosts = store ?? KnownHostsStore(directory: FileManager.default.temporaryDirectory.appending(path: "nimbo-kh-\(UUID().uuidString)"))
    return SFTPFileSystem(config: cfg, hostKeys: verifier, knownHosts: hosts, logger: NullProtocolLogger())
}

private let itEnabled = ProcessInfo.processInfo.environment["NIMBO_IT"] == "1"

@Suite("SFTP integration", .serialized, .enabled(if: itEnabled))
struct SFTPIntegrationTests {
    @Test func hostKeyFlow() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "nimbo-kh-\(UUID().uuidString)")
        let store = KnownHostsStore(directory: dir)
        let v1 = RecordingVerifier(.trustAndRemember)
        let fs1 = makeFS(verifier: v1, store: store)
        try await fs1.connect()
        #expect(v1.calls.count == 1)
        #expect(v1.calls[0].1 == nil)
        let fp = v1.calls[0].0.fingerprintSHA256
        #expect(fp.hasPrefix("SHA256:"))
        #expect(v1.calls[0].0.keyType == "ssh-ed25519")
        #expect(await store.fingerprint(host: "127.0.0.1", port: 2222) == fp)
        await fs1.disconnect()

        // Known and equal: no prompt.
        let v2 = RecordingVerifier(.reject)
        let fs2 = makeFS(verifier: v2, store: store)
        try await fs2.connect()
        #expect(v2.calls.isEmpty)
        await fs2.disconnect()

        // Known but different: mismatch.
        await store.remember(HostKeyInfo(host: "127.0.0.1", port: 2222, keyType: "ssh-ed25519", fingerprintSHA256: "SHA256:AAAA"))
        let fs3 = makeFS(verifier: v2, store: store)
        await #expect(throws: RemoteError.hostKeyMismatch(expected: "SHA256:AAAA", actual: fp)) { try await fs3.connect() }
        #expect(await fs3.isConnected == false)

        // Unknown and rejected.
        let fs4 = makeFS(verifier: RecordingVerifier(.reject))
        await #expect(throws: RemoteError.hostKeyRejected) { try await fs4.connect() }
    }

    @Test func authentication() async throws {
        let bad = makeFS(password: "wrong")
        await #expect(throws: RemoteError.authenticationFailed) { try await bad.connect() }
        let pw = makeFS()
        try await pw.connect()
        #expect(await pw.isConnected)
        await pw.disconnect()
        let key = makeFS(password: nil, key: true)
        try await key.connect()
        #expect(await key.isConnected)
        await key.disconnect()
        #expect(await key.isConnected == false)
    }

    @Test func browseAndModify() async throws {
        let fs = makeFS()
        try await fs.connect()
        defer { Task { await fs.disconnect() } }

        #expect(try await fs.homeDirectory() == .root)
        let entries = try await fs.list(.root)
        let names = Set(entries.map(\.name))
        #expect(names.isSuperset(of: ["hello.txt", "ñandú", "archivo con espacios.txt", "big_50MB.bin"]))
        let hello = try #require(entries.first { $0.name == "hello.txt" })
        #expect(hello.kind == .file && hello.size == 11 && hello.owner != nil && hello.permissions != nil && hello.modified != nil)
        #expect(entries.first { $0.name == "ñandú" }?.kind == .directory)
        #expect(try await fs.list(RemotePath("/ñandú")).map(\.name) == ["canción.txt"])
        #expect(try await fs.stat(RemotePath("/nope")) == nil)
        await #expect(throws: RemoteError.notFound("/nope")) { try await fs.list(RemotePath("/nope")) }

        let base = RemotePath("/it-\(UUID().uuidString)")
        try await fs.createDirectory(base)
        await #expect(throws: RemoteError.alreadyExists(base.string)) { try await fs.createDirectory(base) }

        // upload + download round trip, 3 MB
        let tmp = FileManager.default.temporaryDirectory.appending(path: "nimbo-it-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let data = Data((0..<(3 * 1024 * 1024 + 123)).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ ($0 >> 8)) })
        let src = tmp.appending(path: "src.bin")
        try data.write(to: src)
        let remote = base.appending("fichero con ñ.bin")
        let last = Counter()
        try await fs.upload(src, to: remote, offset: 0) { last.set($0) }
        #expect(last.value == Int64(data.count))
        #expect(try await fs.stat(remote)?.size == Int64(data.count))

        let dst = tmp.appending(path: "dst.bin")
        try await fs.download(remote, to: dst, offset: 0) { last.set($0) }
        #expect(try Data(contentsOf: dst) == data)
        #expect(last.value == Int64(data.count))

        // resume download from 1 MB (truncates the local file to the offset first)
        let partial = Data(data.prefix(1_048_576))
        try partial.write(to: dst)
        try await fs.download(remote, to: dst, offset: 1_048_576) { last.set($0) }
        #expect(try Data(contentsOf: dst) == data)
        #expect(last.value == Int64(data.count))   // ABSOLUTE position

        // resume upload: remote holds the first 1 MB, upload the rest
        let remote2 = base.appending("resume.bin")
        let head = tmp.appending(path: "head.bin")
        try partial.write(to: head)
        try await fs.upload(head, to: remote2, offset: 0) { _ in }
        try await fs.upload(src, to: remote2, offset: 1_048_576) { last.set($0) }
        #expect(last.value == Int64(data.count))
        let back = tmp.appending(path: "back.bin")
        try await fs.download(remote2, to: back, offset: 0) { _ in }
        #expect(try Data(contentsOf: back) == data)

        // rename (plain, then over an existing file) and chmod
        let renamed = base.appending("renamed.bin")
        try await fs.rename(remote2, to: renamed)
        #expect(try await fs.stat(remote2) == nil)
        try await fs.rename(renamed, to: remote)   // overwrites
        #expect(try await fs.stat(renamed) == nil)
        try await fs.setPermissions(remote, mode: 0o600)
        #expect(try await fs.stat(remote)?.permissions == 0o600)

        // non-empty directory, then cleanup
        await #expect(throws: RemoteError.notEmpty(base.string)) { try await fs.removeDirectory(base) }
        try await fs.removeFile(remote)
        try await fs.removeDirectory(base)
        #expect(try await fs.stat(base) == nil)
    }

    @Test func cancelDuringDownload() async throws {
        let fs = makeFS()
        try await fs.connect()
        defer { Task { await fs.disconnect() } }
        let dst = FileManager.default.temporaryDirectory.appending(path: "nimbo-cancel-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: dst) }
        let task = Task {
            try await fs.download(RemotePath("/big_50MB.bin"), to: dst, offset: 0) { _ in }
        }
        try await Task.sleep(for: .milliseconds(30))
        task.cancel()
        await #expect(throws: RemoteError.cancelled) { try await task.value }
        let size = (try? FileManager.default.attributesOfItem(atPath: dst.path)[.size] as? Int64) ?? 0
        #expect(size < 52_428_800)
    }
}

private final class Counter: Sendable {
    // Written from the SFTP executor, read after the awaited call returns.
    private let lock = NSLock()
    nonisolated(unsafe) private var v: Int64 = 0
    func set(_ x: Int64) { lock.withLock { v = x } }
    var value: Int64 { lock.withLock { v } }
}
