import Foundation

/// Persistence of the site list in `sites.json` (dir 0700, file 0600, atomic writes, `.bak` fallback).
/// Secrets live outside the Keychain by user decision; see `SecretBox` for the (weak) `obf1` scheme.
public actor SiteStore {
    public nonisolated let directory: URL
    private let box: SecretBox
    private var sitesURL: URL { directory.appending(path: "sites.json") }
    private var backupURL: URL { directory.appending(path: "sites.json.bak") }

    public init(directory: URL = .nimboAppSupport) {
        self.directory = directory
        self.box = SecretBox(directory: directory)
    }

    private static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }
    private static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    /// Missing file = empty list. A corrupt file falls back to `sites.json.bak`; if that fails too, it throws.
    public func load() throws -> [Site] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: sitesURL.path) else {
            if fm.fileExists(atPath: backupURL.path), let doc = try? readDocument(backupURL) { return doc.sites }
            return []
        }
        do {
            return try readDocument(sitesURL).sites
        } catch {
            if let doc = try? readDocument(backupURL) { return doc.sites }
            throw RemoteError.localIO("sites.json está dañado y no hay copia de seguridad válida")
        }
    }

    private func readDocument(_ url: URL) throws -> SitesDocument {
        try Self.decoder().decode(SitesDocument.self, from: Data(contentsOf: url))
    }

    public func save(_ sites: [Site]) throws {
        let data = try Self.encoder().encode(SitesDocument(sites: sites))
        // The backup is the previous file, unless it holds a secret that is now gone (deleted site, removed or
        // re-protected password): then the backup gets the new content.
        let previous = (try? readDocument(sitesURL))?.sites ?? []
        if Self.secrets(previous).isSubset(of: Self.secrets(sites)) {
            try SecureFile.write(data, to: sitesURL, backup: backupURL)
        } else {
            try SecureFile.write(data, to: sitesURL)
            try SecureFile.write(data, to: backupURL)
        }
    }

    private static func secrets(_ sites: [Site]) -> Set<StoredSecret> {
        Set(sites.flatMap { [$0.password, $0.privateKeyPassphrase].compactMap { $0 } })
    }

    public func seal(_ plaintext: String, obfuscate: Bool) throws -> StoredSecret {
        guard obfuscate else { return StoredSecret(scheme: .plain, value: plaintext) }
        return StoredSecret(scheme: .obf1, value: try box.seal(plaintext))
    }

    public func reveal(_ s: StoredSecret) throws -> String {
        switch s.scheme {
        case .plain: s.value
        case .obf1: try box.open(s.value)
        }
    }

    /// `password` overrides the stored one (prompted by the UI); nil falls back to the stored secret.
    public func resolve(_ site: Site, password: String?) throws -> ConnectionConfig {
        let pass = try password ?? site.password.map { try reveal($0) }
        let passphrase = try site.privateKeyPassphrase.map { try reveal($0) }
        let keyURL = site.privateKeyPath.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
        return ConnectionConfig(
            kind: site.kind, host: site.host, port: site.port, username: site.username, password: pass,
            ftpsMode: site.ftpsMode, passiveMode: site.passiveMode,
            allowInvalidCertificates: site.allowInvalidCertificates, sshAuth: site.sshAuth,
            privateKeyURL: keyURL, privateKeyPassphrase: passphrase,
            connectTimeout: .seconds(site.timeoutSeconds ?? Site.defaultTimeoutSeconds))
    }

    /// Exports the sites WITHOUT secrets (they are bound to this machine's `master.key`).
    public func export(to url: URL) throws {
        let sites = try load().map { site -> Site in
            var s = site
            s.password = nil
            s.privateKeyPassphrase = nil
            return s
        }
        try Self.encoder().encode(SitesDocument(sites: sites)).write(to: url, options: .atomic)
    }

    /// Reads an exported file and returns its sites with fresh ids (the caller decides how to merge/save).
    /// Machine-bound `obf1` secrets are dropped.
    public func `import`(from url: URL) throws -> [Site] {
        let doc: SitesDocument
        do { doc = try readDocument(url) } catch { throw RemoteError.localIO("El fichero de sitios no es válido") }
        return doc.sites.map { site in
            var s = site
            s.id = UUID()
            if s.password?.scheme == .obf1 { s.password = nil }
            if s.privateKeyPassphrase?.scheme == .obf1 { s.privateKeyPassphrase = nil }
            return s
        }
    }
}
