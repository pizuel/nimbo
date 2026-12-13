import Foundation

/// Local file access for the left pane. Deletion never is permanent: it goes to the Trash.
public enum LocalFileSystem {
    public static var homeURL: URL { FileManager.default.homeDirectoryForCurrentUser }

    /// Lists a directory (including hidden files, excluding "." and ".."). Symlinks are reported as `.symlink`
    /// with their target; `size`/`modified` describe the link itself for symlinks.
    public static func list(_ url: URL) throws -> [FileEntry] {
        let fm = FileManager.default
        let names: [String]
        do { names = try fm.contentsOfDirectory(atPath: url.path) } catch { throw map(error, url) }
        var result: [FileEntry] = []
        result.reserveCapacity(names.count)
        for name in names {
            let path = url.appending(path: name).path
            guard let attrs = try? fm.attributesOfItem(atPath: path) else { continue }  // vanished between calls
            let type = attrs[.type] as? FileAttributeType
            let kind: FileKind = switch type {
            case .typeRegular: .file
            case .typeDirectory: .directory
            case .typeSymbolicLink: .symlink
            default: .other
            }
            var target: String?
            if kind == .symlink { target = try? fm.destinationOfSymbolicLink(atPath: path) }
            let size: Int64? = kind == .directory ? nil : (attrs[.size] as? NSNumber)?.int64Value
            result.append(FileEntry(
                path: path, name: name, kind: kind, size: size,
                modified: attrs[.modificationDate] as? Date,
                permissions: (attrs[.posixPermissions] as? NSNumber).map { UInt16(truncatingIfNeeded: $0.intValue) },
                owner: attrs[.ownerAccountName] as? String, group: attrs[.groupOwnerAccountName] as? String,
                symlinkTarget: target))
        }
        return result
    }

    public static func createDirectory(_ url: URL) throws {
        if FileManager.default.fileExists(atPath: url.path) { throw RemoteError.alreadyExists(url.path) }
        do { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false) }
        catch { throw map(error, url) }
    }

    public static func moveToTrash(_ url: URL) throws {
        do { try FileManager.default.trashItem(at: url, resultingItemURL: nil) }
        catch { throw map(error, url) }
    }

    public static func rename(_ url: URL, to newName: String) throws {
        guard !newName.isEmpty, !newName.contains("/"), newName != ".", newName != ".." else {
            throw RemoteError.localIO("Nombre no válido: \(newName)")
        }
        let dest = url.deletingLastPathComponent().appending(path: newName)
        if dest.path == url.path { return }
        if FileManager.default.fileExists(atPath: dest.path) { throw RemoteError.alreadyExists(dest.path) }
        do { try FileManager.default.moveItem(at: url, to: dest) } catch { throw map(error, url) }
    }

    private static func map(_ error: any Error, _ url: URL) -> RemoteError {
        let ns = error as NSError
        guard ns.domain == NSCocoaErrorDomain else { return .localIO(error.localizedDescription) }
        switch ns.code {
        case NSFileNoSuchFileError, NSFileReadNoSuchFileError: return .notFound(url.path)
        case NSFileReadNoPermissionError, NSFileWriteNoPermissionError: return .permissionDenied(url.path)
        case NSFileWriteFileExistsError: return .alreadyExists(url.path)
        default: return .localIO(error.localizedDescription)
        }
    }
}
