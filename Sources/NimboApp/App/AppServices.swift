import Foundation
import Observation
import AppKit
import Synchronization
import UserNotifications
import NimboCore

/// Single app-wide service container. Owns the stores, the transfer queue, the real host key verifier and the
/// cached site list. Settings in UserDefaults are mapped onto `TransferSettings`.
@MainActor @Observable
final class AppServices {
    let siteStore: SiteStore
    let knownHosts: KnownHostsStore
    let transferQueue: TransferQueue
    let logStore: ProtocolLogStore
    let hostKeyCoordinator: HostKeyPromptCoordinator
    var hostKeyVerifier: any HostKeyVerifier { hostKeyCoordinator }

    /// Forwarding resolver: the queue is created once, the real conflict sheet (W6) can be installed later.
    @ObservationIgnored private let resolverBox: ConflictResolverBox
    var conflictResolver: any ConflictResolver {
        get { resolverBox.current }
        set { resolverBox.current = newValue }
    }

    private(set) var sites: [Site] = []
    private(set) var sitesLoaded = false
    private(set) var loadError: String?
    var transferSettings: TransferSettings {
        didSet { let s = transferSettings; let q = transferQueue; Task { await q.updateSettings(s) } }
    }

    /// Transfers that are queued/preparing/running (leaf jobs only). Drives the Dock badge.
    private(set) var activeTransferCount = 0

    @ObservationIgnored private var transferStates: [UUID: TransferSnapshot] = [:]
    @ObservationIgnored private var sawCompletionSinceIdle = false
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var notificationsAuthorized = false

    let isDemo: Bool

    init(demo: Bool = false) {
        SettingsKeys.register()
        isDemo = demo
        let dir: URL = demo
            ? FileManager.default.temporaryDirectory.appending(path: "NimboDemo-\(ProcessInfo.processInfo.processIdentifier)", directoryHint: .isDirectory)
            : .nimboAppSupport
        let store = SiteStore(directory: dir)
        let known = KnownHostsStore(directory: dir)
        let log = ProtocolLogStore()
        let coordinator = HostKeyPromptCoordinator(knownHosts: known)
        let box = ConflictResolverBox()
        resolverBox = box
        let settings = SettingsKeys.loadTransferSettings()

        siteStore = store
        knownHosts = known
        logStore = log
        hostKeyCoordinator = coordinator
        transferSettings = settings
        transferQueue = TransferQueue(settings: settings, resolver: box) { config in
            RemoteFileSystemFactory.make(config, hostKeys: coordinator, knownHosts: known, logger: log)
        }

        tasks.append(Task { [weak self] in await self?.loadSites(seedDemo: demo) })
        tasks.append(Task { [weak self] in await self?.observeDefaults() })
        tasks.append(Task { [weak self] in await self?.monitorTransfers() })
    }

    // MARK: Sites

    func reloadSites() async { await loadSites(seedDemo: false) }

