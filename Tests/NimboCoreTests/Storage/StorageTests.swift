import Testing
import Foundation
@testable import NimboCore

func fixedSite(_ name: String, _ kind: TransferProtocol, _ host: String) -> Site {
    var s = Site(name: name, kind: kind, host: host)
    s.createdAt = Date(timeIntervalSince1970: 1_700_000_000)   // ISO8601 in JSON keeps whole seconds
    return s
}

func makeTempDir() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "nimbo-test-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func mode(_ url: URL) throws -> Int {
    ((try FileManager.default.attributesOfItem(atPath: url.path))[.posixPermissions] as! NSNumber).intValue & 0o777
}

@Suite struct SiteStoreTests {
    @Test func roundTripAndPermissions() async throws {
        let tmp = try makeTempDir(); defer { try? FileManager.default.removeItem(at: tmp) }
        let dir = tmp.appending(path: "Nimbo")
        let store = SiteStore(directory: dir)
        #expect(try await store.load().isEmpty)
        var s = fixedSite("Prod ñandú", .ftps, "example.com")
        s.username = "maria"; s.notes = "con espacios"; s.password = try await store.seal("s3cr3t", obfuscate: true)
        try await store.save([s])
        let loaded = try await store.load()
        #expect(loaded == [s])
        #expect(try mode(dir) == 0o700)
        #expect(try mode(dir.appending(path: "sites.json")) == 0o600)
        #expect(try mode(dir.appending(path: "master.key")) == 0o600)
        let raw = try String(contentsOf: dir.appending(path: "sites.json"), encoding: .utf8)
        #expect(!raw.contains("s3cr3t"))
    }

    @Test func sealReveal() async throws {
        let tmp = try makeTempDir(); defer { try? FileManager.default.removeItem(at: tmp) }
        let store = SiteStore(directory: tmp)
        let a = try await store.seal("pässword ✓", obfuscate: true)
        let b = try await store.seal("pässword ✓", obfuscate: true)
        #expect(a.scheme == .obf1 && a.value != b.value)   // random nonce
        #expect(try await store.reveal(a) == "pässword ✓")
        let p = try await store.seal("plain", obfuscate: false)
        #expect(p == StoredSecret(scheme: .plain, value: "plain"))
        #expect(try await store.reveal(p) == "plain")
        // a second store instance reuses the same master.key
        #expect(try await SiteStore(directory: tmp).reveal(a) == "pässword ✓")
    }

    @Test func corruptFileFallsBackToBackup() async throws {
        let tmp = try makeTempDir(); defer { try? FileManager.default.removeItem(at: tmp) }
        let store = SiteStore(directory: tmp)
        let s1 = fixedSite("uno", .sftp, "a")
        let s2 = fixedSite("dos", .ftp, "b")
        try await store.save([s1])
        try await store.save([s1, s2])             // .bak now holds [s1]
        try Data("{ not json".utf8).write(to: tmp.appending(path: "sites.json"))
        #expect(try await store.load() == [s1])
        try Data("garbage".utf8).write(to: tmp.appending(path: "sites.json.bak"))
        await #expect(throws: RemoteError.self) { try await store.load() }
    }

    @Test func resolveUsesOverrideOrStored() async throws {
        let tmp = try makeTempDir(); defer { try? FileManager.default.removeItem(at: tmp) }
        let store = SiteStore(directory: tmp)
        var s = Site(name: "x", kind: .sftp, host: "h")
        s.username = "u"; s.password = try await store.seal("stored", obfuscate: true)
        s.privateKeyPassphrase = try await store.seal("pp", obfuscate: false); s.privateKeyPath = "/k/id"
        let c1 = try await store.resolve(s, password: nil)
        #expect(c1.password == "stored" && c1.privateKeyPassphrase == "pp" && c1.privateKeyURL?.path == "/k/id")
        #expect(c1.port == 22 && c1.host == "h" && c1.username == "u")
        #expect(try await store.resolve(s, password: "typed").password == "typed")
        s.password = nil
        #expect(try await store.resolve(s, password: nil).password == nil)
    }

