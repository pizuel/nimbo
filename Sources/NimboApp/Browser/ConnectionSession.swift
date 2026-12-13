import Foundation
import Observation
import SwiftUI
import AppKit
import NimboCore

/// One live connection to a site: owns the browsing connection (separate from the transfer pool connections),
/// the two pane models and every action the toolbar / menus / drag & drop can trigger.
@MainActor @Observable
final class ConnectionSession {
    enum Status: Equatable { case disconnected, connecting, connected, failed(String) }

    let site: Site
    private(set) var status: Status = .disconnected
    let local: LocalBrowserModel
    let remote = RemoteBrowserModel()
    /// Pane that last received a click / selection; toolbar actions apply to it.
    var focusedSide: PaneSide = .remote
    private(set) var config: ConnectionConfig?

    @ObservationIgnored let services: AppServices
    @ObservationIgnored private var password: String?
    @ObservationIgnored private var fileSystem: (any RemoteFileSystem)?

    var queueModel: TransferQueueModel { TransferQueueModel.shared(for: services) }

    init(site: Site, services: AppServices) {
        self.site = site
        self.services = services
        let configured = UserDefaults.standard.string(forKey: SettingsKeys.defaultLocalPath)
        let start = site.initialLocalPath.flatMap { $0.isEmpty ? nil : $0 }
            ?? configured.flatMap { $0.isEmpty ? nil : $0 }
        local = LocalBrowserModel(startPath: start)
    }

    // MARK: Connection

    func connect(password: String?) async {
        self.password = password
        status = .connecting
        DragExportCoordinator.cleanStale()
        _ = TransferQueueModel.shared(for: services)   // starts listening + installs the conflict sheet resolver
        do {
            let cfg = try await services.connectionConfig(for: site, password: password)
            config = cfg
            let fs = services.makeFileSystem(cfg)
            try await fs.connect()
            let home = try await fs.homeDirectory()
            fileSystem = fs
            var start = home.string
            if let initial = site.initialRemotePath, !initial.isEmpty,
               (try? await fs.stat(RemotePath(initial)))?.kind == .directory {
                start = RemotePath(initial).string
            }
            await remote.attach(fs, startAt: start)
            local.load(local.path, select: [])
            registerExporter(cfg)
            status = .connected
        } catch {
            if let fs = fileSystem { await fs.disconnect() }
            fileSystem = nil
            status = .failed(error.browserMessage)
        }
    }

    func reconnect() async { await connect(password: password) }

    func disconnect() async {
        DragExportCoordinator.unregister(siteID: site.id)
        remote.detach()
        if let fs = fileSystem { await fs.disconnect() }
        fileSystem = nil
        status = .disconnected
    }

    private func registerExporter(_ cfg: ConnectionConfig) {
        let services = self.services
        DragExportCoordinator.register(siteID: site.id) { item, folder in
            guard SafeName.isSafe(item.name) else { throw RemoteError.localIO(item.name) }
            let fs = await MainActor.run { services.makeFileSystem(cfg) }
            try await fs.connect()
            do {
                let target = folder.appendingPathComponent(item.name, isDirectory: item.isDirectory)
                try await DragExportCoordinator.download(fs, remote: RemotePath(item.path), isDirectory: item.isDirectory, to: target)
                await fs.disconnect()
                return target
            } catch {
                await fs.disconnect()
                throw error
            }
        }
    }

    // MARK: Pane access

    var focusedModel: BrowserModel { focusedSide == .local ? local : remote }
    var isConnected: Bool { status == .connected }

    // MARK: Toolbar / menu actions (W5 wires these through `WorkspaceActions`)

    func refreshFocused() { focusedModel.refresh() }
    func refreshAll() { local.refresh(); remote.refresh() }
    func newFolderInFocusedPane() { focusedModel.dialog = .newFolder }
    func uploadSelection() { upload(local.selectedEntries) }
    func downloadSelection() { download(remote.selectedEntries) }
    var canUpload: Bool { isConnected && !local.selection.isEmpty }
    var canDownload: Bool { isConnected && !remote.selection.isEmpty }

    // MARK: Transfers

    /// Uploads local entries into the remote folder currently shown (or `into` a specific remote folder).
    func upload(_ entries: [FileEntry], into folder: String? = nil) {
        upload(urls: entries.map { URL(fileURLWithPath: $0.path) }, into: folder)
    }

    func upload(urls: [URL], into folder: String? = nil) {
        guard let config, isConnected, !urls.isEmpty else { return }
        let base = RemotePath(folder ?? remote.path)
        let requests = urls.map { url -> TransferRequest in
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            return TransferRequest(siteID: site.id, siteName: displayName, config: config, direction: .upload,
                                   localURL: url, remotePath: base.appending(url.lastPathComponent), isDirectory: isDir)
        }
        submit(requests)
    }

    /// Downloads remote entries into the local folder currently shown (or `into` a specific local folder).
    func download(_ entries: [FileEntry], into folder: String? = nil) {
        download(items: entries.map { RemoteDragItem(siteID: site.id, path: $0.path, name: $0.name, isDirectory: $0.isDirectory) },
                 into: folder)
    }

    func download(items: [RemoteDragItem], into folder: String? = nil) {
        guard let config, isConnected, !items.isEmpty else { return }
        let base = URL(fileURLWithPath: folder ?? local.path, isDirectory: true)
        let requests = items.filter { $0.siteID == site.id && SafeName.isSafe($0.name) }.map { item in
            TransferRequest(siteID: site.id, siteName: displayName, config: config, direction: .download,
                            localURL: base.appendingPathComponent(item.name, isDirectory: item.isDirectory),
                            remotePath: RemotePath(item.path), isDirectory: item.isDirectory)
        }
        submit(requests)
    }

    private var displayName: String { site.name.isEmpty ? site.host : site.name }

    private func submit(_ requests: [TransferRequest]) {
        guard !requests.isEmpty else { return }
        let model = queueModel
        if !UserDefaults.standard.bool(forKey: SettingsKeys.showQueue) {
            UserDefaults.standard.set(true, forKey: SettingsKeys.showQueue)
        }
        Task { await model.enqueue(requests) }
    }
}
