import SwiftUI
import NimboCore

/// Detail column: workspace (connected), progress / error (session states), site card or empty state.
struct DetailView: View {
    @Bindable var model: WindowModel

    var body: some View {
        Group {
            if model.showsSession, let session = model.session {
                SessionHostView(model: model, session: session)
            } else if let site = model.selectedSite {
                SiteCardView(site: site, model: model)
            } else {
                NoConnectionView(model: model)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct SessionHostView: View {
    @Bindable var model: WindowModel
    let session: ConnectionSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        switch session.status {
        case .connected:
            ConnectedWorkspaceView(session: session)
                .environment(model.actions)
                .transition(reduceMotion ? .identity : .opacity)
        case .failed(let message):
            ContentUnavailableView {
                Label { Text(verbatim: appL("detail.failed.title", "No se pudo conectar")) } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
            } description: {
                Text(verbatim: message)
            } actions: {
                HStack {
                    Button(appL("detail.retry", "Reintentar")) { model.connect(session.site, password: nil) }
                        .buttonStyle(.borderedProminent)
                    if session.site.password != nil || model.needsPassword(session.site) {
                        Button(appL("detail.enterPassword", "Contraseña…")) {
                            model.sheet = .password(PasswordRequest(site: session.site, isRetry: true, message: message))
                        }
                    }
                    if model.services.sites.contains(where: { $0.id == session.site.id }) {
                        Button(appL("detail.editSite", "Editar sitio…")) { model.edit(session.site) }
                    } else {
                        Button(appL("detail.saveSite", "Guardar como sitio…")) { model.saveAsSite() }
                    }
                    Button(appL("detail.close", "Cerrar")) { model.disconnect() }
                }
            }
        case .connecting, .disconnected:
            VStack(spacing: Theme.Spacing.l) {
                ProgressView().controlSize(.large)
                Text(verbatim: fmt(appL("detail.connecting", "Conectando a %@…"), session.site.host))
                    .font(.title3).foregroundStyle(.secondary)
                Button(appL("detail.cancel", "Cancelar")) { model.disconnect() }
            }
        }
    }
}

struct NoConnectionView: View {
    @Bindable var model: WindowModel

    var body: some View {
        ContentUnavailableView {
            VStack(spacing: Theme.Spacing.m) {
                HeroSymbol(systemName: "externaldrive.connected.to.line.below", size: 64)
                Text(verbatim: appL("empty.title", "Sin conexión")).font(.title2.weight(.semibold))
            }
        } description: {
            Text(verbatim: appL("empty.description", "Elige un sitio en la barra lateral o conéctate a un servidor al momento."))
        } actions: {
            HStack(spacing: Theme.Spacing.m) {
                Button { model.showQuickConnect = true } label: {
                    Label(appL("empty.quick", "Conexión rápida"), systemImage: "bolt.fill")
                }
                .buttonStyle(.borderedProminent)
                Button { model.newSite() } label: {
                    Label(appL("empty.newSite", "Nuevo sitio"), systemImage: "plus")
                }
            }
            .controlSize(.large)
            HStack(spacing: Theme.Spacing.l) {
                Text(verbatim: appL("empty.shortcut.quick", "⌘K  Conexión rápida"))
                Text(verbatim: appL("empty.shortcut.new", "⌘N  Nuevo sitio"))
            }
            .font(.caption).foregroundStyle(.tertiary)
        }
    }
}

struct SiteCardView: View {
    let site: Site
    @Bindable var model: WindowModel

    var body: some View {
        ScrollView {
            VStack(spacing: Theme.Spacing.xl) {
                VStack(spacing: Theme.Spacing.m) {
                    SiteTile(color: site.color, size: 72)
                    Text(verbatim: site.name.isEmpty ? site.host : site.name).font(.title.weight(.semibold))
                    HStack(spacing: Theme.Spacing.s) {
                        ProtocolBadge(kind: site.kind)
                        Text(verbatim: "\(site.host):\(site.port)").font(.callout.monospaced()).foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: Theme.Spacing.m) {
                    Button { model.connect(site) } label: {
                        Label(appL("card.connect", "Conectar"), systemImage: "bolt.fill").frame(minWidth: 100)
                    }
                    .buttonStyle(.borderedProminent)
                    Button { model.edit(site) } label: {
                        Label(appL("card.edit", "Editar…"), systemImage: "pencil")
                    }
                }
                .controlSize(.large)

                Form {
                    Section {
                        LabeledContent(appL("card.user", "Usuario"), value: site.username.isEmpty ? "—" : site.username)
                        LabeledContent(appL("card.auth", "Autenticación")) {
                            Text(verbatim: authDescription)
                        }
                        if let path = site.initialRemotePath { LabeledContent(appL("card.remotePath", "Ruta inicial"), value: path) }
                        if let folder = site.folder { LabeledContent(appL("card.folder", "Carpeta"), value: folder) }
                        LabeledContent(appL("card.lastConnected", "Última conexión")) {
                            if let date = site.lastConnectedAt { Text(date, format: .relative(presentation: .named)) }
                            else { Text(verbatim: appL("card.never", "Nunca")) }
                        }
                    }
                    if !site.notes.isEmpty {
                        Section(appL("card.notes", "Notas")) { Text(verbatim: site.notes).textSelection(.enabled) }
                    }
                }
                .formStyle(.grouped)
                .scrollDisabled(true)
                .frame(maxWidth: 480)
            }
            .padding(Theme.Spacing.xl)
            .frame(maxWidth: .infinity)
        }
    }

    private var authDescription: String {
        if site.kind == .sftp && site.sshAuth == .privateKey { return appL("card.auth.key", "Clave privada") }
        return site.password != nil ? appL("card.auth.saved", "Contraseña guardada") : appL("card.auth.ask", "Se pregunta al conectar")
    }
}
