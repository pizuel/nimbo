import Foundation
import Observation
import SwiftUI
import NimboCore

/// Dialogs a pane can present. Driven from the model so that toolbar actions (W5) can open them too.
enum PaneDialog: Identifiable {
    case newFolder
    case rename(FileEntry)
    case delete([FileEntry])
    case permissions(FileEntry)

    var id: String {
        switch self {
        case .newFolder: "new"
        case .rename(let e): "rename:\(e.path)"
        case .delete(let es): "delete:\(es.map(\.path).joined(separator: "|"))"
        case .permissions(let e): "perm:\(e.path)"
        }
    }
}

/// State shared by the local and the remote file pane: current folder, listing, sort/filter, selection,
/// loading/error states and the folder-level operations. Subclasses provide the actual I/O.
@MainActor @Observable
class BrowserModel {
    let side: PaneSide

    /// Folder currently shown (POSIX path; remote paths are absolute remote paths).
    private(set) var path: String
    private(set) var entries: [FileEntry] = []
    private(set) var displayed: [FileEntry] = []
    private(set) var isLoading = false
    /// Message of the banner shown when listing fails; `retryPath` is the folder that failed.
    private(set) var loadError: String?
    private(set) var retryPath: String?
    /// Short description of a long running operation (recursive delete...), nil when idle.
    private(set) var busyMessage: String?
    /// Failure of a mutating operation (rename, delete...), shown in an alert.
    var operationError: String?
    var dialog: PaneDialog?
    var selection: Set<String> = [] { didSet { if selection != oldValue { selectionDidChange() } } }
    private(set) var selectionBytes: Int64 = 0

    var filter = "" { didSet { if filter != oldValue { rebuild() } } }
    var showHidden: Bool { didSet { if showHidden != oldValue { UserDefaults.standard.set(showHidden, forKey: hiddenKey); rebuild() } } }
    var sortOrder: [KeyPathComparator<FileEntry>] = [KeyPathComparator(\FileEntry.name, comparator: .localizedStandard)] {
        didSet { rebuild() }
    }
    /// Remote model only: whether the server accepts chmod.
    var supportsPermissions: Bool { false }
    var isAvailable: Bool { true }

    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var hiddenKey: String { "browser.showHidden.\(side.rawValue)" }
    @ObservationIgnored private var rawSelectionIDs: Set<String> = []

    init(side: PaneSide, path: String) {
        self.side = side
        self.path = path
        self.showHidden = UserDefaults.standard.bool(forKey: "browser.showHidden.\(side.rawValue)")
    }

    // MARK: Overridable I/O

    func fetch(_ path: String) async throws -> [FileEntry] { [] }
    func childPath(_ name: String) -> String { path }
    func parentPath(of path: String) -> String { path }
    func isRootPath(_ path: String) -> Bool { path == "/" }
    func performCreateFolder(_ name: String) async throws {}
    func performRename(_ entry: FileEntry, to newName: String) async throws {}
    func performDelete(_ entries: [FileEntry], progress: @escaping @MainActor (String) -> Void) async throws {}
    func performSetPermissions(_ entry: FileEntry, mode: UInt16) async throws {}

    // MARK: Navigation

    var canGoUp: Bool { !isRootPath(path) }

    func navigate(to target: String) {
        load(target, select: [])
    }

    func goUp() {
        guard canGoUp else { return }
        let from = path
        load(parentPath(of: path), select: [from])
    }

    func refresh() {
        load(path, select: selection, keepScroll: true)
    }

    func open(_ entry: FileEntry) {
        if entry.isDirectory { navigate(to: entry.path) }
    }

    func retry() {
        load(retryPath ?? path, select: [])
    }

    func setInitialPath(_ p: String) {
        path = p
    }

