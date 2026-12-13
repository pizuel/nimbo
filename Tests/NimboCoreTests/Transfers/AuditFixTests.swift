import Darwin
import Foundation
import Testing
@testable import NimboCore

private func isQuarantined(_ url: URL) -> Bool {
    getxattr(url.path, "com.apple.quarantine", nil, 0, 0, 0) >= 0
}

/// Cancelling an upload must never delete a file that was on the server before the upload began.
@Suite struct CancelKeepsExistingRemoteTests {
    private func startUpload(_ policy: ConflictPolicy, existing: Data) async throws -> (Harness, UUID) {
        var settings = Harness.fastSettings()
        settings.defaultConflictPolicy = policy
        let h = try await Harness(settings: settings)
        h.server.putFile("/u.bin", data: existing, modified: Date().addingTimeInterval(-86_400))
        let src = try h.write("u.bin", Harness.payload(600_000))
        h.server.setBytesPerSecond(200_000)
        let b = await h.queue.enqueue([h.request(.upload, local: src, remote: "/u.bin")])
        _ = await h.observer.waitUntil { $0.values.contains { $0.batchID == b && $0.state == .running && $0.transferredBytes > existing.count } }
        let id = try #require(await h.observer.files(batch: b).first?.id)
        return (h, id)
    }

    @Test(arguments: [ConflictPolicy.overwrite, .resume])
    func cancelWhileRunning(policy: ConflictPolicy) async throws {
        let (h, id) = try await startUpload(policy, existing: Data(Harness.payload(600_000).prefix(100_000)))
        defer { h.cleanup() }
        await h.queue.cancel([id])
        await waitState(h, id, .cancelled)
        #expect(h.server.exists("/u.bin"))
    }

    @Test func cancelWhilePaused() async throws {
        let (h, id) = try await startUpload(.resume, existing: Data(Harness.payload(600_000).prefix(100_000)))
        defer { h.cleanup() }
        await h.queue.pause([id])
        await waitState(h, id, .paused)
        await h.queue.cancel([id])
        await waitState(h, id, .cancelled)
        try await Task.sleep(for: .milliseconds(200))   // the removal, if any, runs in its own task
        #expect(h.server.exists("/u.bin"))
    }
}

/// Downloads carry the quarantine attribute so Gatekeeper checks them like browser downloads.
@Suite struct DownloadQuarantineTests {
    @Test func newAndOverwrittenFilesAreQuarantined() async throws {
        var settings = Harness.fastSettings()
        settings.defaultConflictPolicy = .overwrite
        let h = try await Harness(settings: settings)
        defer { h.cleanup() }
        h.server.putFile("/run.command", data: Data("echo hi".utf8))
        let fresh = h.tmp.appending(path: "fresh.command")
        let old = try h.write("old.command", Data("previous".utf8))
        let b = await h.queue.enqueue([h.request(.download, local: fresh, remote: "/run.command"),
                                       h.request(.download, local: old, remote: "/run.command")])
        await waitBatchDone(h, b, count: 2)
        #expect(isQuarantined(fresh))
        #expect(isQuarantined(old))
    }

    @Test func foldersCreatedByADownloadAreQuarantinedButNotExistingOnes() async throws {
        let h = try await Harness()
        defer { h.cleanup() }
        h.server.putFile("/pkg/Tool.app/Contents/MacOS/tool", data: Data("x".utf8))
        let root = h.tmp.appending(path: "pkg")
        let b = await h.queue.enqueue([h.request(.download, local: root, remote: "/pkg", folder: true)])
        await waitBatchDone(h, b)
        #expect(isQuarantined(root.appending(path: "Tool.app")))
        #expect(isQuarantined(root.appending(path: "Tool.app/Contents/MacOS/tool")))
        #expect(!isQuarantined(h.tmp))
    }
}

/// Sizes come from the server: adding them must never trap.
@Suite struct HugeSizeTests {
    @Test func groupTotalsDoNotOverflow() {
        var agg = GroupAggregate()
        for _ in 0..<2 {
            let s = TransferSnapshot(batchID: UUID(), siteID: UUID(), siteName: "x", direction: .download,
                                     localURL: URL(fileURLWithPath: "/tmp/x"), remotePath: RemotePath("/x"),
                                     displayName: "x", isDirectory: false, totalBytes: Int64.max)
            agg.add(s)
        }
        #expect(agg.total > 0)
    }

    @Test func oversizedLengthInImportedRemoteDirIsRejected() {
        #expect(FileZillaImporter.parseRemoteDir("1 0 9223372036854775807 a") == nil)
    }
}

/// `sites.json.bak` must not keep secrets the user removed or re-protected.
@Suite struct BackupSecretsTests {
    private func backup(_ dir: URL) throws -> String {
        try String(contentsOf: dir.appending(path: "sites.json.bak"), encoding: .utf8)
    }

    @Test func deletingASiteRemovesItsPasswordFromTheBackup() async throws {
        let tmp = try makeTempDir(); defer { try? FileManager.default.removeItem(at: tmp) }
        let store = SiteStore(directory: tmp)
        var s = fixedSite("x", .ftp, "h")
        s.password = StoredSecret(scheme: .plain, value: "marker-deleted")
        try await store.save([s])
        try await store.save([])
        #expect(!(try backup(tmp)).contains("marker-deleted"))
    }

    @Test func turningObfuscationOnRemovesPlainTextFromTheBackup() async throws {
        let tmp = try makeTempDir(); defer { try? FileManager.default.removeItem(at: tmp) }
        let store = SiteStore(directory: tmp)
        var s = fixedSite("x", .ftp, "h")
        s.password = StoredSecret(scheme: .plain, value: "marker-plain")
        try await store.save([s])
        s.password = try await store.seal("marker-plain", obfuscate: true)
        try await store.save([s])
        #expect(!(try backup(tmp)).contains("marker-plain"))
    }
}

@Suite struct ServerValueTests {
    @Test func fileSizesAreKeptInASaneRange() {
        #expect(FileEntry(path: "/a", name: "a", kind: .file, size: -5).size == 0)
        var e = FileEntry(path: "/a", name: "a", kind: .file, size: Int64.max)
        #expect(e.size == FileEntry.maxSize)
        e.size = Int64.max
        #expect(e.size == FileEntry.maxSize)
        #expect(Int64.max.addingClamped(1) == Int64.max)
    }

    @Test func onlyPlainFTPSendsCredentialsInClear() {
        #expect(TransferProtocol.ftp.sendsCredentialsInClear)
        #expect(!TransferProtocol.ftps.sendsCredentialsInClear)
        #expect(!TransferProtocol.sftp.sendsCredentialsInClear)
    }
}
