import Foundation

/// Builds libcurl FTP URLs. Absolute paths are expressed as `/%2F…` (otherwise curl resolves them relative to the
/// login directory) and every path segment is percent-encoded individually.
enum FTPURL {
    private static let unreserved: Set<UInt8> = {
        var s = Set<UInt8>()
        for c in "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~".utf8 { s.insert(c) }
        return s
    }()

    /// Percent-encodes the UTF-8 bytes of one path segment (everything but unreserved characters).
    static func encodeSegment(_ segment: String) -> String {
        var out = ""
        for byte in segment.utf8 {
            if unreserved.contains(byte) {
                out.unicodeScalars.append(Unicode.Scalar(byte))
            } else {
                out += String(format: "%%%02X", byte)
            }
        }
        return out
    }

    static func scheme(for config: ConnectionConfig) -> String {
        config.kind == .ftps && config.ftpsMode == .implicit ? "ftps" : "ftp"
    }

    static func hostPart(_ config: ConnectionConfig) -> String {
        let host = config.host.contains(":") && !config.host.hasPrefix("[") ? "[\(config.host)]" : config.host
        return "\(scheme(for: config))://\(host):\(config.port)"
    }

    /// URL with no path: connects, logs in and stays in the login directory.
    static func base(_ config: ConnectionConfig) -> String { hostPart(config) + "/" }

    /// Directory URL, always with a trailing slash so curl treats the last segment as a directory.
    static func directory(_ config: ConnectionConfig, _ path: RemotePath) -> String {
        hostPart(config) + "/%2F" + segments(path).map(encodeSegment).map { $0 + "/" }.joined()
    }

    /// File URL (no trailing slash).
    static func file(_ config: ConnectionConfig, _ path: RemotePath) -> String {
        let segs = segments(path)
        guard let last = segs.last else { return directory(config, path) }
        return hostPart(config) + "/%2F" + segs.dropLast().map(encodeSegment).map { $0 + "/" }.joined() + encodeSegment(last)
    }

    private static func segments(_ path: RemotePath) -> [String] {
        path.string.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    }

    /// True if the text could break the command framing of the control connection.
    static func containsControlCharacters(_ s: String) -> Bool {
        s.utf8.contains { $0 < 0x20 || $0 == 0x7F }
    }
}
