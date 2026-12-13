import SwiftUI
import UniformTypeIdentifiers
import NimboCore

struct RootView: View {
    @Environment(AppServices.self) private var services
    @Local private var model: WindowModel?

    var body: some View {
        Group {
            if let model {
                WindowContent(model: model)
            } else {
                Color.clear.onAppear {
                    let m = WindowModel(services: services)
                    model = m
                    #if DEBUG
                    DebugSnapshots.model = m
                    #endif
                }
            }
        }
        .frame(minWidth: 960, minHeight: 600)
    }
}

private struct WindowContent: View {
    @Environment(AppServices.self) private var services
    @Bindable var model: WindowModel
    @AppStorage(SettingsKeys.showQueue) private var showQueue = true

    var body: some View {
        NavigationSplitView {
            SidebarView(model: model)
                .searchable(text: $model.searchText, placement: .sidebar, prompt: Text(verbatim: appL("sidebar.search", "Buscar sitios")))
                .navigationSplitViewColumnWidth(min: 240, ideal: 280, max: 380)
        } detail: {
            DetailView(model: model)
        }
        .navigationTitle(model.windowTitle)
        .navigationSubtitle(model.windowSubtitle)
        .toolbar { WindowToolbar(model: model) }
        .focusedSceneValue(\.windowModel, model)
        .sheet(item: $model.sheet) { sheet in
            switch sheet {
            case .editor(let site, let isNew):
                SiteEditorView(site: site, isNew: isNew) { saved in
                    model.selection = SidebarID(section: saved.isFavorite ? .favorites : .sites, siteID: saved.id)
                }
            case .password(let request):
                PasswordPromptView(request: request) { model.submitPassword(request, password: $0) } onCancel: { model.sheet = nil }
            }
        }
        .hostKeyPrompt(services.hostKeyCoordinator, isEnabled: model.sheet == nil)
        .confirmationDialog(
            fmt(appL("delete.title", "¿Eliminar «%@»?"), model.siteToDelete?.name ?? ""),
            isPresented: Binding(get: { model.siteToDelete != nil }, set: { if !$0 { model.siteToDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button(appL("delete.confirm", "Eliminar sitio"), role: .destructive) {
                if let site = model.siteToDelete { model.delete(site) }
                model.siteToDelete = nil
            }
        } message: {
            Text(verbatim: appL("delete.message", "Solo se elimina el acceso guardado; no se borra nada en el servidor."))
        }
        .fileImporter(isPresented: $model.showImporter, allowedContentTypes: [.xml]) { result in
            if case .success(let url) = result { model.importFileZilla(from: url) }
        }
        .alert(appL("import.title", "Importación de FileZilla"), isPresented: Binding(get: { model.importMessage != nil }, set: { if !$0 { model.importMessage = nil } })) {
            Button(appL("error.ok", "Aceptar")) {}
        } message: { Text(verbatim: model.importMessage ?? "") }
        .alert(appL("error.title", "Ha ocurrido un error"), isPresented: Binding(get: { model.lastError != nil }, set: { if !$0 { model.lastError = nil } })) {
            Button(appL("error.ok", "Aceptar")) {}
        } message: { Text(verbatim: model.lastError ?? "") }
    }
}

struct WindowToolbar: ToolbarContent {
    @Bindable var model: WindowModel
    @AppStorage(SettingsKeys.showQueue) private var showQueue = true

    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            NimboMark(size: 24)
        }
        .sharedBackgroundVisibility(.hidden)
        ToolbarItemGroup(placement: .navigation) {
            if model.session != nil {
                Button { model.disconnect() } label: {
                    Label(appL("toolbar.disconnect", "Desconectar"), systemImage: "bolt.slash.fill")
                }
                .help(appL("toolbar.disconnect.help", "Cerrar la conexión"))
            } else {
                Button { model.connectSelected() } label: {
                    Label(appL("toolbar.connect", "Conectar"), systemImage: "bolt.fill")
                }
                .disabled(model.selectedSite == nil)
                .help(appL("toolbar.connect.help", "Conectar al sitio seleccionado"))
            }
            Button { model.showQuickConnect = true } label: {
                Label(appL("toolbar.quick", "Conexión rápida"), systemImage: "bolt.horizontal.circle")
            }
            .help(appL("toolbar.quick.help", "Conexión rápida (⌘K)"))
            .popover(isPresented: $model.showQuickConnect, arrowEdge: .bottom) {
                QuickConnectView { kind, host, port, user, pass, mode in
                    model.quickConnect(kind: kind, host: host, port: port, username: user, password: pass, ftpsMode: mode)
                }
            }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button { model.actions.refresh?() } label: {
                Label(appL("toolbar.refresh", "Actualizar"), systemImage: "arrow.clockwise")
            }
            .disabled(model.actions.refresh == nil).help(appL("toolbar.refresh.help", "Actualizar (⌘R)"))
            Button { model.actions.newFolder?() } label: {
                Label(appL("toolbar.newFolder", "Nueva carpeta"), systemImage: "folder.badge.plus")
            }
            .disabled(model.actions.newFolder == nil).help(appL("toolbar.newFolder.help", "Nueva carpeta remota (⇧⌘N)"))
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
        ToolbarItemGroup(placement: .primaryAction) {
            Button { model.actions.upload?() } label: {
                Label(appL("toolbar.upload", "Subir"), systemImage: "arrow.up.circle")
            }
            .disabled(model.actions.upload == nil).help(appL("toolbar.upload.help", "Subir la selección local"))
            Button { model.actions.download?() } label: {
                Label(appL("toolbar.download", "Descargar"), systemImage: "arrow.down.circle")
            }
            .disabled(model.actions.download == nil).help(appL("toolbar.download.help", "Descargar la selección remota"))
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
        ToolbarItem(placement: .primaryAction) {
            Button { showQueue.toggle() } label: {
                Label(appL("toolbar.queue", "Cola"), systemImage: showQueue ? "tray.full.fill" : "tray.full")
            }
            .disabled(!model.isConnected)
            .help(appL("toolbar.queue.help", "Mostrar u ocultar la cola (⌘⌥Q)"))
        }
    }
}
