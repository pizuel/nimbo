import Foundation

/// Localised fragments embedded in `RemoteError` payloads by the FTP transport (table `CoreErrors`, keys `ftp.*`).
enum FTPStrings {
    private static func tr(_ key: String, _ fallback: String) -> String {
        Bundle.nimboCoreResources.localizedString(forKey: key, value: fallback, table: "CoreErrors")
    }

    static var resumeUnsupported: String { tr("ftp.resumeUnsupported", "El servidor no permite reanudar transferencias.") }
    static var chmodUnsupported: String { tr("ftp.chmodUnsupported", "El servidor no admite cambiar permisos (SITE CHMOD).") }
    static var invalidName: String { tr("ftp.invalidName", "El nombre contiene caracteres de control no válidos.") }
    static var wrongProtocol: String { tr("ftp.wrongProtocol", "FTPFileSystem solo admite conexiones FTP y FTPS.") }
    static var libcurlInit: String { tr("ftp.libcurlInit", "No se pudo inicializar libcurl.") }
    static var offsetBeyondEnd: String { tr("ftp.offsetBeyondEnd", "El desplazamiento de reanudación supera el tamaño del fichero local.") }
}