    func load(_ target: String, select: Set<String>, keepScroll: Bool = false) {
        guard isAvailable else { return }
        loadTask?.cancel()
        generation += 1
        let gen = generation
        isLoading = true
        loadError = nil
        retryPath = nil
        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let list = try await self.fetch(target)
                guard gen == self.generation, !Task.isCancelled else { return }
                self.path = target
                self.entries = list
                self.rebuild()
                self.selection = select.intersection(Set(list.map(\.id)))
                self.isLoading = false
            } catch {
                guard gen == self.generation, !Task.isCancelled else { return }
                if let remoteError = error as? RemoteError, remoteError == .cancelled { return }
                self.loadError = error.browserMessage
                self.retryPath = target
                self.isLoading = false
            }
        }
    }

    // MARK: Listing pipeline

    func rebuild() {
        var list = entries
        if !showHidden { list.removeAll { $0.isHidden } }
        let needle = filter.trimmingCharacters(in: .whitespaces)
        if !needle.isEmpty { list = list.filter { $0.name.localizedStandardContains(needle) } }
        // Folders always come first, then the user's sort inside each group.
        let dirs = list.filter { $0.kind == .directory }.sorted(using: sortOrder)
        let files = list.filter { $0.kind != .directory }.sorted(using: sortOrder)
        displayed = dirs + files
        if !selection.isEmpty {
            let ids = Set(displayed.map(\.id))
            if !selection.isSubset(of: ids) { selection = selection.intersection(ids) }
        }
        selectionDidChange()
    }

    private func selectionDidChange() {
        selectionBytes = selectedEntries.reduce(0) { $0.addingClamped($1.isDirectory ? 0 : ($1.size ?? 0)) }
    }

    var selectedEntries: [FileEntry] {
        guard !selection.isEmpty else { return [] }
        return displayed.filter { selection.contains($0.id) }
    }

    func entry(forID id: String) -> FileEntry? { displayed.first { $0.id == id } }

    var itemCount: Int { displayed.count }
    var hiddenCount: Int { showHidden ? 0 : entries.filter(\.isHidden).count }

    // MARK: Operations

    func validate(name: String, excluding: FileEntry? = nil) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return bs("browser.error.emptyName", "El nombre no puede estar vacío.") }
        if trimmed.contains("/") { return bs("browser.error.slashInName", "El nombre no puede contener «/».") }
        if trimmed == "." || trimmed == ".." { return bs("browser.error.invalidName", "Nombre no válido.") }
        if entries.contains(where: { $0.name == trimmed && $0.id != excluding?.id }) {
            return bs("browser.error.nameExists", "Ya existe un elemento con ese nombre.")
        }
        return nil
    }

    func createFolder(named name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let newPath = childPath(trimmed)
        run(bs("browser.busy.creating", "Creando carpeta…")) {
            try await self.performCreateFolder(trimmed)
        } then: { self.load(self.path, select: [newPath]) }
    }

    func rename(_ entry: FileEntry, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespaces)
        let newPath = (entry.path as NSString).deletingLastPathComponent
        let target = newPath == "/" ? "/" + trimmed : newPath + "/" + trimmed
        run(bs("browser.busy.renaming", "Renombrando…")) {
            try await self.performRename(entry, to: trimmed)
        } then: { self.load(self.path, select: [target]) }
    }

    func delete(_ items: [FileEntry]) {
        run(bs("browser.busy.deleting", "Eliminando…")) {
            try await self.performDelete(items) { message in self.busyMessage = message }
        } then: { self.load(self.path, select: []) }
    }

    func setPermissions(_ entry: FileEntry, mode: UInt16) {
        run(bs("browser.busy.permissions", "Cambiando permisos…")) {
            try await self.performSetPermissions(entry, mode: mode)
        } then: { self.load(self.path, select: [entry.id]) }
    }

    @ObservationIgnored private var opTask: Task<Void, Never>?

    private func run(_ message: String, _ work: @escaping () async throws -> Void, then: @escaping () -> Void) {
        busyMessage = message
        opTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await work()
                self.busyMessage = nil
                then()
            } catch {
                self.busyMessage = nil
                if let e = error as? RemoteError, e == .cancelled {} else { self.operationError = error.browserMessage }
                self.load(self.path, select: self.selection)
            }
        }
    }

    func cancelOperation() { opTask?.cancel() }

    // MARK: Clipboard

    func copyPaths(_ items: [FileEntry]) {
        let text = items.map(\.path).joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

// MARK: - Local

@MainActor @Observable
final class LocalBrowserModel: BrowserModel {
    init(startPath: String? = nil) {
        let start = startPath.flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil }
            ?? FileManager.default.homeDirectoryForCurrentUser.path
        super.init(side: .local, path: start)
    }

    override func fetch(_ path: String) async throws -> [FileEntry] {
        try await Task.detached(priority: .userInitiated) { try LocalDisk.list(path) }.value
    }

    override func childPath(_ name: String) -> String {
        path == "/" ? "/" + name : path + "/" + name
    }

    override func parentPath(of path: String) -> String {
        let p = (path as NSString).deletingLastPathComponent
        return p.isEmpty ? "/" : p
    }

    override func performCreateFolder(_ name: String) async throws {
        do {
            try FileManager.default.createDirectory(atPath: childPath(name), withIntermediateDirectories: false)
        } catch { throw RemoteError.localIO(error.localizedDescription) }
    }

    override func performRename(_ entry: FileEntry, to newName: String) async throws {
        let target = (entry.path as NSString).deletingLastPathComponent + "/" + newName
        do { try FileManager.default.moveItem(atPath: entry.path, toPath: target) }
        catch { throw RemoteError.localIO(error.localizedDescription) }
    }

    /// Local deletion always goes to the Trash.
    override func performDelete(_ entries: [FileEntry], progress: @escaping @MainActor (String) -> Void) async throws {
        for e in entries {
            do { try FileManager.default.trashItem(at: URL(fileURLWithPath: e.path), resultingItemURL: nil) }
            catch { throw RemoteError.localIO(error.localizedDescription) }
        }
    }

    static let places: [(title: () -> String, symbol: String, url: URL)] = {
        let fm = FileManager.default
        func dir(_ d: FileManager.SearchPathDirectory) -> URL? { fm.urls(for: d, in: .userDomainMask).first }
        var out: [(title: () -> String, symbol: String, url: URL)] = [
            ({ bs("browser.place.home", "Inicio") }, "house", fm.homeDirectoryForCurrentUser)
        ]
        if let u = dir(.desktopDirectory) { out.append(({ bs("browser.place.desktop", "Escritorio") }, "menubar.dock.rectangle", u)) }
        if let u = dir(.documentDirectory) { out.append(({ bs("browser.place.documents", "Documentos") }, "doc", u)) }
        if let u = dir(.downloadsDirectory) { out.append(({ bs("browser.place.downloads", "Descargas") }, "arrow.down.circle", u)) }
        out.append(({ bs("browser.place.root", "Disco") }, "internaldrive", URL(fileURLWithPath: "/")))
        return out
    }()
}

