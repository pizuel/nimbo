import Foundation
import CLibSSH2

/// Pure helpers of the SFTP transport (error mapping, fingerprint formatting, attribute decoding).
/// Kept free of libssh2 state so they can be unit tested without a server.

/// libssh2 SFTP status codes (SSH_FX_*) and session error codes used by the mapping.
enum SFTPCode {
    static let fxOK = 0, fxEOF = 1, fxNoSuchFile = 2, fxPermissionDenied = 3, fxFailure = 4, fxBadMessage = 5
    static let fxNoConnection = 6, fxConnectionLost = 7, fxOpUnsupported = 8, fxInvalidHandle = 9
    static let fxNoSuchPath = 10, fxFileAlreadyExists = 11, fxWriteProtect = 12, fxNoMedia = 13
    static let fxNoSpace = 14, fxQuotaExceeded = 15, fxDirNotEmpty = 18, fxNotADirectory = 19
    static let fxInvalidFilename = 20, fxLinkLoop = 21
}

enum SFTPErrorMapper {
    /// Maps an SFTP status (`libssh2_sftp_last_error`) to a `RemoteError`.
    static func map(sftpStatus status: Int, path: String, message: String = "") -> RemoteError {
        switch status {
        case SFTPCode.fxNoSuchFile, SFTPCode.fxNoSuchPath: return .notFound(path)
        case SFTPCode.fxPermissionDenied, SFTPCode.fxWriteProtect: return .permissionDenied(path)
        case SFTPCode.fxFileAlreadyExists: return .alreadyExists(path)
        case SFTPCode.fxDirNotEmpty: return .notEmpty(path)
        case SFTPCode.fxNoConnection, SFTPCode.fxConnectionLost: return .connectionFailed(message.isEmpty ? SFTPText.tr("sftp.connectionLost", "Se perdió la conexión SFTP.") : message)
        case SFTPCode.fxOpUnsupported: return .unsupported(message.isEmpty ? SFTPText.tr("sftp.operation", "operación SFTP") : message)
        case SFTPCode.fxNoSpace: return .protocolError(code: status, message: SFTPText.tr("sftp.noSpace", "No queda espacio en el servidor."))
        case SFTPCode.fxQuotaExceeded: return .protocolError(code: status, message: SFTPText.tr("sftp.quota", "Se ha superado la cuota del servidor."))
        case SFTPCode.fxNotADirectory: return .protocolError(code: status, message: SFTPText.tr("sftp.notDirectory", "«%@» no es una carpeta.", path))
        case SFTPCode.fxInvalidFilename: return .protocolError(code: status, message: SFTPText.tr("sftp.invalidName", "Nombre de archivo no válido: «%@».", path))
        default: return .protocolError(code: status, message: message.isEmpty ? SFTPText.tr("sftp.status", "Estado SFTP %lld", Int64(status)) : message)
        }
    }

