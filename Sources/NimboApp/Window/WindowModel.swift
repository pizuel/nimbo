import SwiftUI
import Observation
import NimboCore

struct SidebarID: Hashable {
    enum Section: Hashable { case favorites, sites, recents }
    let section: Section
    let siteID: UUID
}

enum ActiveSheet: Identifiable {
    case editor(site: Site, isNew: Bool)
    case password(PasswordRequest)

    var id: String {
        switch self {
        case .editor(let site, let isNew): "editor-\(site.id)-\(isNew)"
        case .password(let request): "password-\(request.id)"
        }
    }
}

/// Per-window state: sidebar selection, the window's connection session and presented sheets.
@MainActor @Observable
final class WindowModel {
    let services: AppServices
    let actions = WorkspaceActions()

    var selection: SidebarID?
    private(set) var session: ConnectionSession?
    private(set) var isConnecting = false
    var sheet: ActiveSheet?
    var showQuickConnect = false
    var siteToDelete: Site?
    var searchText = ""
    var lastError: String?
    var showImporter = false
    var importMessage: String?

    @ObservationIgnored private var connectTask: Task<Void, Never>?

    init(services: AppServices) {
        self.services = services
    }

    // MARK: Derived

    var selectedSite: Site? {
        guard let id = selection?.siteID else { return nil }
        return services.sites.first { $0.id == id }
    }

    var isConnected: Bool { session?.status == .connected }

    /// Site id of the live session (sidebar dot).
    var connectedSiteID: UUID? { isConnected ? session?.site.id : nil }

    /// The workspace is shown while a session exists and nothing else is selected (or the selected site is the session's).
    var showsSession: Bool {
        guard let session else { return false }
        return selection == nil || selection?.siteID == session.site.id
    }

    var windowTitle: String {
        if showsSession, let session { return session.site.name.isEmpty ? session.site.host : session.site.name }
        return selectedSite?.name ?? "Nimbo FTP"
    }

    var windowSubtitle: String {
        if showsSession, let session { return "\(session.site.kind.displayName) · \(session.site.host)" }
        if let site = selectedSite { return "\(site.kind.displayName) · \(site.host)" }
        return ""
    }

    // MARK: Connecting

    func needsPassword(_ site: Site) -> Bool {
        if site.host == "mock" { return false }
        if site.kind == .sftp && site.sshAuth == .privateKey { return false }
        return site.password == nil
    }

    func connect(_ site: Site, password: String? = nil) {
        if needsPassword(site) && password == nil {
            sheet = .password(PasswordRequest(site: site))
            return
        }
        connectTask?.cancel()
        let previous = session
        let newSession = ConnectionSession(site: site, services: services)
        session = newSession
        isConnecting = true
        connectTask = Task { [weak self] in
            if let previous { await previous.disconnect() }
            await newSession.connect(password: password)
            guard let self else { return }
            if self.session === newSession {
                self.isConnecting = false
                if newSession.status == .connected { await self.services.markConnected(site) }
            }
        }
    }

    func connectSelected() {
        if let site = selectedSite { connect(site) }
    }

    func disconnect() {
        guard let current = session else { return }
        connectTask?.cancel()
        session = nil
        isConnecting = false
        actions.clear()
        Task { await current.disconnect() }
    }

    func quickConnect(kind: TransferProtocol, host: String, port: Int, username: String, password: String, ftpsMode: FTPSMode) {
        var site = Site(name: "", kind: kind, host: host)
        site.port = port
        site.username = username
        site.ftpsMode = ftpsMode
        site.name = username.isEmpty ? host : "\(username)@\(host)"
        selection = nil
        showQuickConnect = false
        connect(site, password: password)
    }

    func submitPassword(_ request: PasswordRequest, password: String) {
        sheet = nil
        connect(request.site, password: password)
    }

    // MARK: Import

    func importFileZilla(from url: URL) {
        Task {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let result = try FileZillaImporter.parse(try Data(contentsOf: url))
                let (added, duplicates) = try await services.importSites(result.sites)
                var lines = [fmt(appL("import.added", "Sitios importados: %d"), added)]
                if duplicates > 0 { lines.append(fmt(appL("import.duplicates", "Ya existían y se han omitido: %d"), duplicates)) }
                if result.unsupported > 0 { lines.append(fmt(appL("import.unsupported", "Con un protocolo no compatible (omitidos): %d"), result.unsupported)) }
                if result.passwordsSkipped > 0 { lines.append(fmt(appL("import.passwords", "Con contraseña protegida por FileZilla (se pedirá al conectar): %d"), result.passwordsSkipped)) }
                importMessage = lines.joined(separator: "\n")
            } catch { lastError = error.localizedDescription }
        }
    }

    // MARK: Site editing

    func newSite(prefilled: Site? = nil) {
        sheet = .editor(site: prefilled ?? Site(name: "", kind: .sftp, host: ""), isNew: true)
    }

    func edit(_ site: Site) {
        sheet = .editor(site: site, isNew: false)
    }

    func saveAsSite() {
        guard let current = session?.site else { return }
        var copy = current
        copy.id = UUID()
        newSite(prefilled: copy)
    }

    func duplicate(_ site: Site) {
        var copy = site
        copy.id = UUID()
        copy.name = fmt(appL("site.copy.name", "%@ (copia)"), site.name)
        copy.createdAt = Date()
        copy.lastConnectedAt = nil
        Task {
            do {
                try await services.saveSite(copy)
                selection = SidebarID(section: .sites, siteID: copy.id)
            } catch { lastError = error.localizedDescription }
        }
    }

    func toggleFavorite(_ site: Site) {
        var updated = site
        updated.isFavorite.toggle()
        Task {
            do { try await services.saveSite(updated) } catch { lastError = error.localizedDescription }
        }
    }

    func delete(_ site: Site) {
        Task {
            do {
                if session?.site.id == site.id { disconnect() }
                try await services.deleteSite(site.id)
                if selection?.siteID == site.id { selection = nil }
            } catch { lastError = error.localizedDescription }
        }
    }
}
