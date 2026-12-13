import Foundation

public struct LogEntry: Sendable, Identifiable {
    public enum Kind: Sendable { case command, reply, info, error }
    public let id: UUID
    public let date: Date
    public let connection: String
    public let kind: Kind
    public let text: String
    public init(id: UUID = UUID(), date: Date = Date(), connection: String, kind: Kind, text: String) {
        self.id = id
        self.date = date
        self.connection = connection
        self.kind = kind
        self.text = text
    }
}

/// Barato y no bloqueante; los transportes REDACTAN "PASS ..." y nunca loguean secretos.
public protocol ProtocolLogger: Sendable { func log(_ entry: LogEntry) }

/// Logger que descarta todo (tests, valores por defecto).
public struct NullProtocolLogger: ProtocolLogger {
    public init() {}
    public func log(_ entry: LogEntry) {}
}
