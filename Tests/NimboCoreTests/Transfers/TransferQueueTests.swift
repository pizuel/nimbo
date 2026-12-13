import Foundation
import Testing
@testable import NimboCore

@Suite struct TransferQueueTests {
    // MARK: Basics

    @Test func firstEventIsSnapshotAndSingleUploadDownload() async throws {
        let h = try await Harness()
        defer { h.cleanup() }
        #expect(await h.observer.firstWasSnapshot)
        let data = Harness.payload(200_000)
        let src = try h.write("a.bin", data)
        let batch = await h.queue.enqueue([h.request(.upload, local: src, remote: "/a.bin")])
        await waitBatchDone(h, batch)
        let up = await h.observer.files(batch: batch)
        #expect(up.count == 1)
        #expect(up[0].state == .completed)
        #expect(up[0].transferredBytes == 200_000 && up[0].totalBytes == 200_000)
        #expect(h.server.fileData("/a.bin") == data)

        let dst = h.tmp.appending(path: "out/a.bin")
        let b2 = await h.queue.enqueue([h.request(.download, local: dst, remote: "/a.bin")])
        await waitBatchDone(h, b2)
        #expect(try Data(contentsOf: dst) == data)
        #expect(!FileManager.default.fileExists(atPath: TransferNaming.partialURL(for: dst).path))
    }

    @Test func downloadAppliesRemoteModificationDate() async throws {
        let h = try await Harness()
        defer { h.cleanup() }
        let when = Date(timeIntervalSince1970: 1_600_000_000)
        h.server.putFile("/d.txt", data: Data("x".utf8), modified: when)
        let dst = h.tmp.appending(path: "d.txt")
        let b = await h.queue.enqueue([h.request(.download, local: dst, remote: "/d.txt")])
        await waitBatchDone(h, b)
        let m = try FileManager.default.attributesOfItem(atPath: dst.path)[.modificationDate] as? Date
        #expect(abs((m ?? .distantPast).timeIntervalSince(when)) < 1)
    }

    @Test func missingSourceFails() async throws {
        let h = try await Harness()
        defer { h.cleanup() }
        let b = await h.queue.enqueue([h.request(.download, local: h.tmp.appending(path: "n"), remote: "/nope")])
        await waitBatchDone(h, b)
        let s = await h.observer.files(batch: b)[0]
        #expect(s.state == .failed(.notFound("/nope")))
    }

    // MARK: Concurrency

