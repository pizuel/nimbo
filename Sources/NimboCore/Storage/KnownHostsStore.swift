import Foundation

/// One remembered server key, as listed in Settings.
public struct KnownHost: Identifiable, Sendable, Hashable {
    public var id: String { "\(host):\(port)" }
    public let host: String
    public let port: Int
    public let keyType: String
    public let fingerprint: String
    public let addedAt: Date
}

/// `known_hosts.json`: map "host:port" -> {keyType, fingerprint, addedAt}. Trust on first use.
public actor KnownHostsStore {
    struct Entry: Codable, Sendable { var keyType: String; var fingerprint: String; var addedAt: Date }

    private let fileURL: URL
    private var entries: [String: Entry]

    public init(directory: URL = .nimboAppSupport) {
        fileURL = directory.appending(path: "known_hosts.json")
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        entries = (try? d.decode([String: Entry].self, from: Data(contentsOf: fileURL))) ?? [:]
    }

    public func fingerprint(host: String, port: Int) -> String? { entries["\(host):\(port)"]?.fingerprint }

    /// All remembered hosts, sorted by host then port.
    public func all() -> [KnownHost] {
        entries.compactMap { key, entry -> KnownHost? in
            // "host:port"; split at the LAST colon so IPv6 hosts keep theirs.
            guard let colon = key.lastIndex(of: ":"), let port = Int(key[key.index(after: colon)...]) else { return nil }
            return KnownHost(host: String(key[..<colon]), port: port, keyType: entry.keyType,
                             fingerprint: entry.fingerprint, addedAt: entry.addedAt)
        }
        .sorted { ($0.host.lowercased(), $0.port) < ($1.host.lowercased(), $1.port) }
    }

    public func remember(_ key: HostKeyInfo) {
        entries["\(key.host):\(key.port)"] = Entry(keyType: key.keyType, fingerprint: key.fingerprintSHA256, addedAt: Date())
        persist()
    }

    public func forget(host: String, port: Int) {
        entries["\(host):\(port)"] = nil
        persist()
    }

    private func persist() {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        guard let data = try? e.encode(entries) else { return }
        try? SecureFile.write(data, to: fileURL)
    }
}
