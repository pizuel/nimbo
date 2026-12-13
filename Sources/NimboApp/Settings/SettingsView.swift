import SwiftUI
import AppKit
import NimboCore

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettingsView()
                .tabItem { Label(setL("tab.general", "General"), systemImage: "gearshape") }
            TransferSettingsView()
                .tabItem { Label(setL("tab.transfers", "Transferencias"), systemImage: "arrow.up.arrow.down") }
            SecuritySettingsView()
                .tabItem { Label(setL("tab.security", "Seguridad"), systemImage: "lock.shield") }
        }
        .frame(width: 540, height: 460)
    }
}

struct GeneralSettingsView: View {
    @Environment(AppServices.self) private var services
    @AppStorage(SettingsKeys.showHiddenFiles) private var showHidden = false
    @AppStorage(SettingsKeys.defaultLocalPath) private var localPath = ""
    @AppStorage(SettingsKeys.dockBadge) private var dockBadge = true
    @AppStorage(SettingsKeys.notifyOnFinish) private var notify = true
    @Local private var picking = false
    @Local private var message: String?

    var body: some View {
        Form {
            Section(setL("general.files", "Archivos")) {
                Toggle(setL("general.hidden", "Mostrar archivos ocultos por defecto"), isOn: $showHidden)
                LabeledContent(setL("general.localFolder", "Carpeta local inicial")) {
                    HStack {
                        Text(verbatim: localPath.isEmpty ? setL("general.home", "Carpeta personal") : (localPath as NSString).abbreviatingWithTildeInPath)
                            .foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                        Button(setL("general.choose", "Elegir…")) { picking = true }
                        if !localPath.isEmpty {
                            Button(setL("general.reset", "Restablecer")) { localPath = "" }
                        }
                    }
                }
            }
            Section(setL("general.notifications", "Avisos")) {
                Toggle(setL("general.dockBadge", "Mostrar transferencias activas en el Dock"), isOn: $dockBadge)
                Toggle(setL("general.notify", "Notificar cuando termine la cola con la app en segundo plano"), isOn: $notify)
            }
            Section(setL("general.sites", "Sitios")) {
                HStack {
                    Button(setL("general.export", "Exportar sitios…")) { exportSites() }
                    Button(setL("general.import", "Importar sitios…")) { importSites() }
                }
                Text(verbatim: setL("general.export.note", "El archivo exportado puede contener contraseñas. Guárdalo en un lugar seguro."))
                    .font(.caption).foregroundStyle(.secondary)
                if let message { Text(verbatim: message).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .formStyle(.grouped)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { localPath = url.path }
        }
    }

    private func exportSites() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "nimbo-sitios.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do { try await services.siteStore.export(to: url); message = setL("general.export.done", "Sitios exportados.") }
            catch { message = error.localizedDescription }
        }
    }

    private func importSites() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                let imported = try await services.siteStore.import(from: url)
                for site in imported { try await services.saveSite(site) }
                message = fmt(setL("general.import.done", "Sitios importados: %lld."), imported.count)
            } catch { message = error.localizedDescription }
        }
    }
}

struct TransferSettingsView: View {
    @AppStorage(SettingsKeys.maxConcurrent) private var maxConcurrent = 3
    @AppStorage(SettingsKeys.maxRetries) private var maxRetries = 3
    @AppStorage(SettingsKeys.retryDelaySeconds) private var retryDelay = 2
    @AppStorage(SettingsKeys.conflictPolicy) private var conflictPolicy = ConflictPolicy.ask.rawValue
    @AppStorage(SettingsKeys.preserveDates) private var preserveDates = true

