import Foundation

public enum TransferProtocol: String, Codable, Sendable, CaseIterable {
    case ftp, ftps, sftp
    public var defaultPort: Int {
        switch self {
        case .ftp: 21
        case .ftps: 21
        case .sftp: 22
        }
    }
}

extension TransferProtocol {
    /// Plain FTP sends user, password and files unencrypted.
    public var sendsCredentialsInClear: Bool { self == .ftp }
}

extension Int64 {
    /// Addition that stops at the limits instead of trapping.
    public func addingClamped(_ other: Int64) -> Int64 {
        let (sum, overflow) = addingReportingOverflow(other)
        return overflow ? (other > 0 ? .max : .min) : sum
    }
}

public enum FTPSMode: String, Codable, Sendable { case explicit, implicit }        // implicito: puerto 990
public enum SSHAuthMethod: String, Codable, Sendable { case password, privateKey }
public enum SiteColor: String, Codable, Sendable, CaseIterable { case gray, blue, green, orange, red, purple, pink, teal }

public struct StoredSecret: Codable, Sendable, Hashable {
    public enum Scheme: String, Codable, Sendable { case plain, obf1 }   // obf1 = AES-GCM, clave en fichero local
    public var scheme: Scheme
    public var value: String                                            // texto plano o base64(sealed box)
    public init(scheme: Scheme, value: String) {
        self.scheme = scheme
        self.value = value
    }
}

public struct Site: Identifiable, Codable, Sendable, Hashable {
    public var id: UUID
    public var name: String
    public var kind: TransferProtocol
    public var host: String
    public var port: Int
    public var username: String
    public var password: StoredSecret?            // nil = preguntar al conectar
    public var ftpsMode: FTPSMode
    public var passiveMode: Bool
    public var allowInvalidCertificates: Bool
    public var sshAuth: SSHAuthMethod
    public var privateKeyPath: String?
    public var privateKeyPassphrase: StoredSecret?
    public var initialRemotePath: String?
    public var initialLocalPath: String?
    public var folder: String?
    public var color: SiteColor?
    public var isFavorite: Bool
    public var notes: String
    public var createdAt: Date
    public var lastConnectedAt: Date?
    /// Connect/response timeout in seconds; nil = `Site.defaultTimeoutSeconds`. Optional so older sites.json files still decode.
    public var timeoutSeconds: Int?

    public static let defaultTimeoutSeconds = 20
    public static let timeoutRange = 5...120

    public init(id: UUID = UUID(), name: String = "", kind: TransferProtocol = .sftp, host: String = "") {
        self.id = id
        self.name = name
        self.kind = kind
        self.host = host
        self.port = kind.defaultPort
        self.username = ""
        self.password = nil
        self.ftpsMode = .explicit
        self.passiveMode = true
        self.allowInvalidCertificates = false
        self.sshAuth = .password
        self.privateKeyPath = nil
        self.privateKeyPassphrase = nil
        self.initialRemotePath = nil
        self.initialLocalPath = nil
        self.folder = nil
        self.color = nil
        self.isFavorite = false
        self.notes = ""
        self.createdAt = Date()
        self.lastConnectedAt = nil
        self.timeoutSeconds = nil
    }
}

public struct SitesDocument: Codable, Sendable {
    public var version: Int = 1
    public var sites: [Site]
    public init(version: Int = 1, sites: [Site]) {
        self.version = version
        self.sites = sites
    }
}

/// Config resuelta, en claro, lista para el transporte. Nunca se persiste.
public struct ConnectionConfig: Sendable, Hashable {
    public var kind: TransferProtocol
    public var host: String
    public var port: Int
    public var username: String
    public var password: String?
    public var ftpsMode: FTPSMode
    public var passiveMode: Bool
    public var allowInvalidCertificates: Bool
    public var sshAuth: SSHAuthMethod
    public var privateKeyURL: URL?
    public var privateKeyPassphrase: String?
    public var connectTimeout: Duration = .seconds(20)
    public var poolKey: String { "\(kind.rawValue)://\(username)@\(host):\(port)" }

