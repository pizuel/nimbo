import Testing
import Foundation
@testable import NimboCore

@Suite struct MockSmokeTests {
    static func makeMock() -> MockRemoteFileSystem {
        let config = ConnectionConfig(kind: .sftp, host: "mock", username: "demo")
        return MockRemoteFileSystem(config: config, server: MockServer())
    }

    @Test func listAndStat() async throws {
        let fs = Self.makeMock()
        await #expect(throws: RemoteError.notConnected) { try await fs.list(.root) }
        try await fs.connect()
        let home = try await fs.homeDirectory()
        let names = try await fs.list(home).map(\.name)
        #expect(names.contains("Carpeta con espacios"))
        #expect(names.contains("ñandú"))
        #expect(try await fs.stat(home.appending("nada")) == nil)
        #expect(try await fs.stat(home.appending("leeme.txt"))?.kind == .file)
    }

    @Test func roundTripAndResume() async throws {
        let fs = Self.makeMock()
        try await fs.connect()
        let tmp = FileManager.default.temporaryDirectory.appending(path: "nimbo-mock-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let src = tmp.appending(path: "src.bin")
        let payload = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0) })
        try payload.write(to: src)
        try await fs.upload(src, to: RemotePath("/tmp/up.bin"), offset: 0, progress: { _ in })
        #expect(fs.server.fileData("/tmp/up.bin") == payload)

        let dst = tmp.appending(path: "dst.bin")
        fs.server.setFailAfterBytes(100_000)
        await #expect(throws: RemoteError.self) {
            try await fs.download(RemotePath("/tmp/up.bin"), to: dst, offset: 0, progress: { _ in })
        }
        let partial = try FileManager.default.attributesOfItem(atPath: dst.path)[.size] as? Int64 ?? 0
        #expect(partial == 100_000)
        try await fs.download(RemotePath("/tmp/up.bin"), to: dst, offset: partial, progress: { _ in })
        #expect(try Data(contentsOf: dst) == payload)
    }

    @Test func faultInjection() async throws {
        let fs = Self.makeMock()
        fs.server.setFailNextConnect(true)
        await #expect(throws: RemoteError.self) { try await fs.connect() }
        try await fs.connect()
        #expect(await fs.isConnected)
        fs.server.setTransientFailures(1)
        let tmp = FileManager.default.temporaryDirectory.appending(path: "nimbo-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        do {
            try await fs.download(RemotePath("/home/demo/leeme.txt"), to: tmp, offset: 0, progress: { _ in })
            Issue.record("expected transient failure")
        } catch let e as RemoteError { #expect(e.isTransient) }
        try await fs.download(RemotePath("/home/demo/leeme.txt"), to: tmp, offset: 0, progress: { _ in })
    }
}