    var body: some View {
        Form {
            Section(setL("transfers.concurrency", "Simultaneidad")) {
                Stepper(value: $maxConcurrent, in: 1...8) {
                    LabeledContent(setL("transfers.parallel", "Transferencias simultáneas"), value: String(maxConcurrent))
                }
                Text(verbatim: setL("transfers.parallel.note", "Cada transferencia usa su propia conexión al servidor. Algunos servidores limitan las conexiones por usuario."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(setL("transfers.retries", "Reintentos")) {
                Stepper(value: $maxRetries, in: 0...10) {
                    LabeledContent(setL("transfers.retries.max", "Reintentos automáticos"), value: String(maxRetries))
                }
                Stepper(value: $retryDelay, in: 1...60) {
                    LabeledContent(setL("transfers.retries.delay", "Espera inicial"), value: fmt(setL("transfers.seconds", "%lld s"), retryDelay))
                }
            }
            Section(setL("transfers.conflicts", "Archivos existentes")) {
                Picker(setL("transfers.conflict.default", "Si el archivo ya existe"), selection: $conflictPolicy) {
                    ForEach(ConflictPolicy.allCases, id: \.rawValue) { Text(verbatim: Self.name($0)).tag($0.rawValue) }
                }
                Toggle(setL("transfers.dates", "Conservar la fecha de modificación"), isOn: $preserveDates)
            }
        }
        .formStyle(.grouped)
    }

    static func name(_ p: ConflictPolicy) -> String {
        switch p {
        case .ask: setL("policy.ask", "Preguntar")
        case .overwrite: setL("policy.overwrite", "Sobrescribir")
        case .resume: setL("policy.resume", "Reanudar")
        case .skip: setL("policy.skip", "Omitir")
        case .rename: setL("policy.rename", "Renombrar")
        case .overwriteIfNewer: setL("policy.newer", "Sobrescribir si es más reciente")
        }
    }
}

struct SecuritySettingsView: View {
    @Environment(AppServices.self) private var services
    @AppStorage(SettingsKeys.obfuscatePasswords) private var obfuscate = true
    @Local private var knownHosts: [KnownHost] = []
    @Local private var status: String?

    var body: some View {
        Form {
            Section(setL("security.passwords", "Contraseñas guardadas")) {
                Toggle(setL("security.obfuscate", "Ofuscar contraseñas en sites.json"), isOn: $obfuscate)
                    .onChange(of: obfuscate) { _, _ in
                        Task {
                            do { try await services.reapplySecretProtection() }
                            catch { status = error.localizedDescription }
                        }
                    }
                Label {
                    Text(verbatim: setL("security.tradeoff",
                        "Nimbo FTP no usa el Llavero de macOS: las contraseñas se guardan en archivos de tu carpeta de usuario, con permisos solo para ti. La ofuscación evita que se lean a simple vista o se compartan por error al copiar el archivo, pero no es cifrado real: quien pueda leer sites.json y master.key puede recuperarlas. Si no quieres guardar una contraseña, déjala vacía y se pedirá al conectar."))
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                .font(.callout)
                LabeledContent(setL("security.location", "Ubicación")) {
                    Button(setL("security.reveal", "Mostrar en Finder")) {
                        let dir = URL.nimboAppSupport
                        NSWorkspace.shared.activateFileViewerSelecting([dir.appending(path: "sites.json")])
                    }
                }
            }
            Section(setL("security.hostkeys", "Claves de servidor")) {
                Text(verbatim: setL("security.hostkeys.note", "Nimbo FTP recuerda la huella de cada servidor SFTP en el primer acceso y avisa si cambia. Olvida una huella si el servidor se ha reinstalado."))
                    .font(.callout).foregroundStyle(.secondary)
                if knownHosts.isEmpty {
                    Text(verbatim: setL("security.hosts.empty", "Aún no hay servidores recordados."))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(knownHosts) { entry in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: entry.port == 22 ? entry.host : "\(entry.host):\(entry.port)")
                                Text(verbatim: entry.fingerprint)
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                                    .lineLimit(1).truncationMode(.middle)
                                Text(verbatim: fmt(setL("security.hosts.added", "%@ · añadido %@"), entry.keyType,
                                                   entry.addedAt.formatted(date: .abbreviated, time: .omitted)))
                                    .font(.caption2).foregroundStyle(.tertiary)
                            }
                            Spacer()
                            Button(role: .destructive) {
                                Task {
                                    await services.knownHosts.forget(host: entry.host, port: entry.port)
                                    status = fmt(setL("security.forgotten", "Huella olvidada: %@"), entry.id)
                                    await reloadHosts()
                                }
                            } label: { Text(verbatim: setL("security.forget", "Olvidar")) }
                            .accessibilityLabel(Text(verbatim: fmt(setL("security.forget.label", "Olvidar la huella de %@"), entry.id)))
                        }
                    }
                }
                if let status { Text(verbatim: status).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .formStyle(.grouped)
        .task { await reloadHosts() }
    }

    private func reloadHosts() async {
        knownHosts = await services.knownHosts.all()
    }
}
