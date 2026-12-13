import Testing
import Foundation
import CLibSSH2
@testable import NimboCore

@Suite("SFTP mapping and formatting")
struct SFTPUnitTests {
    @Test func sftpStatusMapping() {
        #expect(SFTPErrorMapper.map(sftpStatus: 2, path: "/a") == .notFound("/a"))
        #expect(SFTPErrorMapper.map(sftpStatus: 10, path: "/a") == .notFound("/a"))
        #expect(SFTPErrorMapper.map(sftpStatus: 3, path: "/a") == .permissionDenied("/a"))
        #expect(SFTPErrorMapper.map(sftpStatus: 12, path: "/a") == .permissionDenied("/a"))
        #expect(SFTPErrorMapper.map(sftpStatus: 11, path: "/a") == .alreadyExists("/a"))
        #expect(SFTPErrorMapper.map(sftpStatus: 18, path: "/a") == .notEmpty("/a"))
        #expect(SFTPErrorMapper.map(sftpStatus: 7, path: "/a", message: "gone") == .connectionFailed("gone"))
        #expect(SFTPErrorMapper.map(sftpStatus: 7, path: "/a").isTransient)
        if case .protocolError(let code, _) = SFTPErrorMapper.map(sftpStatus: 4, path: "/a") { #expect(code == 4) } else { Issue.record("expected protocolError") }
        if case .unsupported = SFTPErrorMapper.map(sftpStatus: 8, path: "/a") {} else { Issue.record("expected unsupported") }
    }

    @Test func sessionErrorMapping() {
        #expect(SFTPErrorMapper.map(sessionError: LIBSSH2_ERROR_TIMEOUT, message: "") == .timeout)
        #expect(SFTPErrorMapper.map(sessionError: LIBSSH2_ERROR_SOCKET_TIMEOUT, message: "") == .timeout)
        #expect(SFTPErrorMapper.map(sessionError: LIBSSH2_ERROR_AUTHENTICATION_FAILED, message: "") == .authenticationFailed)
        #expect(SFTPErrorMapper.map(sessionError: LIBSSH2_ERROR_PUBLICKEY_UNVERIFIED, message: "") == .authenticationFailed)
        #expect(SFTPErrorMapper.map(sessionError: LIBSSH2_ERROR_KEYFILE_AUTH_FAILED, message: "") == .authenticationFailed)
        #expect(SFTPErrorMapper.map(sessionError: LIBSSH2_ERROR_SOCKET_DISCONNECT, message: "bye") == .connectionFailed("bye"))
        #expect(SFTPErrorMapper.map(sessionError: LIBSSH2_ERROR_FILE, message: "no key") == .localIO("no key"))
        #expect(SFTPErrorMapper.invalidatesSession(.timeout))
        #expect(!SFTPErrorMapper.invalidatesSession(.notFound("/x")))
    }

    @Test func fingerprintFormat() {
        // sha256("") digest -> OpenSSH style unpadded base64
        let digest: [UInt8] = [0xe3,0xb0,0xc4,0x42,0x98,0xfc,0x1c,0x14,0x9a,0xfb,0xf4,0xc8,0x99,0x6f,0xb9,0x24,
                               0x27,0xae,0x41,0xe4,0x64,0x9b,0x93,0x4c,0xa4,0x95,0x99,0x1b,0x78,0x52,0xb8,0x55]
        #expect(SSHFingerprint.format(sha256: digest) == "SHA256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU")
        #expect(!SSHFingerprint.format(sha256: digest).contains("="))
    }

    @Test func keyTypeNames() {
        #expect(SSHFingerprint.keyTypeName(LIBSSH2_HOSTKEY_TYPE_ED25519) == "ssh-ed25519")
        #expect(SSHFingerprint.keyTypeName(LIBSSH2_HOSTKEY_TYPE_RSA) == "ssh-rsa")
        #expect(SSHFingerprint.keyTypeName(LIBSSH2_HOSTKEY_TYPE_ECDSA_256) == "ecdsa-sha2-nistp256")
        #expect(SSHFingerprint.keyTypeName(99) == "unknown")
    }

    @Test func attributeDecoding() {
        #expect(SFTPAttributeDecoder.kind(forMode: 0o040755) == .directory)
        #expect(SFTPAttributeDecoder.kind(forMode: 0o100644) == .file)
        #expect(SFTPAttributeDecoder.kind(forMode: 0o120777) == .symlink)
        #expect(SFTPAttributeDecoder.kind(forMode: 0o010644) == .other)
    }

    @Test func longEntryOwnerGroup() {
        let line = "-rw-r--r--    1 maria    staff        4096 Oct 12 18:00 a file with spaces.txt"
        let og = SFTPAttributeDecoder.ownerGroup(fromLongEntry: line)
        #expect(og?.owner == "maria")
        #expect(og?.group == "staff")
        #expect(SFTPAttributeDecoder.ownerGroup(fromLongEntry: "") == nil)
        #expect(SFTPAttributeDecoder.ownerGroup(fromLongEntry: "garbage") == nil)
    }

    @Test func millisecondsConversion() {
        #expect(SocketConnector.milliseconds(.seconds(20)) == 20_000)
        #expect(SocketConnector.milliseconds(.milliseconds(1500)) == 1500)
    }

    @Test func connectToClosedPortFails() {
        // Port 1 on loopback is closed: connect must fail quickly with connectionFailed.
        #expect(throws: RemoteError.self) {
            _ = try SocketConnector.connect(host: "127.0.0.1", port: 1, timeout: .seconds(3))
        }
    }

    @Test func notConnectedGuards() async {
        let fs = SFTPFileSystem(config: ConnectionConfig(kind: .sftp, host: "127.0.0.1", port: 1, username: "x"),
                                hostKeys: AcceptAll(), knownHosts: KnownHostsStore(directory: FileManager.default.temporaryDirectory.appending(path: "nimbo-\(UUID().uuidString)")),
                                logger: NullProtocolLogger())
        #expect(await fs.isConnected == false)
        await #expect(throws: RemoteError.notConnected) { try await fs.homeDirectory() }
    }
}

struct AcceptAll: HostKeyVerifier {
    func verify(_ key: HostKeyInfo, known: String?) async -> HostKeyDecision { .trustOnce }
}
