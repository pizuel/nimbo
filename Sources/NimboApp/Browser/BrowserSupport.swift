import Foundation
import SwiftUI
import UniformTypeIdentifiers
import NimboCore

// MARK: - Localization

/// Localized strings of the file browser (table "Browser"). Spanish is the default value.
func bs(_ key: StaticString, _ value: String.LocalizationValue) -> String {
    String(localized: key, defaultValue: value, table: "Browser", bundle: .nimboResources)
}

// MARK: - Types

extension UTType {
    /// Internal drag payload for remote items (exported in Info.plist as `app.nimbo.client.remote-item`).
    nonisolated static let nimboRemoteItem = UTType(exportedAs: "app.nimbo.client.remote-item", conformingTo: .data)
}

enum PaneSide: String, Sendable { case local, remote }

// MARK: - Formatting

enum BrowserFormat {
    private static let byteFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowedUnits = [.useBytes, .useKB, .useMB, .useGB, .useTB]
        return f
    }()

    static func bytes(_ n: Int64) -> String { byteFormatter.string(fromByteCount: n) }

    /// `rwxr-xr-x` for a UNIX permission mask.
    static func permissions(_ mode: UInt16?, kind: FileKind) -> String {
        guard let mode else { return "—" }
        let prefix: String = switch kind {
        case .directory: "d"
        case .symlink: "l"
        default: "-"
        }
        let chars: [Character] = ["r", "w", "x"]
        var out = prefix
        for i in 0..<9 {
            let bit = UInt16(1) << UInt16(8 - i)
            out.append(mode & bit != 0 ? chars[i % 3] : "-")
        }
        return out
    }

    /// Octal like `755`.
    static func octal(_ mode: UInt16?) -> String {
        guard let mode else { return "" }
        return String(mode & 0o777, radix: 8)
    }

    static let relativeDate: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        f.dateTimeStyle = .named
        return f
    }()

    static let absoluteDate: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    /// Relative for recent dates, short absolute otherwise.
    static func modified(_ date: Date?) -> String {
        guard let date else { return "—" }
        let age = Date().timeIntervalSince(date)
        if age >= 0, age < 86_400 * 2 { return relativeDate.localizedString(for: date, relativeTo: Date()) }
        return absoluteDate.string(from: date)
    }

    static func abbreviatedPath(_ path: String) -> String {
        (path as NSString).abbreviatingWithTildeInPath
    }
}

// MARK: - FileEntry helpers

extension FileEntry {
    var isDirectory: Bool { kind == .directory }
    /// Sort keys with a non-optional value.
    var sortSize: Int64 { size ?? -1 }
    var sortDate: Date { modified ?? .distantPast }
    var sortPermissions: Int { Int(permissions ?? 0) }

    var symbolName: String {
        switch kind {
        case .directory: return "folder.fill"
        case .symlink: return "arrow.turn.up.right"
        case .other: return "doc.badge.gearshape"
        case .file:
            let ext = (name as NSString).pathExtension.lowercased()
            if let type = UTType(filenameExtension: ext) {
                if type.conforms(to: .image) { return "photo" }
                if type.conforms(to: .movie) || type.conforms(to: .video) { return "film" }
                if type.conforms(to: .audio) { return "waveform" }
                if type.conforms(to: .archive) { return "doc.zipper" }
                if type.conforms(to: .pdf) { return "doc.richtext" }
                if type.conforms(to: .sourceCode) || type.conforms(to: .shellScript) { return "chevron.left.forwardslash.chevron.right" }
                if type.conforms(to: .json) || type.conforms(to: .xml) || type.conforms(to: .html) { return "curlybraces" }
                if type.conforms(to: .spreadsheet) { return "tablecells" }
                if type.conforms(to: .text) { return "doc.text" }
            }
            return "doc"
        }
    }

    var symbolColor: Color {
        switch kind {
        case .directory: return .accentColor
        case .symlink: return .purple
        default: return .secondary
        }
    }
}

// MARK: - Errors

extension Error {
    var browserMessage: String {
        if let r = self as? RemoteError, let d = r.errorDescription { return d }
        return (self as? LocalizedError)?.errorDescription ?? localizedDescription
    }
}

// MARK: - Local filesystem (own listing so the browser does not depend on the W4 stub)

nonisolated enum LocalDisk {
    static func list(_ dir: String) throws -> [FileEntry] {
        let url = URL(fileURLWithPath: dir, isDirectory: true)
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey,
                                      .isHiddenKey, .isPackageKey]
        let urls = try FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: keys, options: [])
        var out: [FileEntry] = []
        out.reserveCapacity(urls.count)
        for u in urls {
            let v = try? u.resourceValues(forKeys: Set(keys))
            let isLink = v?.isSymbolicLink ?? false
            var isDir = v?.isDirectory ?? false
            if isLink { // follow the link to decide whether it navigates like a folder
                var d: ObjCBool = false
                if FileManager.default.fileExists(atPath: u.path, isDirectory: &d) { isDir = d.boolValue }
            }
            let kind: FileKind = isDir ? .directory : (isLink ? .symlink : .file)
            let perms = (try? FileManager.default.attributesOfItem(atPath: u.path)[.posixPermissions] as? NSNumber)?.uint16Value
            out.append(FileEntry(path: u.path, name: u.lastPathComponent, kind: kind,
                                 size: isDir ? nil : v?.fileSize.map(Int64.init),
                                 modified: v?.contentModificationDate, permissions: perms))
        }
        return out
    }
}

/// Tiny observable value holder. `@State` needs the SwiftUI macro plugin, which is missing with only the Command
/// Line Tools, so local view state lives in `@StateObject private var x = Box(value)` (read `x.value`, bind `$x.value`).
final class Box<T>: ObservableObject {
    @Published var value: T
    init(_ value: T) { self.value = value }
}
