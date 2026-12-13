import Foundation

public enum RemoteError: Error, Sendable, Equatable, LocalizedError {
    case notConnected, connectionFailed(String), authenticationFailed, tlsFailure(String)
    case hostKeyRejected, hostKeyMismatch(expected: String, actual: String)
    case notFound(String), permissionDenied(String), alreadyExists(String), notEmpty(String)
    case timeout, cancelled, protocolError(code: Int, message: String), localIO(String), unsupported(String)

    /// connectionFailed, timeout, protocolError 421/425/426/450/451
    public var isTransient: Bool {
        switch self {
        case .connectionFailed, .timeout: true
        case .protocolError(let code, _): [421, 425, 426, 450, 451].contains(code)
        default: false
        }
    }

    public var errorDescription: String? {
        switch self {
        case .notConnected:
            return Self.tr("error.notConnected", "No hay conexión con el servidor.")
        case .connectionFailed(let m):
            return Self.tr("error.connectionFailed", "No se pudo conectar: %@", m)
        case .authenticationFailed:
            return Self.tr("error.authenticationFailed", "Usuario o contraseña incorrectos.")
        case .tlsFailure(let m):
            return Self.tr("error.tlsFailure", "Error de seguridad TLS: %@", m)
        case .hostKeyRejected:
            return Self.tr("error.hostKeyRejected", "Se ha rechazado la clave del servidor.")
        case .hostKeyMismatch(let e, let a):
            return Self.tr("error.hostKeyMismatch", "La clave del servidor ha cambiado (esperada %@, recibida %@).", e, a)
        case .notFound(let p):
            return Self.tr("error.notFound", "No se encontró «%@».", p)
        case .permissionDenied(let p):
            return Self.tr("error.permissionDenied", "Permiso denegado en «%@».", p)
        case .alreadyExists(let p):
            return Self.tr("error.alreadyExists", "«%@» ya existe.", p)
        case .notEmpty(let p):
            return Self.tr("error.notEmpty", "La carpeta «%@» no está vacía.", p)
        case .timeout:
            return Self.tr("error.timeout", "Se agotó el tiempo de espera.")
        case .cancelled:
            return Self.tr("error.cancelled", "Operación cancelada.")
        case .protocolError(let code, let m):
            return Self.tr("error.protocolError", "Error del servidor (%lld): %@", Int64(code), m)
        case .localIO(let m):
            return Self.tr("error.localIO", "Error en el disco local: %@", m)
        case .unsupported(let m):
            return Self.tr("error.unsupported", "Operación no admitida: %@", m)
        }
    }

    private static func tr(_ key: String, _ fallback: String, _ args: any CVarArg...) -> String {
        let format = Bundle.nimboCoreResources.localizedString(forKey: key, value: fallback, table: "CoreErrors")
        return args.isEmpty ? format : String(format: format, arguments: args)
    }
}
