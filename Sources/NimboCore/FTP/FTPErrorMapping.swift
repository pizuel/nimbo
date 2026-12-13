import Foundation

/// A parsed FTP server reply (`code` + text of the last line).
struct FTPReply: Equatable, Sendable {
    var code: Int
    var text: String
}

/// What the client was doing when a failure happened; disambiguates generic replies such as `550`.
enum FTPOperation: Sendable {
    case connect, list, mkdir, removeFile, removeDirectory, rename, chmod, download, upload
}

/// libcurl `CURLcode` values we react to (the numeric values are part of curl's stable ABI).
enum CurlCode {
    static let ok: Int32 = 0
    static let urlMalformat: Int32 = 3
    static let couldntResolveProxy: Int32 = 5
    static let couldntResolveHost: Int32 = 6
    static let couldntConnect: Int32 = 7
    static let weirdServerReply: Int32 = 8
    static let remoteAccessDenied: Int32 = 9
    static let acceptFailed: Int32 = 10
    static let weirdPassReply: Int32 = 11
    static let acceptTimeout: Int32 = 12
    static let weirdPasvReply: Int32 = 13
    static let weird227: Int32 = 14
    static let cantGetHost: Int32 = 15
    static let couldntSetType: Int32 = 17
    static let partialFile: Int32 = 18
    static let couldntRetrFile: Int32 = 19
    static let quoteError: Int32 = 21
    static let writeError: Int32 = 23
    static let uploadFailed: Int32 = 25
    static let readError: Int32 = 26
    static let operationTimedOut: Int32 = 28
    static let portFailed: Int32 = 30
    static let couldntUseRest: Int32 = 31
    static let rangeError: Int32 = 33
    static let sslConnectError: Int32 = 35
    static let abortedByCallback: Int32 = 42
    static let gotNothing: Int32 = 52
    static let sslEngineNotFound: Int32 = 53
    static let sslEngineSetFailed: Int32 = 54
    static let sendError: Int32 = 55
    static let recvError: Int32 = 56
    static let sslCertProblem: Int32 = 58
    static let sslCipher: Int32 = 59
    static let peerFailedVerification: Int32 = 60
    static let useSSLFailed: Int32 = 64
    static let sslCACertBadFile: Int32 = 77
    static let remoteFileNotFound: Int32 = 78
    static let sslShutdownFailed: Int32 = 80
    static let sslCRLBadfile: Int32 = 82
    static let sslIssuerError: Int32 = 83
    static let loginDenied: Int32 = 67
    static let sslPinnedPubKeyMismatch: Int32 = 90
    static let sslInvalidCertStatus: Int32 = 91
    static let ssl_ech: Int32 = 98
}

enum FTPErrorMapping {