// MARK: - Remote

@MainActor @Observable
final class RemoteBrowserModel: BrowserModel {
    @ObservationIgnored private(set) var fs: (any RemoteFileSystem)?
    private(set) var capabilities: RemoteCapabilities = []

    init() { super.init(side: .remote, path: "/") }

    override var isAvailable: Bool { fs != nil }
    override var supportsPermissions: Bool { capabilities.contains(.chmod) }

    func attach(_ fs: any RemoteFileSystem, startAt start: String) async {
        self.fs = fs
        capabilities = await fs.capabilities
        setInitialPath(start)
        load(start, select: [])
    }

    func detach() {
        fs = nil
        cancelOperation()
    }

    private func connectedFS() async throws -> any RemoteFileSystem {
        guard let fs else { throw RemoteError.notConnected }
        if await !fs.isConnected { try await fs.connect() }   // transparent reconnect after idle drops
        return fs
    }

    override func fetch(_ path: String) async throws -> [FileEntry] {
        let fs = try await connectedFS()
        do { return try await fs.list(RemotePath(path)) }
        catch RemoteError.notConnected {
            try await fs.connect()
            return try await fs.list(RemotePath(path))
        }
    }

    override func childPath(_ name: String) -> String { RemotePath(path).appending(name).string }
    override func parentPath(of path: String) -> String { RemotePath(path).parent.string }

    override func performCreateFolder(_ name: String) async throws {
        try await connectedFS().createDirectory(RemotePath(path).appending(name))
    }

    override func performRename(_ entry: FileEntry, to newName: String) async throws {
        let from = RemotePath(entry.path)
        try await connectedFS().rename(from, to: from.parent.appending(newName))
    }

    override func performSetPermissions(_ entry: FileEntry, mode: UInt16) async throws {
        try await connectedFS().setPermissions(RemotePath(entry.path), mode: mode)
    }

    /// Recursive delete is implemented here: the protocol only removes empty directories.
    override func performDelete(_ entries: [FileEntry], progress: @escaping @MainActor (String) -> Void) async throws {
        let fs = try await connectedFS()
        var removed = 0
        func tick(_ name: String) {
            removed += 1
            progress(bs("browser.busy.deletingCount", "Eliminando… \(removed) elementos (\(name))"))
        }
        func removeTree(_ p: RemotePath) async throws {
            try Task.checkCancellation()
            for child in try await fs.list(p) {
                let cp = p.appending(child.name)
                if child.kind == .directory { try await removeTree(cp) }
                else { try await fs.removeFile(cp); tick(child.name) }
            }
            try await fs.removeDirectory(p)
            tick(p.name)
        }
        for e in entries {
            let p = RemotePath(e.path)
            if e.kind == .directory { try await removeTree(p) }
            else { try await fs.removeFile(p); tick(e.name) }
        }
    }
}