    public init(kind: TransferProtocol, host: String, port: Int? = nil, username: String = "",
                password: String? = nil, ftpsMode: FTPSMode = .explicit, passiveMode: Bool = true,
                allowInvalidCertificates: Bool = false, sshAuth: SSHAuthMethod = .password,
                privateKeyURL: URL? = nil, privateKeyPassphrase: String? = nil,
                connectTimeout: Duration = .seconds(20)) {
        self.kind = kind
        self.host = host
        self.port = port ?? kind.defaultPort
        self.username = username
        self.password = password
        self.ftpsMode = ftpsMode
        self.passiveMode = passiveMode
        self.allowInvalidCertificates = allowInvalidCertificates
        self.sshAuth = sshAuth
        self.privateKeyURL = privateKeyURL
        self.privateKeyPassphrase = privateKeyPassphrase
        self.connectTimeout = connectTimeout
    }
}

public struct RemotePath: Hashable, Sendable, Codable, Comparable, CustomStringConvertible {
    /// Absoluta, normalizada, sin barra final salvo "/".
    public let string: String

    public init(_ raw: String) {
        var parts: [Substring] = []
        for comp in raw.split(separator: "/", omittingEmptySubsequences: true) {
            if comp == "." { continue }
            if comp == ".." { if !parts.isEmpty { parts.removeLast() }; continue }
            parts.append(comp)
        }
        self.string = "/" + parts.joined(separator: "/")
    }

    public static let root = RemotePath("/")

    public var isRoot: Bool { string == "/" }
    public var name: String {
        isRoot ? "/" : String(string[string.index(after: string.lastIndex(of: "/")!)...])
    }
    public var parent: RemotePath {
        guard !isRoot else { return self }
        let idx = string.lastIndex(of: "/")!
        return idx == string.startIndex ? .root : RemotePath(String(string[..<idx]))
    }
    public func appending(_ component: String) -> RemotePath {
        RemotePath(isRoot ? "/" + component : string + "/" + component)
    }

    public var description: String { string }
    public static func < (lhs: RemotePath, rhs: RemotePath) -> Bool { lhs.string < rhs.string }

    public init(from decoder: any Decoder) throws {
        self.init(try decoder.singleValueContainer().decode(String.self))
    }
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(string)
    }
}

public enum FileKind: String, Sendable, Codable { case file, directory, symlink, other }

public struct FileEntry: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public var path: String
    public var name: String
    public var kind: FileKind
    /// Always within `0...maxSize`: it comes from the server and gets added up.
    public var size: Int64? { didSet { size = Self.sane(size) } }
    public var modified: Date?
    public var permissions: UInt16?
    public var owner: String?
    public var group: String?
    public var symlinkTarget: String?
    public var isHidden: Bool { name.hasPrefix(".") }
    /// 1 PiB.
    public static let maxSize: Int64 = 1 << 50
    private static func sane(_ size: Int64?) -> Int64? { size.map { min(max($0, 0), maxSize) } }

    public init(path: String, name: String, kind: FileKind, size: Int64? = nil, modified: Date? = nil,
                permissions: UInt16? = nil, owner: String? = nil, group: String? = nil,
                symlinkTarget: String? = nil) {
        self.path = path
        self.name = name
        self.kind = kind
        self.size = Self.sane(size)
        self.modified = modified
        self.permissions = permissions
        self.owner = owner
        self.group = group
        self.symlinkTarget = symlinkTarget
    }
}

public struct RemoteCapabilities: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let chmod = RemoteCapabilities(rawValue: 1 << 0)
    public static let resumeDownload = RemoteCapabilities(rawValue: 1 << 1)
    public static let resumeUpload = RemoteCapabilities(rawValue: 1 << 2)
    public static let atomicRename = RemoteCapabilities(rawValue: 1 << 3)
    public static let symlinks = RemoteCapabilities(rawValue: 1 << 4)
}
