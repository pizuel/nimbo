import Foundation

public struct HostKeyInfo: Sendable, Hashable {
    public var host: String
    public var port: Int
    public var keyType: String
    public var fingerprintSHA256: String   // "SHA256:base64" estilo OpenSSH
    public init(host: String, port: Int, keyType: String, fingerprintSHA256: String) {
        self.host = host
        self.port = port
        self.keyType = keyType
        self.fingerprintSHA256 = fingerprintSHA256
    }
}

public enum HostKeyDecision: Sendable { case trustOnce, trustAndRemember, reject }

public protocol HostKeyVerifier: Sendable {
    /// `known` = huella guardada para host:port.
    func verify(_ key: HostKeyInfo, known: String?) async -> HostKeyDecision
}