    @Test func timeoutDefaultsAndLegacyFilesStillLoad() async throws {
        let tmp = try makeTempDir(); defer { try? FileManager.default.removeItem(at: tmp) }
        let store = SiteStore(directory: tmp)
        var s = Site(name: "x", kind: .ftp, host: "h")
        #expect(try await store.resolve(s, password: nil).connectTimeout == .seconds(20))
        s.timeoutSeconds = 45
        #expect(try await store.resolve(s, password: nil).connectTimeout == .seconds(45))
        // A sites.json written before the field existed has no "timeoutSeconds" key: it must still decode.
        try await store.save([s])
        let json = try String(contentsOf: tmp.appending(path: "sites.json"), encoding: .utf8)
        let legacy = json.replacingOccurrences(of: "\"timeoutSeconds\" : 45,", with: "")
                         .replacingOccurrences(of: ",\n    \"timeoutSeconds\" : 45", with: "")
        #expect(!legacy.contains("timeoutSeconds"))
        try Data(legacy.utf8).write(to: tmp.appending(path: "sites.json"))
        let loaded = try await store.load()
        #expect(loaded.count == 1 && loaded[0].timeoutSeconds == nil)
    }

    @Test func exportImportStripsSecretsAndRenewsIDs() async throws {
        let tmp = try makeTempDir(); defer { try? FileManager.default.removeItem(at: tmp) }
        let store = SiteStore(directory: tmp.appending(path: "a"))
        var s = Site(name: "x", kind: .ftp, host: "h")
        s.password = try await store.seal("pw", obfuscate: true)
        try await store.save([s])
        let file = tmp.appending(path: "export.json")
        try await store.export(to: file)
        #expect(!(try String(contentsOf: file, encoding: .utf8)).contains(s.password!.value))
        let imported = try await SiteStore(directory: tmp.appending(path: "b")).import(from: file)
        #expect(imported.count == 1 && imported[0].name == "x" && imported[0].id != s.id && imported[0].password == nil)
        try Data("nope".utf8).write(to: file)
        await #expect(throws: RemoteError.self) { try await store.import(from: file) }
    }
}

@Suite struct KnownHostsStoreTests {
    @Test func rememberPersistForget() async throws {
        let tmp = try makeTempDir(); defer { try? FileManager.default.removeItem(at: tmp) }
        let store = KnownHostsStore(directory: tmp)
        #expect(await store.fingerprint(host: "h", port: 22) == nil)
        await store.remember(HostKeyInfo(host: "h", port: 22, keyType: "ssh-ed25519", fingerprintSHA256: "SHA256:abc"))
        #expect(await store.fingerprint(host: "h", port: 22) == "SHA256:abc")
        #expect(await store.fingerprint(host: "h", port: 2222) == nil)
        #expect(await KnownHostsStore(directory: tmp).fingerprint(host: "h", port: 22) == "SHA256:abc")
        #expect(try mode(tmp.appending(path: "known_hosts.json")) == 0o600)
        await store.forget(host: "h", port: 22)
        #expect(await KnownHostsStore(directory: tmp).fingerprint(host: "h", port: 22) == nil)
    }

    @Test func listsKnownHostsSortedAndHandlesIPv6() async throws {
        let tmp = try makeTempDir(); defer { try? FileManager.default.removeItem(at: tmp) }
        let store = KnownHostsStore(directory: tmp)
        #expect(await store.all().isEmpty)
        await store.remember(HostKeyInfo(host: "zeta.example", port: 22, keyType: "ssh-ed25519", fingerprintSHA256: "SHA256:z"))
        await store.remember(HostKeyInfo(host: "alfa.example", port: 2222, keyType: "ssh-rsa", fingerprintSHA256: "SHA256:a2"))
        await store.remember(HostKeyInfo(host: "alfa.example", port: 22, keyType: "ssh-ed25519", fingerprintSHA256: "SHA256:a"))
        await store.remember(HostKeyInfo(host: "::1", port: 22, keyType: "ssh-ed25519", fingerprintSHA256: "SHA256:v6"))
        let all = await KnownHostsStore(directory: tmp).all()
        #expect(all.map(\.id) == ["::1:22", "alfa.example:22", "alfa.example:2222", "zeta.example:22"])
        #expect(all[0].host == "::1" && all[0].port == 22 && all[0].fingerprint == "SHA256:v6")
    }
}