    /// Maps a libssh2 session error code (`libssh2_session_last_errno`) to a `RemoteError`.
    /// `LIBSSH2_ERROR_SFTP_PROTOCOL` must be resolved by the caller through `map(sftpStatus:...)`.
    static func map(sessionError code: Int32, message: String) -> RemoteError {
        switch code {
        case LIBSSH2_ERROR_TIMEOUT, LIBSSH2_ERROR_SOCKET_TIMEOUT:
            return .timeout
        case LIBSSH2_ERROR_AUTHENTICATION_FAILED, LIBSSH2_ERROR_PUBLICKEY_UNVERIFIED,
             LIBSSH2_ERROR_KEYFILE_AUTH_FAILED, LIBSSH2_ERROR_PASSWORD_EXPIRED, LIBSSH2_ERROR_METHOD_NONE:
            return .authenticationFailed
        case LIBSSH2_ERROR_FILE:
            return .localIO(message)
        case LIBSSH2_ERROR_SOCKET_NONE, LIBSSH2_ERROR_SOCKET_SEND, LIBSSH2_ERROR_SOCKET_RECV,
             LIBSSH2_ERROR_SOCKET_DISCONNECT, LIBSSH2_ERROR_BANNER_RECV, LIBSSH2_ERROR_BANNER_SEND,
             LIBSSH2_ERROR_KEX_FAILURE, LIBSSH2_ERROR_KEY_EXCHANGE_FAILURE, LIBSSH2_ERROR_CHANNEL_CLOSED,
             LIBSSH2_ERROR_INVALID_MAC, LIBSSH2_ERROR_MAC_FAILURE, LIBSSH2_ERROR_DECRYPT, LIBSSH2_ERROR_ENCRYPT,
             LIBSSH2_ERROR_BAD_SOCKET, LIBSSH2_ERROR_PROTO, LIBSSH2_ERROR_HOSTKEY_INIT, LIBSSH2_ERROR_HOSTKEY_SIGN,
             LIBSSH2_ERROR_ALGO_UNSUPPORTED:
            return .connectionFailed(message.isEmpty ? SFTPText.tr("sftp.sshError", "Error SSH %lld", Int64(code)) : message)
        case LIBSSH2_ERROR_METHOD_NOT_SUPPORTED, LIBSSH2_ERROR_REQUEST_DENIED:
            return .unsupported(message)
        default:
            return .protocolError(code: Int(code), message: message.isEmpty ? SFTPText.tr("sftp.sshError", "Error SSH %lld", Int64(code)) : message)
        }
    }

    /// Whether this error means the SSH session can no longer be trusted (socket dead, timeout mid-packet).
    static func invalidatesSession(_ error: RemoteError) -> Bool {
        switch error {
        case .connectionFailed, .timeout: true
        default: false
        }
    }
}

enum SSHFingerprint {
    /// `SHA256:` + unpadded base64 of the digest, as OpenSSH prints it.
    static func format(sha256 digest: [UInt8]) -> String {
        "SHA256:" + Data(digest).base64EncodedString().filter { $0 != "=" }
    }

    /// OpenSSH name for a `LIBSSH2_HOSTKEY_TYPE_*` value.
    static func keyTypeName(_ type: Int32) -> String {
        switch type {
        case LIBSSH2_HOSTKEY_TYPE_RSA: "ssh-rsa"
        case LIBSSH2_HOSTKEY_TYPE_DSS: "ssh-dss"
        case LIBSSH2_HOSTKEY_TYPE_ECDSA_256: "ecdsa-sha2-nistp256"
        case LIBSSH2_HOSTKEY_TYPE_ECDSA_384: "ecdsa-sha2-nistp384"
        case LIBSSH2_HOSTKEY_TYPE_ECDSA_521: "ecdsa-sha2-nistp521"
        case LIBSSH2_HOSTKEY_TYPE_ED25519: "ssh-ed25519"
        default: "unknown"
        }
    }
}

enum SFTPAttributeDecoder {
    /// UTF-8 string from a NUL-terminated C buffer held in a Swift array.
    static func string(fromCBuffer buffer: [CChar]) -> String {
        String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    static let typeMask: UInt = 0o170000

    static func kind(forMode mode: UInt) -> FileKind {
        switch mode & typeMask {
        case 0o040000: .directory
        case 0o100000: .file
        case 0o120000: .symlink
        default: .other
        }
    }

    /// Owner and group from an `ls -l`-style long entry ("-rw-r--r--  1 owner group  size date name").
    /// Returns nil when the line does not look like one (some servers send an empty or free-form entry).
    static func ownerGroup(fromLongEntry line: String) -> (owner: String, group: String)? {
        let fields = line.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: true)
        guard fields.count >= 5, let first = fields[0].first, "-dlcbps".contains(first), fields[0].count >= 10,
              Int(fields[1]) != nil else { return nil }
        return (String(fields[2]), String(fields[3]))
    }
}

/// `libssh2_init` exactly once per process.
enum SSHGlobal {
    static let initialized: Bool = libssh2_init(0) == 0
}

enum SFTPText {
    static func tr(_ key: String, _ fallback: String, _ args: any CVarArg...) -> String {
        let format = Bundle.nimboCoreResources.localizedString(forKey: key, value: fallback, table: "CoreErrors")
        return args.isEmpty ? format : String(format: format, arguments: args)
    }
}