    /// Extracts the last complete reply (3 digits + space) from raw header lines (multi-line replies use `NNN-`).
    static func lastReply(in lines: [String]) -> FTPReply? {
        var found: FTPReply?
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let chars = Array(line.utf8)
            guard chars.count >= 4, chars[3] == 0x20,
                  chars[0...2].allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }),
                  let code = Int(line.prefix(3)) else { continue }
            found = FTPReply(code: code, text: String(line.dropFirst(4)))
        }
        return found
    }

    /// Parses the directory out of a `257 "/dir" is current directory` reply (doubled quotes escape a quote).
    static func parsePWDReply(_ line: String) -> String? {
        guard let open = line.firstIndex(of: "\"") else { return nil }
        var result = ""
        var i = line.index(after: open)
        while i < line.endIndex {
            let c = line[i]
            if c == "\"" {
                let next = line.index(after: i)
                if next < line.endIndex, line[next] == "\"" { result.append("\""); i = line.index(after: next); continue }
                return result
            }
            result.append(c)
            i = line.index(after: i)
        }
        return nil
    }

    /// Maps a failed libcurl transfer to `RemoteError`.
    /// - Parameters:
    ///   - curlCode: the `CURLcode` returned by `curl_easy_perform`.
    ///   - reply: last FTP reply seen on the control connection, if any.
    ///   - message: curl's error buffer / `curl_easy_strerror` text.
    ///   - path: the remote path involved, used in `notFound`/`permissionDenied` payloads.
    static func map(curlCode: Int32, reply: FTPReply?, message: String, path: String?,
                    operation: FTPOperation) -> RemoteError {
        let shown = path ?? ""
        switch curlCode {
        case CurlCode.abortedByCallback:
            return .cancelled
        case CurlCode.operationTimedOut:
            return .timeout
        case CurlCode.loginDenied:
            return .authenticationFailed
        case CurlCode.couldntResolveHost, CurlCode.couldntResolveProxy, CurlCode.couldntConnect, CurlCode.cantGetHost:
            return .connectionFailed(message)
        case CurlCode.sslConnectError, CurlCode.sslEngineNotFound, CurlCode.sslEngineSetFailed, CurlCode.sslCertProblem,
             CurlCode.sslCipher, CurlCode.peerFailedVerification, CurlCode.useSSLFailed, CurlCode.sslCACertBadFile,
             CurlCode.sslShutdownFailed, CurlCode.sslCRLBadfile, CurlCode.sslIssuerError,
             CurlCode.sslPinnedPubKeyMismatch, CurlCode.sslInvalidCertStatus, CurlCode.ssl_ech:
            return .tlsFailure(message)
        case CurlCode.writeError, CurlCode.readError:
            return .localIO(message)
        case CurlCode.couldntUseRest, CurlCode.rangeError:
            return .unsupported(FTPStrings.resumeUnsupported)
        case CurlCode.remoteFileNotFound:
            return .notFound(shown)
        default:
            break
        }

        guard let reply else {
            // No server reply: transport level failure.
            return .connectionFailed(message)
        }
        if let classified = classify(reply: reply, path: shown, operation: operation) { return classified }
        switch curlCode {
        case CurlCode.weirdServerReply, CurlCode.weirdPassReply, CurlCode.weirdPasvReply, CurlCode.weird227,
             CurlCode.acceptFailed, CurlCode.acceptTimeout, CurlCode.portFailed, CurlCode.gotNothing,
             CurlCode.sendError, CurlCode.recvError, CurlCode.partialFile, CurlCode.couldntSetType, CurlCode.urlMalformat:
            if reply.code < 400 { return .connectionFailed(message) }
        default:
            break
        }
        return .protocolError(code: reply.code, message: reply.text.isEmpty ? message : reply.text)
    }

    /// Maps an FTP error reply code and text to a specific error, or nil to fall back to `protocolError`.
    static func classify(reply: FTPReply, path: String, operation: FTPOperation) -> RemoteError? {
        let text = reply.text.lowercased()
        func contains(_ needles: String...) -> Bool { needles.contains { text.contains($0) } }

        switch reply.code {
        case 530, 532, 331, 332:
            return .authenticationFailed
        case 421:
            return .protocolError(code: 421, message: reply.text)
        case 425, 426, 451, 452:
            return .protocolError(code: reply.code, message: reply.text)
        case 521:
            return .alreadyExists(path)
        case 500, 501, 502, 504, 202:
            return operation == .chmod
                ? .unsupported(FTPStrings.chmodUnsupported)
                : .protocolError(code: reply.code, message: reply.text)
        case 550, 553, 450, 551, 552:
            if contains("not empty") { return .notEmpty(path) }
            if contains("no such", "not exist", "does not exist", "not found", "cannot find", "can't find", "no file") {
                return .notFound(path)
            }
            if contains("already exists", "file exists", "exists", "already") { return .alreadyExists(path) }
            if contains("permission", "denied", "not permitted", "forbidden", "read-only", "read only",
                        "access", "not allowed", "operation not permitted") {
                return .permissionDenied(path)
            }
            if reply.code == 552 { return .protocolError(code: 552, message: reply.text) }
            if reply.code == 450 { return .protocolError(code: 450, message: reply.text) }
            switch operation {
            case .download, .list, .removeFile, .removeDirectory, .rename: return .notFound(path)
            case .upload, .mkdir, .chmod: return .permissionDenied(path)
            case .connect: return nil
            }
        default:
            return nil
        }
    }
}
