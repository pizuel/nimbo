import Foundation

/// Atomic, permission-hardened file IO shared by the stores. Directory 0700, files 0600.
enum SecureFile {
    static func ensureDirectory(_ dir: URL) throws {
        try FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // createDirectory leaves an already existing directory untouched: enforce the mode.
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
    }

    /// Writes `data` to `url` atomically with mode 0600. If `backup` is non-nil, the previous file is kept there.
    static func write(_ data: Data, to url: URL, backup: URL? = nil) throws {
        let fm = FileManager.default
        try ensureDirectory(url.deletingLastPathComponent())
        if let backup, fm.fileExists(atPath: url.path) {
            try? fm.removeItem(at: backup)
            try fm.copyItem(at: url, to: backup)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
        }
        let tmp = url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        guard fm.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw RemoteError.localIO("No se pudo escribir \(url.lastPathComponent)")
        }
        do {
            _ = try fm.replaceItemAt(url, withItemAt: tmp)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            try? fm.removeItem(at: tmp)
            throw RemoteError.localIO(error.localizedDescription)
        }
    }
}
