import SwiftUI
import AppKit
import UniformTypeIdentifiers
import NimboCore

/// File pane used for both sides ("Este Mac" and the remote server).
struct FilePaneView: View {
    @Bindable var model: BrowserModel
    let session: ConnectionSession
    @StateObject private var dropBox = Box(false)

    private var side: PaneSide { model.side }
    private var isFocused: Bool { session.focusedSide == side }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ZStack(alignment: .top) {
                content
                VStack(spacing: 6) {
                    if let error = model.loadError { errorBanner(error) }
                    if let busy = model.busyMessage { busyBanner(busy) }
                }
                .padding(8)
            }
            Divider()
            statusBar
        }
        .background(.background)
        .overlay { dropOverlay }
        .simultaneousGesture(TapGesture().onEnded { session.focusedSide = side })
        .modifier(PaneDropModifier(model: model, session: session, targeted: $dropBox.value))
        .sheet(item: sheetBinding) { dialog in dialogView(dialog) }
        .alert(bs("browser.delete.title", "¿Eliminar elementos?"), isPresented: deleteBinding, presenting: deleteItems) { items in
            Button(bs("browser.delete.confirm", "Eliminar"), role: .destructive) { model.delete(items) }
            Button(bs("browser.dialog.cancel", "Cancelar"), role: .cancel) {}
        } message: { items in Text(deleteMessage(items)) }
        .alert(bs("browser.error.title", "No se pudo completar la operación"), isPresented: errorBinding) {
            Button(bs("browser.dialog.ok", "Aceptar"), role: .cancel) {}
        } message: { Text(model.operationError ?? "") }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(side == .local ? bs("browser.local.title", "Este Mac") : bs("browser.remote.title", "Servidor"))
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            titleMenu
            Button { model.goUp() } label: { Image(systemName: "chevron.up") }
                .buttonStyle(.borderless)
                .disabled(!model.canGoUp)
                .keyboardShortcut(isFocused ? KeyboardShortcut(.upArrow, modifiers: .command) : nil)
                .help(bs("browser.up", "Carpeta superior (⌘↑)"))
                .accessibilityLabel(bs("browser.up.label", "Carpeta superior"))
            PathBar(model: model)
            HStack(spacing: 4) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).font(.caption)
                TextField(bs("browser.filter", "Filtrar"), text: $model.filter)
                    .textFieldStyle(.plain)
                    .frame(width: 96)
                if !model.filter.isEmpty {
                    Button { model.filter = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(bs("browser.filter.clear", "Borrar filtro"))
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.quaternary.opacity(0.6), in: Capsule())
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    @ViewBuilder private var titleMenu: some View {
        if side == .local {
            Menu {
                ForEach(Array(LocalBrowserModel.places.enumerated()), id: \.offset) { _, place in
                    Button { model.navigate(to: place.url.path) } label: {
                        Label(place.title(), systemImage: place.symbol)
                    }
                }
            } label: {
                Label(bs("browser.local.title", "Este Mac"), systemImage: "laptopcomputer")
                    .font(.headline)
                    .foregroundStyle(isFocused ? Color.accentColor : Color.primary)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        } else {
            HStack(spacing: 6) {
                Image(systemName: "server.rack").foregroundStyle(isFocused ? Color.accentColor : Color.secondary)
                Text(verbatim: session.site.name.isEmpty ? session.site.host : session.site.name)
                    .font(.headline)
                    .lineLimit(1)
                ProtocolBadge(kind: session.site.kind)
            }
            .fixedSize()
        }
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        ZStack {
            table
            if model.displayed.isEmpty {
                if model.isLoading && model.entries.isEmpty {
                    ProgressView().controlSize(.large)
                } else if model.loadError == nil {
                    if !model.filter.isEmpty {
                        ContentUnavailableView.search(text: model.filter)
                    } else {
                        ContentUnavailableView(bs("browser.empty.title", "Carpeta vacía"), systemImage: "folder",
                                               description: Text(model.hiddenCount > 0
                                                                 ? bs("browser.empty.hidden", "Hay elementos ocultos. Activa «Mostrar ocultos».")
                                                                 : bs("browser.empty.hint", "Arrastra ficheros aquí para subirlos.")))
                    }
                }
            }
        }
        .allowsHitTesting(true)
    }

    private var table: some View {
        Table(of: FileEntry.self, selection: $model.selection, sortOrder: $model.sortOrder) {
            TableColumn(bs("browser.column.name", "Nombre"), value: \.name, comparator: .localizedStandard) { e in
                HStack(spacing: 7) {
                    Image(systemName: e.symbolName)
                        .foregroundStyle(e.symbolColor)
                        .frame(width: 18)
                    Text(verbatim: e.name).lineLimit(1).truncationMode(.middle)
                    if let target = e.symlinkTarget {
                        Text(verbatim: "→ " + target).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
                    }
                }
                .opacity(e.isHidden ? 0.55 : 1)
            }
            .width(min: 140, ideal: 240)
            TableColumn(bs("browser.column.size", "Tamaño"), value: \.sortSize) { e in
                Text(verbatim: e.isDirectory ? "—" : (e.size.map(BrowserFormat.bytes) ?? "—"))
                    .monospacedDigit().foregroundStyle(.secondary)
            }
            .width(min: 60, ideal: 80)
            TableColumn(bs("browser.column.modified", "Modificado"), value: \.sortDate) { e in
                Text(verbatim: BrowserFormat.modified(e.modified)).foregroundStyle(.secondary).lineLimit(1)
            }
            .width(min: 90, ideal: 130)
            TableColumn(bs("browser.column.permissions", "Permisos"), value: \.sortPermissions) { e in
                Text(verbatim: BrowserFormat.permissions(e.permissions, kind: e.kind))
                    .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
            }
            .width(min: 80, ideal: 90)
            .defaultVisibility(side == .remote ? .visible : .hidden)
        } rows: {
            ForEach(model.displayed) { e in
                if side == .local {
                    TableRow(e)
                        .draggable(URL(fileURLWithPath: e.path))
                        .dropDestination(for: RemoteDragItem.self) { items in
                            session.download(items: items, into: e.isDirectory ? e.path : nil)
                        }
                } else {
                    TableRow(e)
                        .draggable(RemoteDragItem(siteID: session.site.id, path: e.path, name: e.name, isDirectory: e.isDirectory))
                        .dropDestination(for: URL.self) { urls in
                            session.upload(urls: urls, into: e.isDirectory ? e.path : nil)
                        }
                }
            }
        }
        .alternatingRowBackgrounds(.disabled)
        .contextMenu(forSelectionType: String.self) { ids in
            contextMenu(for: ids)
        } primaryAction: { ids in
            if let id = ids.first, let e = model.entry(forID: id) { model.open(e) }
        }
        .onDeleteCommand { requestDelete(model.selectedEntries) }
        .onChange(of: model.selection) { _, _ in session.focusedSide = side }
        .background { hiddenShortcuts }
    }

    /// F2 renames the selected item (only in the focused pane, to avoid ambiguous shortcuts).
    private var hiddenShortcuts: some View {
        Button("") {
            if model.selectedEntries.count == 1 { model.dialog = .rename(model.selectedEntries[0]) }
        }
        .keyboardShortcut(isFocused ? KeyboardShortcut(KeyEquivalent(Character(UnicodeScalar(NSF2FunctionKey)!)), modifiers: []) : nil)
        .opacity(0)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func contextMenu(for ids: Set<String>) -> some View {
        let items = ids.compactMap { model.entry(forID: $0) }
        if items.isEmpty {
            Button { model.dialog = .newFolder } label: { Label(bs("browser.menu.newFolder", "Nueva carpeta"), systemImage: "folder.badge.plus") }
            Button { model.refresh() } label: { Label(bs("browser.menu.refresh", "Actualizar"), systemImage: "arrow.clockwise") }
        } else {
            if items.count == 1, let e = items.first, e.isDirectory {
                Button { model.open(e) } label: { Label(bs("browser.menu.open", "Abrir"), systemImage: "folder") }
            }
            if side == .local {
                Button { session.upload(items) } label: { Label(bs("browser.menu.upload", "Subir"), systemImage: "arrow.up.circle") }
                    .disabled(!session.isConnected)
            } else {
                Button { session.download(items) } label: { Label(bs("browser.menu.download", "Descargar"), systemImage: "arrow.down.circle") }
            }
            Divider()
            if items.count == 1, let e = items.first {
                Button { model.dialog = .rename(e) } label: { Label(bs("browser.menu.rename", "Renombrar…"), systemImage: "pencil") }
                if side == .remote && model.supportsPermissions {
                    Button { model.dialog = .permissions(e) } label: { Label(bs("browser.menu.permissions", "Permisos…"), systemImage: "lock.shield") }
                }
            }
            Button { model.copyPaths(items) } label: { Label(bs("browser.menu.copyPath", "Copiar ruta"), systemImage: "doc.on.doc") }
            if side == .local {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting(items.map { URL(fileURLWithPath: $0.path) })
                } label: { Label(bs("browser.menu.showInFinder", "Mostrar en Finder"), systemImage: "magnifyingglass") }
            }
            Divider()
            Button { model.dialog = .newFolder } label: { Label(bs("browser.menu.newFolder", "Nueva carpeta"), systemImage: "folder.badge.plus") }
            Button(role: .destructive) { requestDelete(items) } label: {
                Label(side == .local ? bs("browser.menu.trash", "Mover a la Papelera") : bs("browser.menu.delete", "Eliminar…"), systemImage: "trash")
            }
        }
    }

    // MARK: Banners

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(message).font(.callout).lineLimit(3).frame(maxWidth: .infinity, alignment: .leading)
            Button(bs("browser.retry", "Reintentar")) { model.retry() }
                .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .glassEffect(.regular.tint(.orange.opacity(0.18)), in: .rect(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }

    private func busyBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(message).font(.callout).lineLimit(1)
            Spacer()
            Button(bs("browser.dialog.cancel", "Cancelar")) { model.cancelOperation() }.controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: .rect(cornerRadius: 12))
    }

    // MARK: Status bar

    private var statusBar: some View {
        HStack(spacing: 8) {
            if model.isLoading { ProgressView().controlSize(.mini) }
            Text(statusText).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            Toggle(isOn: $model.showHidden) {
                Label(bs("browser.showHidden", "Mostrar ocultos"), systemImage: model.showHidden ? "eye" : "eye.slash")
            }
            .toggleStyle(.button)
            .buttonStyle(.borderless)
            .controlSize(.small)
            .font(.caption)
            .help(bs("browser.showHidden", "Mostrar ocultos"))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }

    private var statusText: String {
        let n = model.itemCount
        var text = n == 1 ? bs("browser.status.one", "1 elemento") : bs("browser.status.many", "\(n) elementos")
        let sel = model.selection.count
        if sel > 0 {
            text += " · " + (sel == 1 ? bs("browser.status.selOne", "1 seleccionado") : bs("browser.status.selMany", "\(sel) seleccionados"))
            if model.selectionBytes > 0 { text += " (" + BrowserFormat.bytes(model.selectionBytes) + ")" }
        }
        return text
    }

    // MARK: Dialogs

    @ViewBuilder private func dialogView(_ dialog: PaneDialog) -> some View {
        switch dialog {
        case .newFolder:
            NameDialog(title: bs("browser.newFolder.title", "Nueva carpeta"),
                       confirmTitle: bs("browser.newFolder.create", "Crear"), symbol: "folder.badge.plus",
                       model: model, initialName: bs("browser.newFolder.default", "carpeta sin título")) { model.createFolder(named: $0) }
        case .rename(let e):
            NameDialog(title: bs("browser.rename.title", "Renombrar"), confirmTitle: bs("browser.rename.confirm", "Renombrar"),
                       symbol: "pencil", model: model, excluding: e, initialName: e.name) { model.rename(e, to: $0) }
        case .permissions(let e):
            PermissionsDialog(entry: e) { model.setPermissions(e, mode: $0) }
        case .delete:
            EmptyView()
        }
    }

    /// Delete is confirmed with an alert, not a sheet: a sheet for it would cover the alert and block it.
    private var sheetBinding: Binding<PaneDialog?> {
        Binding(
            get: { if case .delete = model.dialog { return nil } else { return model.dialog } },
            set: { if $0 == nil, deleteItems == nil { model.dialog = nil } }
        )
    }

    private var deleteItems: [FileEntry]? {
        if case .delete(let items) = model.dialog { return items }
        return nil
    }

    private var deleteBinding: Binding<Bool> {
        Binding(get: { deleteItems != nil }, set: { if !$0, deleteItems != nil { model.dialog = nil } })
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { model.operationError != nil }, set: { if !$0 { model.operationError = nil } })
    }

    private func requestDelete(_ items: [FileEntry]) {
        guard !items.isEmpty else { return }
        model.dialog = .delete(items)
    }

    private func deleteMessage(_ items: [FileEntry]) -> String {
        let name = items.count == 1 ? "«\(items[0].name)»" : bs("browser.delete.nItems", "\(items.count) elementos")
        if side == .local { return bs("browser.delete.localMessage", "\(name) se moverá a la Papelera.") }
        return bs("browser.delete.remoteMessage", "\(name) se eliminará del servidor. Esta acción no se puede deshacer.")
    }

    // MARK: Drop overlay

    @ViewBuilder private var dropOverlay: some View {
        if dropBox.value {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, dash: [8, 5]))
                .background(Color.accentColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    Label(side == .remote
                          ? bs("browser.drop.upload", "Soltar para subir a \(model.path)")
                          : bs("browser.drop.download", "Soltar para descargar a \(BrowserFormat.abbreviatedPath(model.path))"),
                          systemImage: side == .remote ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                        .font(.headline)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .glassEffect(.regular, in: .capsule)
                }
                .padding(4)
                .allowsHitTesting(false)
                .transition(.opacity)
        }
    }
}

/// Pane-level drop target: Finder / local pane -> remote pane uploads, remote items -> local pane download.
private struct PaneDropModifier: ViewModifier {
    let model: BrowserModel
    let session: ConnectionSession
    let targeted: Binding<Bool>

    func body(content: Content) -> some View {
        if model.side == .remote {
            content.dropDestination(for: URL.self) { urls, _ in
                session.upload(urls: urls)
                return true
            } isTargeted: { targeted.wrappedValue = $0 }
        } else {
            content.dropDestination(for: RemoteDragItem.self) { items, _ in
                session.download(items: items)
                return true
            } isTargeted: { targeted.wrappedValue = $0 }
        }
    }
}
