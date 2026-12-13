import SwiftUI
import NimboCore

struct SidebarView: View {
    @Environment(AppServices.self) private var services
    @Bindable var model: WindowModel
    @Local private var collapsedFolders: Set<String> = []

    private var filtered: [Site] {
        let query = model.searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return services.sites }
        return services.sites.filter {
            $0.name.localizedStandardContains(query) || $0.host.localizedStandardContains(query)
                || ($0.folder ?? "").localizedStandardContains(query)
        }
    }

    private var favorites: [Site] {
        filtered.filter(\.isFavorite).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var recents: [Site] {
        Array(filtered.filter { $0.lastConnectedAt != nil }
            .sorted { ($0.lastConnectedAt ?? .distantPast) > ($1.lastConnectedAt ?? .distantPast) }.prefix(5))
    }

    private var folders: [(name: String, sites: [Site])] {
        let grouped = Dictionary(grouping: filtered.filter { !($0.folder ?? "").isEmpty }, by: { $0.folder ?? "" })
        return grouped.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { key in
            (key, grouped[key, default: []].sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
        }
    }

    private var rootSites: [Site] {
        filtered.filter { ($0.folder ?? "").isEmpty }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        List(selection: $model.selection) {
            if !favorites.isEmpty {
                Section(appL("sidebar.favorites", "Favoritos")) {
                    ForEach(favorites) { row($0, .favorites) }
                }
            }
            Section(appL("sidebar.sites", "Sitios")) {
                ForEach(rootSites) { row($0, .sites) }
                ForEach(folders, id: \.name) { folder in
                    DisclosureGroup(isExpanded: expansion(folder.name)) {
                        ForEach(folder.sites) { row($0, .sites) }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "folder.fill").foregroundStyle(.secondary)
                            Text(verbatim: folder.name)
                        }
                    }
                }
            }
            if !recents.isEmpty {
                Section(appL("sidebar.recents", "Recientes")) {
                    ForEach(recents) { row($0, .recents) }
                }
            }
        }
        .listStyle(.sidebar)
        .overlay {
            if services.sites.isEmpty && services.sitesLoaded {
                SidebarEmptyHint(model: model)
            } else if filtered.isEmpty && !services.sites.isEmpty {
                ContentUnavailableView.search(text: model.searchText)
            }
        }
        .contextMenu(forSelectionType: SidebarID.self) { ids in
            menu(for: ids)
        } primaryAction: { ids in
            if let site = site(for: ids.first) { model.connect(site) }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
        .accessibilityLabel(Text(verbatim: appL("sidebar.accessibility", "Barra lateral de sitios")))
    }

    private func expansion(_ name: String) -> Binding<Bool> {
        Binding(
            get: { !collapsedFolders.contains(name) || !model.searchText.isEmpty },
            set: { if $0 { collapsedFolders.remove(name) } else { collapsedFolders.insert(name) } })
    }

    private func site(for id: SidebarID?) -> Site? {
        guard let id else { return nil }
        return services.sites.first { $0.id == id.siteID }
    }

    private func row(_ site: Site, _ section: SidebarID.Section) -> some View {
        SiteRow(site: site, isConnected: model.connectedSiteID == site.id)
            .tag(SidebarID(section: section, siteID: site.id))
    }

    @ViewBuilder
    private func menu(for ids: Set<SidebarID>) -> some View {
        if let id = ids.first, ids.count == 1, let site = site(for: id) {
            Button(appL("menu.connect", "Conectar"), systemImage: "bolt.fill") { model.connect(site) }
            Divider()
            Button(appL("menu.edit", "Editar…"), systemImage: "pencil") { model.edit(site) }
            Button(appL("menu.duplicate", "Duplicar"), systemImage: "plus.square.on.square") { model.duplicate(site) }
            Button(site.isFavorite ? appL("menu.unfavorite", "Quitar de favoritos") : appL("menu.favorite", "Añadir a favoritos"),
                   systemImage: site.isFavorite ? "star.slash" : "star") { model.toggleFavorite(site) }
            Divider()
            Button(appL("menu.delete", "Eliminar…"), systemImage: "trash", role: .destructive) { model.siteToDelete = site }
        } else {
            Button(appL("menu.newSite", "Nuevo sitio…"), systemImage: "plus") { model.newSite() }
        }
    }

    private var bottomBar: some View {
        HStack(spacing: Theme.Spacing.s) {
            Button { model.newSite() } label: {
                Label(appL("sidebar.newSite", "Nuevo sitio"), systemImage: "plus")
                    .labelStyle(.iconOnly)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .help(appL("sidebar.newSite.help", "Nuevo sitio (⌘N)"))

            Button { model.showQuickConnect = true } label: {
                Label(appL("sidebar.quickConnect", "Conexión rápida"), systemImage: "bolt.fill")
                    .font(.callout)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
            .help(appL("sidebar.quickConnect.help", "Conexión rápida (⌘K)"))

            Spacer(minLength: 0)
        }
        .controlSize(.regular)
        .padding(.horizontal, Theme.Spacing.m)
        .padding(.vertical, Theme.Spacing.s)
    }
}

private struct SidebarEmptyHint: View {
    @Bindable var model: WindowModel

    var body: some View {
        VStack(spacing: Theme.Spacing.m) {
            Image(systemName: "server.rack")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(.tertiary)
            Text(verbatim: appL("sidebar.empty.title", "Aún no hay sitios"))
                .font(.headline)
                .foregroundStyle(.secondary)
            Text(verbatim: appL("sidebar.empty.body", "Guarda tus servidores para conectarte con un doble clic."))
                .font(.callout)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
            Button(appL("sidebar.empty.action", "Añadir sitio")) { model.newSite() }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
        }
        .padding(Theme.Spacing.xl)
    }
}