    private func loadSites(seedDemo: Bool) async {
        do {
            var loaded = try await siteStore.load()
            if seedDemo && loaded.isEmpty {
                loaded = DemoData.sites()
                try await siteStore.save(loaded)
            }
            sites = loaded
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
        sitesLoaded = true
    }

    func saveSite(_ s: Site) async throws {
        var updated = sites
        if let i = updated.firstIndex(where: { $0.id == s.id }) { updated[i] = s } else { updated.append(s) }
        try await siteStore.save(updated)
        sites = updated
    }

    /// Adds sites read from an import file, skipping ones that already exist (same protocol, host, port and user).
    /// Passwords are sealed with the current protection setting. Returns how many were added and skipped.
    func importSites(_ imported: [ImportedSite]) async throws -> (added: Int, duplicates: Int) {
        func key(_ s: Site) -> String { "\(s.kind.rawValue)|\(s.host.lowercased())|\(s.port)|\(s.username)" }
        var seen = Set(sites.map(key))
        var updated = sites
        var duplicates = 0
        for item in imported {
            guard seen.insert(key(item.site)).inserted else { duplicates += 1; continue }
            var site = item.site
            if let plain = item.plainPassword, !plain.isEmpty { site.password = try await seal(plain) }
            updated.append(site)
        }
        let added = updated.count - sites.count
        if added > 0 {
            try await siteStore.save(updated)
            sites = updated
        }
        return (added, duplicates)
    }

    func deleteSite(_ id: UUID) async throws {
        let updated = sites.filter { $0.id != id }
        try await siteStore.save(updated)
        sites = updated
    }

    func connectionConfig(for s: Site, password: String?) async throws -> ConnectionConfig {
        try await siteStore.resolve(s, password: password)
    }

    func makeFileSystem(_ c: ConnectionConfig) -> any RemoteFileSystem {
        RemoteFileSystemFactory.make(c, hostKeys: hostKeyCoordinator, knownHosts: knownHosts, logger: logStore)
    }

    /// Records a successful connection (Recientes). Ignores sites that are not saved (quick connect).
    func markConnected(_ site: Site) async {
        guard var stored = sites.first(where: { $0.id == site.id }) else { return }
        stored.lastConnectedAt = Date()
        try? await saveSite(stored)
    }

    // MARK: Secrets

    var obfuscatePasswords: Bool { UserDefaults.standard.bool(forKey: SettingsKeys.obfuscatePasswords) }

    func seal(_ plaintext: String) async throws -> StoredSecret {
        try await siteStore.seal(plaintext, obfuscate: obfuscatePasswords)
    }

    func reveal(_ secret: StoredSecret) async throws -> String {
        try await siteStore.reveal(secret)
    }

    /// Re-seals every stored secret with the current obfuscation preference.
    func reapplySecretProtection() async throws {
        var updated = sites
        for i in updated.indices {
            if let pw = updated[i].password {
                updated[i].password = try await seal(try await reveal(pw))
            }
            if let pp = updated[i].privateKeyPassphrase {
                updated[i].privateKeyPassphrase = try await seal(try await reveal(pp))
            }
        }
        try await siteStore.save(updated)
        sites = updated
    }

    // MARK: Settings -> TransferSettings

    private func observeDefaults() async {
        for await _ in NotificationCenter.default.notifications(named: UserDefaults.didChangeNotification) {
            let fresh = SettingsKeys.loadTransferSettings()
            if !Self.same(fresh, transferSettings) { transferSettings = fresh }
            if !UserDefaults.standard.bool(forKey: SettingsKeys.dockBadge) { NSApp?.dockTile.badgeLabel = nil }
            else { updateBadge() }
        }
    }

    private static func same(_ a: TransferSettings, _ b: TransferSettings) -> Bool {
        a.maxConcurrent == b.maxConcurrent && a.maxRetries == b.maxRetries && a.retryBaseDelay == b.retryBaseDelay
            && a.defaultConflictPolicy == b.defaultConflictPolicy && a.preserveModificationDates == b.preserveModificationDates
    }

    // MARK: Dock badge + completion notification

    private func monitorTransfers() async {
        let stream = await transferQueue.events()
        for await event in stream {
            switch event {
            case .snapshot(let all):
                transferStates = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
            case .upserted(let changed):
                for snap in changed {
                    if snap.state == .completed, transferStates[snap.id]?.state != .completed, !snap.isDirectory {
                        sawCompletionSinceIdle = true
                    }
                    transferStates[snap.id] = snap
                }
            case .removed(let ids):
                for id in ids { transferStates[id] = nil }
            }
            recomputeActivity()
        }
    }

    private func recomputeActivity() {
        let active = transferStates.values.filter { snap in
            guard !snap.isDirectory else { return false }
            switch snap.state {
            case .queued, .preparing, .running: return true
            default: return false
            }
        }.count
        let wasActive = activeTransferCount > 0
        activeTransferCount = active
        updateBadge()
        if active > 0 { ensureNotificationAuthorization() }
        if wasActive && active == 0 && sawCompletionSinceIdle {
            sawCompletionSinceIdle = false
            notifyQueueFinished()
        }
    }

    private func updateBadge() {
        guard NSApp != nil else { return }
        let enabled = UserDefaults.standard.bool(forKey: SettingsKeys.dockBadge)
        NSApp.dockTile.badgeLabel = (enabled && activeTransferCount > 0) ? String(activeTransferCount) : nil
    }

    private var canNotify: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app" }

    private func ensureNotificationAuthorization() {
        guard canNotify, !notificationsAuthorized, UserDefaults.standard.bool(forKey: SettingsKeys.notifyOnFinish) else { return }
        notificationsAuthorized = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func notifyQueueFinished() {
        guard canNotify, UserDefaults.standard.bool(forKey: SettingsKeys.notifyOnFinish), !NSApp.isActive else { return }
        let failed = transferStates.values.filter { if case .failed = $0.state { return true } else { return false } }.count
        let content = UNMutableNotificationContent()
        content.title = appL("notify.finished.title", "Transferencias terminadas")
        content.body = failed == 0
            ? appL("notify.finished.ok", "La cola de transferencias se ha completado.")
            : fmt(appL("notify.finished.failed", "La cola ha terminado con %lld errores."), failed)
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}

/// Thread-safe holder so the queue's resolver can be swapped after creation.
final class ConflictResolverBox: ConflictResolver, Sendable {
    private let storage = Mutex<any ConflictResolver>(ForwardingFallbackResolver())
    var current: any ConflictResolver {
        get { storage.withLock { $0 } }
        set { storage.withLock { $0 = newValue } }
    }
    func resolve(_ c: TransferConflict) async -> ConflictDecision {
        await current.resolve(c)
    }
}

/// Used until W6 installs its conflict sheet: skip, never overwrite silently.
struct ForwardingFallbackResolver: ConflictResolver {
    func resolve(_ c: TransferConflict) async -> ConflictDecision {
        ConflictDecision(policy: .skip, applyToBatch: false)
    }
}
