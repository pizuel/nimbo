import Foundation
import Darwin
import CLibSSH2

/// Owns one libssh2 session, its socket and its SFTP subsystem. Not thread safe: it is only ever touched
/// from the executor of the owning `SFTPFileSystem` actor. Cleanup is idempotent and also runs on deinit.
final class SSHSession {
    private(set) var fd: Int32
    private(set) var session: OpaquePointer?
    var sftp: OpaquePointer?

    init(fd: Int32, session: OpaquePointer) {
        self.fd = fd
        self.session = session
    }

    deinit { close() }

    /// Last libssh2 session error (code + message).
    func lastError() -> (code: Int32, message: String) {
        guard let session else { return (LIBSSH2_ERROR_SOCKET_NONE, "") }
        var msgPtr: UnsafeMutablePointer<CChar>?
        var len: Int32 = 0
        let code = libssh2_session_last_error(session, &msgPtr, &len, 0)
        let message = msgPtr.map { String(cString: $0) } ?? ""
        return (code, message)
    }

    func sftpStatus() -> Int {
        guard let sftp else { return SFTPCode.fxFailure }
        return Int(libssh2_sftp_last_error(sftp))
    }

    func close() {
        if let sftp { libssh2_sftp_shutdown(sftp); self.sftp = nil }
        if let session {
            libssh2_session_set_timeout(session, 2000)   // a dead socket must not stall the goodbye
            _ = nimbo_session_disconnect(session, "Nimbo disconnect")
            libssh2_session_free(session)
            self.session = nil
        }
        if fd >= 0 { Darwin.close(fd); fd = -1 }
    }
}
