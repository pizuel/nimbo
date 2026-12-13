import Foundation
import NimboCore

/// UserDefaults / @AppStorage keys shared across the app. W6 may read `showHiddenFiles` and `showQueue`.
enum SettingsKeys {
    static let maxConcurrent = "transfers.maxConcurrent"
    static let maxRetries = "transfers.maxRetries"
    static let retryDelaySeconds = "transfers.retryDelaySeconds"
    static let conflictPolicy = "transfers.conflictPolicy"          // ConflictPolicy.rawValue
    static let preserveDates = "transfers.preserveModificationDates"

    static let showHiddenFiles = "general.showHiddenFiles"          // default for the file panes
    static let defaultLocalPath = "general.defaultLocalPath"        // "" = home
    static let dockBadge = "general.dockBadge"
    static let notifyOnFinish = "general.notifyOnQueueFinish"

    static let obfuscatePasswords = "security.obfuscatePasswords"   // default true

    static let showQueue = "workspace.showQueue"                    // queue panel visible (⌘⌥Q)

    static func register() {
        UserDefaults.standard.register(defaults: [
            maxConcurrent: 3, maxRetries: 3, retryDelaySeconds: 2,
            conflictPolicy: ConflictPolicy.ask.rawValue, preserveDates: true,
            showHiddenFiles: false, defaultLocalPath: "", dockBadge: true, notifyOnFinish: true,
            obfuscatePasswords: true, showQueue: true,
        ])
    }

    static func loadTransferSettings(_ d: UserDefaults = .standard) -> TransferSettings {
        var s = TransferSettings()
        s.maxConcurrent = min(8, max(1, d.integer(forKey: maxConcurrent)))
        s.maxRetries = min(10, max(0, d.integer(forKey: maxRetries)))
        s.retryBaseDelay = .seconds(min(60, max(1, d.integer(forKey: retryDelaySeconds))))
        s.defaultConflictPolicy = ConflictPolicy(rawValue: d.string(forKey: conflictPolicy) ?? "") ?? .ask
        s.preserveModificationDates = d.bool(forKey: preserveDates)
        return s
    }
}
