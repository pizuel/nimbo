import Foundation
import NimboCore

/// Sample sites for UI development (`Nimbo --demo`, DEBUG). Persisted only to a throw-away temp directory.
enum DemoData {
    static func sites() -> [Site] {
        func site(_ name: String, _ kind: TransferProtocol, _ host: String, user: String, folder: String?,
                  color: SiteColor?, favorite: Bool = false, minutesAgo: Int? = nil, notes: String = "") -> Site {
            var s = Site(name: name, kind: kind, host: host)
            s.username = user
            s.folder = folder
            s.color = color
            s.isFavorite = favorite
            s.notes = notes
            s.password = StoredSecret(scheme: .plain, value: "demo")
            if let m = minutesAgo { s.lastConnectedAt = Date().addingTimeInterval(-Double(m) * 60) }
            return s
        }
        return [
            site("Servidor demo (mock)", .sftp, "mock", user: "demo", folder: nil, color: .teal, favorite: true, minutesAgo: 4,
                 notes: "Servidor en memoria para probar la interfaz sin red."),
            site("Web corporativa", .ftps, "ftp.example.org", user: "web", folder: "Clientes", color: .blue, favorite: true, minutesAgo: 90),
            site("Tienda online", .ftp, "ftp.example.net", user: "tienda", folder: "Clientes", color: .orange, minutesAgo: 60 * 26),
            site("Portfolio", .sftp, "sftp.example.com", user: "portfolio", folder: "Clientes", color: .purple),
            site("Servidor casero", .sftp, "192.0.2.10", user: "admin", folder: "Casa", color: .red, minutesAgo: 60 * 24 * 3),
            site("Copias de seguridad", .sftp, "192.0.2.11", user: "backup", folder: "Casa", color: .green),
            site("Hosting compartido", .ftp, "ftp.example.com", user: "web", folder: nil, color: .gray),
        ]
    }
}
