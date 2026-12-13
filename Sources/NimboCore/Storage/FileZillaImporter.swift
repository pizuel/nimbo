import Foundation

/// A site read from a FileZilla export, with its password still in the clear (the caller seals it).
public struct ImportedSite: Sendable {
    public var site: Site
    public var plainPassword: String?
}

public struct FileZillaImportResult: Sendable {
    public var sites: [ImportedSite]
    /// Servers using a protocol Nimbo does not support (HTTP, S3, Storj...).
    public var unsupported: Int
    /// Passwords FileZilla protected with a master password: they cannot be read.
    public var passwordsSkipped: Int
}

/// Reads FileZilla's Site Manager XML (`File > Export`, or `sitemanager.xml`).
public enum FileZillaImporter {
    public static func parse(_ data: Data) throws -> FileZillaImportResult {
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse(), delegate.rootName == "FileZilla3" else {
            throw RemoteError.localIO("El fichero no es una exportación de FileZilla válida")
        }
        return FileZillaImportResult(sites: delegate.sites, unsupported: delegate.unsupported,
                                     passwordsSkipped: delegate.passwordsSkipped)
    }

    /// FileZilla stores remote directories as "<type> <n> <len> <segment> <len> <segment> ...".
    static func parseRemoteDir(_ raw: String) -> String? {
        let chars = Array(raw)
        var i = 0
        func token() -> String? {
            while i < chars.count, chars[i] == " " { i += 1 }
            let start = i
            while i < chars.count, chars[i] != " " { i += 1 }
            return i > start ? String(chars[start..<i]) : nil
        }
        guard token() != nil, token() != nil else { return nil }   // type, "nonempty" flag
        var parts: [String] = []
        while let lenToken = token(), let len = Int(lenToken) {
            i += 1                                                  // the space after the length
            guard len >= 0, i + len <= chars.count else { return nil }
            parts.append(String(chars[i..<(i + len)]))
            i += len
        }
        return parts.isEmpty ? nil : "/" + parts.joined(separator: "/")
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var sites: [ImportedSite] = []
        var unsupported = 0
        var passwordsSkipped = 0
        var rootName: String?

        private var stack: [String] = []
        private var folders: [String] = []          // text accumulated per open <Folder>
        private var fields: [String: String] = [:]
        private var passEncoding: String?
        private var inServer = false

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String] = [:]) {
            if rootName == nil { rootName = name }
            stack.append(name)
            switch name {
            case "Folder": folders.append("")
            case "Server": inServer = true; fields = [:]; passEncoding = nil
            case "Pass": passEncoding = attributes["encoding"]
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard let top = stack.last else { return }
            if top == "Folder", !folders.isEmpty {
                folders[folders.count - 1] += string
            } else if inServer, stack.count >= 2, stack[stack.count - 2] == "Server" {
                fields[top, default: ""] += string
            }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            defer { stack.removeLast() }
            if name == "Folder" { _ = folders.popLast() }
            if name == "Server" { inServer = false; finishServer() }
        }

        private func finishServer() {
            func field(_ key: String) -> String { (fields[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
            let host = field("Host")
            guard !host.isEmpty else { return }

            let kind: TransferProtocol
            var ftpsMode = FTPSMode.explicit
            switch Int(field("Protocol")) ?? 0 {
            case 0, 6: kind = .ftp
            case 1: kind = .sftp
            case 3: kind = .ftps; ftpsMode = .implicit
            case 4: kind = .ftps
            default: unsupported += 1; return
            }

            var site = Site(name: field("Name"), kind: kind, host: host)
            site.port = Int(field("Port")).flatMap { (1...65535).contains($0) ? $0 : nil } ?? (ftpsMode == .implicit ? 990 : kind.defaultPort)
            site.ftpsMode = ftpsMode
            site.username = field("User")
            site.passiveMode = field("PasvMode") != "MODE_ACTIVE"
            site.notes = field("Comments")
            if site.name.isEmpty { site.name = site.username.isEmpty ? host : "\(site.username)@\(host)" }
            let local = field("LocalDir")
            if !local.isEmpty { site.initialLocalPath = local }
            site.initialRemotePath = FileZillaImporter.parseRemoteDir(field("RemoteDir"))
            let key = field("Keyfile")
            if !key.isEmpty { site.sshAuth = .privateKey; site.privateKeyPath = key }
            let folder = folders.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if !folder.isEmpty { site.folder = folder.joined(separator: " / ") }

            var password: String?
            let logon = Int(field("Logontype")) ?? 1
            if logon == 0 {
                site.username = "anonymous"
                password = "anonymous@"
            } else if logon == 1 {
                let raw = field("Pass")
                if !raw.isEmpty {
                    switch passEncoding {
                    case "base64":
                        password = Data(base64Encoded: raw).flatMap { String(data: $0, encoding: .utf8) }
                    case nil: password = raw
                    default: passwordsSkipped += 1       // "crypt": protected by a master password
                    }
                }
            }
            sites.append(ImportedSite(site: site, plainPassword: password))
        }
    }
}