    @Test func concurrencyLimitIsRespected() async throws {
        var settings = Harness.fastSettings()
        settings.maxConcurrent = 2
        let h = try await Harness(settings: settings)
        defer { h.cleanup() }
        h.server.setBytesPerSecond(1_000_000)
        var reqs: [TransferRequest] = []
        for i in 0..<6 {
            let f = try h.write("f\(i).bin", Harness.payload(200_000, seed: i))
            reqs.append(h.request(.upload, local: f, remote: "/f\(i).bin"))
        }
        let batch = await h.queue.enqueue(reqs)
        await waitBatchDone(h, batch, count: 6)
        let hist = await h.observer.history
        // replay the history to find the peak number of active jobs
        var state: [UUID: TransferState] = [:]
        var peak = 0
        for upsert in hist {
            for s in upsert { state[s.id] = s.state }
            peak = max(peak, state.values.filter { $0.isActive }.count)
        }
        #expect(peak == 2)
        #expect(h.counter.created.load(ordering: .relaxed) <= 2)
        for i in 0..<6 { #expect(h.server.fileData("/f\(i).bin") == Harness.payload(200_000, seed: i)) }
    }

    // MARK: Pause / resume / cancel

    @Test func pauseKeepsPartialAndResumeContinuesFromOffset() async throws {
        let h = try await Harness()
        defer { h.cleanup() }
        let data = Harness.payload(600_000)
        h.server.putFile("/big.bin", data: data)
        h.server.setBytesPerSecond(200_000)
        let dst = h.tmp.appending(path: "big.bin")
        let batch = await h.queue.enqueue([h.request(.download, local: dst, remote: "/big.bin")])
        let id = await h.observer.waitUntil { $0.values.contains { $0.batchID == batch && $0.state == .running && $0.transferredBytes > 0 } }
        #expect(id)
        let jobID = try #require(await h.observer.files(batch: batch).first?.id)
        await h.queue.pause([jobID])
        await waitState(h, jobID, .paused)
        let partial = TransferNaming.partialURL(for: dst)
        let size = (try FileManager.default.attributesOfItem(atPath: partial.path)[.size] as? Int64) ?? 0
        #expect(size > 0 && size < 600_000)
        #expect(!FileManager.default.fileExists(atPath: dst.path))

        h.server.setBytesPerSecond(nil)
        await h.queue.resume([jobID])
        await waitState(h, jobID, .completed)
        #expect(try Data(contentsOf: dst) == data)
        #expect(h.logger.commands.contains("RETR /big.bin @\(size)"))
    }

    @Test func uploadPauseResumeUsesRemoteSizeAsOffset() async throws {
        let h = try await Harness()
        defer { h.cleanup() }
        let data = Harness.payload(600_000)
        let src = try h.write("u.bin", data)
        h.server.setBytesPerSecond(200_000)
        let batch = await h.queue.enqueue([h.request(.upload, local: src, remote: "/u.bin")])
        _ = await h.observer.waitUntil { $0.values.contains { $0.batchID == batch && $0.state == .running && $0.transferredBytes > 0 } }
        let jobID = try #require(await h.observer.files(batch: batch).first?.id)
        await h.queue.pause([jobID])
        await waitState(h, jobID, .paused)
        let partial = Int64(h.server.fileData("/u.bin")?.count ?? 0)
        #expect(partial > 0 && partial < 600_000)
        h.server.setBytesPerSecond(nil)
        await h.queue.resume([jobID])
        await waitState(h, jobID, .completed)
        #expect(h.server.fileData("/u.bin") == data)
        #expect(h.logger.commands.contains("STOR /u.bin @\(partial)"))
    }

    @Test func cancelDeletesPartialDownload() async throws {
        let h = try await Harness()
        defer { h.cleanup() }
        h.server.putFile("/big.bin", data: Harness.payload(600_000))
        h.server.setBytesPerSecond(200_000)
        let dst = h.tmp.appending(path: "big.bin")
        let batch = await h.queue.enqueue([h.request(.download, local: dst, remote: "/big.bin")])
        _ = await h.observer.waitUntil { $0.values.contains { $0.batchID == batch && $0.state == .running && $0.transferredBytes > 0 } }
        let jobID = try #require(await h.observer.files(batch: batch).first?.id)
        await h.queue.cancel([jobID])
        await waitState(h, jobID, .cancelled)
        #expect(!FileManager.default.fileExists(atPath: TransferNaming.partialURL(for: dst).path))
        #expect(!FileManager.default.fileExists(atPath: dst.path))
    }

    @Test func cancelRemovesPartialUpload() async throws {
        let h = try await Harness()
        defer { h.cleanup() }
        let src = try h.write("u.bin", Harness.payload(600_000))
        h.server.setBytesPerSecond(200_000)
        let batch = await h.queue.enqueue([h.request(.upload, local: src, remote: "/u.bin")])
        _ = await h.observer.waitUntil { $0.values.contains { $0.batchID == batch && $0.state == .running && $0.transferredBytes > 0 } }
        let jobID = try #require(await h.observer.files(batch: batch).first?.id)
        await h.queue.cancel([jobID])
        await waitState(h, jobID, .cancelled)
        #expect(!h.server.exists("/u.bin"))
    }

    @Test func pauseAllAndResumeAllOnQueuedJobs() async throws {
        var settings = Harness.fastSettings()
        settings.maxConcurrent = 1
        let h = try await Harness(settings: settings)
        defer { h.cleanup() }
        h.server.setBytesPerSecond(200_000)
        var reqs: [TransferRequest] = []
        for i in 0..<3 {
            reqs.append(h.request(.upload, local: try h.write("p\(i)", Harness.payload(100_000)), remote: "/p\(i)"))
        }
        let batch = await h.queue.enqueue(reqs)
        _ = await h.observer.waitUntil { $0.values.contains { $0.batchID == batch && $0.state == .running } }
        await h.queue.pauseAll()
        let ok = await h.observer.waitUntil { $0.values.filter { $0.batchID == batch }.allSatisfy { $0.state == .paused } }
        #expect(ok)
        h.server.setBytesPerSecond(nil)
        await h.queue.resumeAll()
        await waitBatchDone(h, batch)
        #expect(await h.observer.files(batch: batch).allSatisfy { $0.state == .completed })
    }

    // MARK: Retry

    @Test func transientFailuresAreRetriedWithBackoff() async throws {
        let h = try await Harness()
        defer { h.cleanup() }
        h.server.putFile("/t.txt", data: Data("hello".utf8))
        h.server.setTransientFailures(2)
        let b = await h.queue.enqueue([h.request(.download, local: h.tmp.appending(path: "t.txt"), remote: "/t.txt")])
        await waitBatchDone(h, b)
        let s = await h.observer.files(batch: b)[0]
        #expect(s.state == .completed)
        #expect(s.attempt == 2)
    }

    @Test func retriesExhaustedThenManualRetryResetsCounter() async throws {
        var settings = Harness.fastSettings()
        settings.maxRetries = 1
        let h = try await Harness(settings: settings)
        defer { h.cleanup() }
        h.server.putFile("/t.txt", data: Data("hello".utf8))
        h.server.setTransientFailures(10)
        let b = await h.queue.enqueue([h.request(.download, local: h.tmp.appending(path: "t.txt"), remote: "/t.txt")])
        await waitBatchDone(h, b)
        let s = await h.observer.files(batch: b)[0]
        guard case .failed(let e) = s.state else { Issue.record("expected failed, got \(s.state)"); return }
        #expect(e.isTransient)
        #expect(s.attempt == 1)
        h.server.setTransientFailures(0)
        await h.queue.retry([s.id])
        await waitState(h, s.id, .completed)
        #expect(await h.observer.snapshot(s.id)?.attempt == 0)
    }

    @Test func nonTransientErrorIsNotRetried() async throws {
        let h = try await Harness()
        defer { h.cleanup() }
        let b = await h.queue.enqueue([h.request(.upload, local: h.tmp.appending(path: "ghost"), remote: "/ghost")])
        await waitBatchDone(h, b)
        let s = await h.observer.files(batch: b)[0]
        guard case .failed(.localIO) = s.state else { Issue.record("got \(s.state)"); return }
        #expect(s.attempt == 0)
    }

    @Test func failAfterBytesDownloadResumesFromPartial() async throws {
        let h = try await Harness()
        defer { h.cleanup() }
        let data = Harness.payload(300_000)
        h.server.putFile("/f.bin", data: data)
        h.server.setFailAfterBytes(100_000)
        let dst = h.tmp.appending(path: "f.bin")
        let b = await h.queue.enqueue([h.request(.download, local: dst, remote: "/f.bin")])
        await waitBatchDone(h, b)
        let s = await h.observer.files(batch: b)[0]
        #expect(s.state == .completed && s.attempt == 1)
        #expect(try Data(contentsOf: dst) == data)
        #expect(h.logger.commands.contains("RETR /f.bin @100000"))
    }

    @Test func failAfterBytesUploadResumesFromRemoteSize() async throws {
        let h = try await Harness()
        defer { h.cleanup() }
        let data = Harness.payload(300_000)
        let src = try h.write("f.bin", data)
        h.server.setFailAfterBytes(100_000)
        let b = await h.queue.enqueue([h.request(.upload, local: src, remote: "/f.bin")])
        await waitBatchDone(h, b)
        #expect(await h.observer.files(batch: b)[0].state == .completed)
        #expect(h.server.fileData("/f.bin") == data)
        #expect(h.logger.commands.contains("STOR /f.bin @100000"))
    }

    // MARK: Conflicts (download side)

    private func conflictDownload(policy: ConflictPolicy, resolver: StubResolver = StubResolver(),
                                  remoteAge: TimeInterval = 0, localData: Data = Data("old local".utf8),
                                  remoteData: Data = Data("new remote content".utf8)) async throws -> (Harness, URL, TransferSnapshot) {
        var settings = Harness.fastSettings()
        settings.defaultConflictPolicy = policy
        let h = try await Harness(settings: settings, resolver: resolver)
        h.server.putFile("/c.txt", data: remoteData, modified: Date().addingTimeInterval(remoteAge))
        let dst = try h.write("c.txt", localData)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3600)], ofItemAtPath: dst.path)
        let b = await h.queue.enqueue([h.request(.download, local: dst, remote: "/c.txt")])
        await waitBatchDone(h, b)
        return (h, dst, await h.observer.files(batch: b)[0])
    }

    @Test func downloadConflictOverwrite() async throws {
        let (h, dst, s) = try await conflictDownload(policy: .overwrite)
        defer { h.cleanup() }
        #expect(s.state == .completed)
        #expect(try String(contentsOf: dst, encoding: .utf8) == "new remote content")
    }

    @Test func downloadConflictSkip() async throws {
        let (h, dst, s) = try await conflictDownload(policy: .skip)
        defer { h.cleanup() }
        #expect(s.state == .skipped)
        #expect(try String(contentsOf: dst, encoding: .utf8) == "old local")
    }

    @Test func downloadConflictRename() async throws {
        let (h, dst, s) = try await conflictDownload(policy: .rename)
        defer { h.cleanup() }
        #expect(s.state == .completed)
        #expect(s.displayName == "c (2).txt")
        #expect(try String(contentsOf: dst, encoding: .utf8) == "old local")
        #expect(try String(contentsOf: h.tmp.appending(path: "c (2).txt"), encoding: .utf8) == "new remote content")
    }

    @Test func downloadConflictResumeAppendsMissingTail() async throws {
        let full = Harness.payload(300_000)
        let (h, dst, s) = try await conflictDownload(policy: .resume, localData: full.prefix(120_000), remoteData: full)
        defer { h.cleanup() }
        #expect(s.state == .completed)
        #expect(try Data(contentsOf: dst) == full)
        #expect(h.logger.commands.contains("RETR /c.txt @120000"))
    }

    @Test func downloadConflictResumeSameSizeIsSkipped() async throws {
        let full = Harness.payload(1000)
        let (h, _, s) = try await conflictDownload(policy: .resume, localData: full, remoteData: full)
        defer { h.cleanup() }
        #expect(s.state == .skipped)
    }

    @Test func downloadConflictOverwriteIfNewer() async throws {
        let (h1, d1, s1) = try await conflictDownload(policy: .overwriteIfNewer, remoteAge: 0)
        defer { h1.cleanup() }
        #expect(s1.state == .completed)
        #expect(try String(contentsOf: d1, encoding: .utf8) == "new remote content")
        let (h2, d2, s2) = try await conflictDownload(policy: .overwriteIfNewer, remoteAge: -86_400)
        defer { h2.cleanup() }
        #expect(s2.state == .skipped)
        #expect(try String(contentsOf: d2, encoding: .utf8) == "old local")
    }

    @Test func cancelOfAdoptedResumeRestoresOriginalFile() async throws {
        var settings = Harness.fastSettings()
        settings.defaultConflictPolicy = .resume
        let h = try await Harness(settings: settings)
        defer { h.cleanup() }
        let full = Harness.payload(600_000)
        h.server.putFile("/c.bin", data: full)
        let prefix = full.prefix(100_000)
        let dst = try h.write("c.bin", Data(prefix))
        h.server.setBytesPerSecond(200_000)
        let b = await h.queue.enqueue([h.request(.download, local: dst, remote: "/c.bin")])
        _ = await h.observer.waitUntil { $0.values.contains { $0.batchID == b && $0.state == .running && $0.transferredBytes > 100_000 } }
        let id = try #require(await h.observer.files(batch: b).first?.id)
        await h.queue.cancel([id])
        await waitState(h, id, .cancelled)
        #expect(try Data(contentsOf: dst) == Data(prefix))
    }

    // MARK: Conflicts (upload side) and asking

    @Test func uploadConflictPolicies() async throws {
        let local = Harness.payload(300_000)
        for policy in ConflictPolicy.allCases where policy != .ask {
            var settings = Harness.fastSettings()
            settings.defaultConflictPolicy = policy
            let h = try await Harness(settings: settings)
            defer { h.cleanup() }
            let src = try h.write("x.bin", local)
            let old = Date().addingTimeInterval(-86_400)
            switch policy {
            case .resume: h.server.putFile("/x.bin", data: local.prefix(100_000), modified: old)
            default: h.server.putFile("/x.bin", data: Data("old".utf8), modified: old)
            }
            let b = await h.queue.enqueue([h.request(.upload, local: src, remote: "/x.bin")])
            await waitBatchDone(h, b)
            let s = await h.observer.files(batch: b)[0]
            switch policy {
            case .skip:
                #expect(s.state == .skipped)
                #expect(h.server.fileData("/x.bin") == Data("old".utf8))
            case .rename:
                #expect(s.state == .completed)
                #expect(h.server.fileData("/x.bin") == Data("old".utf8))
                #expect(h.server.fileData("/x (2).bin") == local)
            case .resume:
                #expect(s.state == .completed)
                #expect(h.server.fileData("/x.bin") == local)
                #expect(h.logger.commands.contains("STOR /x.bin @100000"))
            default: // overwrite, overwriteIfNewer (local file is newer)
                #expect(s.state == .completed, "\(policy)")
                #expect(h.server.fileData("/x.bin") == local)
            }
        }
    }

    @Test func uploadOverwriteIfNewerSkipsWhenRemoteIsNewer() async throws {
        var settings = Harness.fastSettings()
        settings.defaultConflictPolicy = .overwriteIfNewer
        let h = try await Harness(settings: settings)
        defer { h.cleanup() }
        let src = try h.write("x", Data("local".utf8))
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-86_400)], ofItemAtPath: src.path)
        h.server.putFile("/x", data: Data("remote".utf8))
        let b = await h.queue.enqueue([h.request(.upload, local: src, remote: "/x")])
        await waitBatchDone(h, b)
        #expect(await h.observer.files(batch: b)[0].state == .skipped)
        #expect(h.server.fileData("/x") == Data("remote".utf8))
    }

    @Test func askPolicyCallsResolverPerFile() async throws {
        let resolver = StubResolver([ConflictDecision(policy: .overwrite), ConflictDecision(policy: .skip)])
        let h = try await Harness(resolver: resolver)
        defer { h.cleanup() }
        h.server.putFile("/a", data: Data("old".utf8))
        h.server.putFile("/b", data: Data("old".utf8))
        let reqs = [h.request(.upload, local: try h.write("a", Data("new".utf8)), remote: "/a"),
                    h.request(.upload, local: try h.write("b", Data("new".utf8)), remote: "/b")]
        let b = await h.queue.enqueue(reqs)
        await waitBatchDone(h, b, count: 2)
        #expect(resolver.calls == 2)
        let states = await h.observer.files(batch: b).map(\.state)
        #expect(states.filter { $0 == .completed }.count == 1)
        #expect(states.filter { $0 == .skipped }.count == 1)
    }

    @Test func applyToBatchAsksOnlyOnce() async throws {
        let resolver = StubResolver([ConflictDecision(policy: .overwrite, applyToBatch: true)])
        let h = try await Harness(resolver: resolver)
        defer { h.cleanup() }
        var reqs: [TransferRequest] = []
        for i in 0..<5 {
            h.server.putFile("/f\(i)", data: Data("old".utf8))
            reqs.append(h.request(.upload, local: try h.write("f\(i)", Data("new".utf8)), remote: "/f\(i)"))
        }
        let b = await h.queue.enqueue(reqs)
        await waitBatchDone(h, b, count: 5)
        #expect(resolver.calls == 1)
        for i in 0..<5 { #expect(h.server.fileData("/f\(i)") == Data("new".utf8)) }
    }

    // MARK: Folders

    @Test func folderUploadCreatesTreeAndSumsProgress() async throws {
        var settings = Harness.fastSettings()
        settings.maxConcurrent = 2
        let h = try await Harness(settings: settings)
        defer { h.cleanup() }
        _ = try h.write("proj/a.txt", Data("aaa".utf8))
        _ = try h.write("proj/sub/b.bin", Harness.payload(150_000))
        _ = try h.write("proj/sub/deep/c.txt", Data("ccccc".utf8))
        try FileManager.default.createDirectory(at: h.tmp.appending(path: "proj/empty"), withIntermediateDirectories: true)
        let root = h.tmp.appending(path: "proj", directoryHint: .isDirectory)
        let batch = await h.queue.enqueue([h.request(.upload, local: root, remote: "/proj", folder: true)])
        // the group is created synchronously as a folder snapshot
        await waitBatchDone(h, batch, count: 4)
        let all = await h.observer.all(batch: batch)
        let group = try #require(all.first { $0.isDirectory })
        let kids = all.filter { $0.parentID == group.id }
        #expect(kids.count == 3)
        #expect(group.state == .completed)
        #expect(group.totalBytes == 150_008)
        #expect(group.transferredBytes == 150_008)
        #expect(h.server.fileData("/proj/a.txt") == Data("aaa".utf8))
        #expect(h.server.fileData("/proj/sub/b.bin") == Harness.payload(150_000))
        #expect(h.server.fileData("/proj/sub/deep/c.txt") == Data("ccccc".utf8))
        #expect(h.server.exists("/proj/empty"))
    }

    @Test func folderDownloadBuildsLocalTree() async throws {
        let h = try await Harness()
        defer { h.cleanup() }
        let when = Date(timeIntervalSince1970: 1_500_000_000)
        h.server.putFile("/site/index.html", data: Data("<html>".utf8), modified: when)
        h.server.putFile("/site/css/a.css", data: Harness.payload(70_000), modified: when)
        h.server.putFile("/site/css/deep/b.css", data: Data("b".utf8), modified: when)
        let dst = h.tmp.appending(path: "site", directoryHint: .isDirectory)
        let batch = await h.queue.enqueue([h.request(.download, local: dst, remote: "/site", folder: true)])
        await waitBatchDone(h, batch, count: 4)
        let all = await h.observer.all(batch: batch)
        let group = try #require(all.first { $0.isDirectory })
        #expect(group.state == .completed)
        #expect(group.transferredBytes == 70_007 && group.totalBytes == 70_007)
        #expect(try Data(contentsOf: dst.appending(path: "css/a.css")) == Harness.payload(70_000))
        #expect(try String(contentsOf: dst.appending(path: "css/deep/b.css"), encoding: .utf8) == "b")
        let m = try FileManager.default.attributesOfItem(atPath: dst.appending(path: "index.html").path)[.modificationDate] as? Date
        #expect(abs((m ?? .distantPast).timeIntervalSince(when)) < 1)
    }

    @Test func emptyRemoteFolderCompletes() async throws {
        let h = try await Harness()
        defer { h.cleanup() }
        h.server.putFile("/e/x", data: Data())
        try? await h.server.removeFileForTest("/e/x")
        let dst = h.tmp.appending(path: "e", directoryHint: .isDirectory)
        let batch = await h.queue.enqueue([h.request(.download, local: dst, remote: "/e", folder: true)])
        await waitBatchDone(h, batch)
        #expect(await h.observer.all(batch: batch).first?.state == .completed)
        var isDir: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: dst.path, isDirectory: &isDir) && isDir.boolValue)
    }

    @Test func cancelGroupCancelsChildren() async throws {
        var settings = Harness.fastSettings()
        settings.maxConcurrent = 1
        let h = try await Harness(settings: settings)
        defer { h.cleanup() }
        for i in 0..<3 { h.server.putFile("/g/f\(i)", data: Harness.payload(400_000)) }
        h.server.setBytesPerSecond(200_000)
        let dst = h.tmp.appending(path: "g", directoryHint: .isDirectory)
        let batch = await h.queue.enqueue([h.request(.download, local: dst, remote: "/g", folder: true)])
        _ = await h.observer.waitUntil { $0.values.contains { $0.batchID == batch && !$0.isDirectory && $0.state == .running } }
        let gid = try #require(await h.observer.all(batch: batch).first { $0.isDirectory }?.id)
        await h.queue.cancel([gid])
        await waitBatchDone(h, batch, count: 4)
        let all = await h.observer.all(batch: batch)
        #expect(all.allSatisfy { $0.state == .cancelled })
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: dst.path)) ?? []
        #expect(leftovers.isEmpty)
    }

    @Test func clearFinishedRemovesTerminalEntries() async throws {
        let h = try await Harness()
        defer { h.cleanup() }
        h.server.putFile("/g/a", data: Data("a".utf8))
        h.server.putFile("/one", data: Data("1".utf8))
        let b = await h.queue.enqueue([
            h.request(.download, local: h.tmp.appending(path: "g", directoryHint: .isDirectory), remote: "/g", folder: true),
            h.request(.download, local: h.tmp.appending(path: "one"), remote: "/one"),
        ])
        await waitBatchDone(h, b, count: 3)
        await h.queue.clearFinished()
        let ok = await h.observer.waitUntil { $0.isEmpty }
        #expect(ok)
        #expect(await h.observer.removed.count == 3)
    }

    // MARK: Events

    @Test func progressEventsAreThrottled() async throws {
        let h = try await Harness()
        defer { h.cleanup() }
        h.server.putFile("/p.bin", data: Harness.payload(1_000_000))
        h.server.setBytesPerSecond(2_000_000)   // ~0.5 s, ~16 chunks
        let start = ContinuousClock.now
        let b = await h.queue.enqueue([h.request(.download, local: h.tmp.appending(path: "p.bin"), remote: "/p.bin")])
        await waitBatchDone(h, b)
        let elapsed = ContinuousClock.now - start
        let progressEvents = await h.observer.history.count
        // state changes (queued->preparing->running->completed) + at most 10 progress events per second
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        #expect(Double(progressEvents) <= 6 + 10 * seconds + 2)
    }
}

extension MockServer {
    func removeFileForTest(_ path: String) async throws {
        let fs = MockRemoteFileSystem(config: ConnectionConfig(kind: .sftp, host: "mock", username: "u"), server: self)
        try await fs.connect()
        try await fs.removeFile(RemotePath(path))
    }
}
