import Foundation

/// Walks local and remote trees for folder transfers. Relative paths use "/" separators.
enum DirectoryExpander {
    struct FileItem: Sendable {
        var relativePath: String
        var size: Int64?
        var modified: Date?
    }
    struct Tree: Sendable {
        /// Relative directory paths, parents before children (never includes the root itself).
        var directories: [String] = []
        var files: [FileItem] = []
    }

    // MARK: Local (upload)

    /// Depth-first scan of a local folder with `FileManager.enumerator`. Symlinks are skipped.
    static func scanLocal(_ root: URL) async throws -> Tree {
        let flag = CancellationFlag()
        return try await withTaskCancellationHandler {
            try await Task.detached { try scanLocalSync(root, flag: flag) }.value
        } onCancel: { flag.cancel() }
    }

    static func scanLocalSync(_ root: URL, flag: CancellationFlag) throws -> Tree {
        // realpath: the enumerator reports canonical paths (e.g. /private/tmp), which resolvingSymlinksInPath may not produce.
        let base: URL
        if let real = realpath(root.path, nil) {
            base = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            free(real)
        } else {
            throw RemoteError.localIO(root.path)
        }
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        var failure: (any Error)?
        guard let enumerator = FileManager.default.enumerator(
            at: base, includingPropertiesForKeys: keys, options: [],
            errorHandler: { _, error in failure = error; return false }) else {
            throw RemoteError.localIO(root.path)
        }
        let prefix = base.path.hasSuffix("/") ? base.path : base.path + "/"
        var tree = Tree()
        while let item = enumerator.nextObject() as? URL {
            if flag.isCancelled { throw RemoteError.cancelled }
            let values = try? item.resourceValues(forKeys: Set(keys))
            if values?.isSymbolicLink == true { enumerator.skipDescendants(); continue }
            let path = item.path
            guard path.hasPrefix(prefix) else { continue }
            let rel = String(path.dropFirst(prefix.count))
            if values?.isDirectory == true {
                tree.directories.append(rel)
            } else {
                tree.files.append(FileItem(relativePath: rel, size: values?.fileSize.map(Int64.init),
                                           modified: values?.contentModificationDate))
            }
        }
        if let failure { throw RemoteError.localIO(failure.localizedDescription) }
        return tree
    }

    // MARK: Remote (download)

    /// Breadth-first listing of a remote folder. Symlinks and odd entries are skipped.
    static func scanRemote(_ root: RemotePath, using fs: any RemoteFileSystem) async throws -> Tree {
        var tree = Tree()
        var queue: [(path: RemotePath, rel: String)] = [(root, "")]
        var head = 0
        while head < queue.count {
            try Task.checkCancellation()
            let (dir, rel) = queue[head]
            head += 1
            let entries = try await fs.list(dir)
            for e in entries {
                guard e.name != ".", e.name != "..", !e.name.isEmpty, !e.name.contains("/") else { continue }
                let childRel = rel.isEmpty ? e.name : rel + "/" + e.name
                switch e.kind {
                case .directory:
                    tree.directories.append(childRel)
                    queue.append((dir.appending(e.name), childRel))
                case .file:
                    tree.files.append(FileItem(relativePath: childRel, size: e.size, modified: e.modified))
                case .symlink, .other:
                    continue
                }
            }
        }
        return tree
    }

    // MARK: Helpers

    static func join(_ base: RemotePath, _ relative: String) -> RemotePath {
        relative.isEmpty ? base : RemotePath(base.string + "/" + relative)
    }

    static func join(_ base: URL, _ relative: String) -> URL {
        relative.split(separator: "/").reduce(base) { $0.appending(path: String($1)) }
    }
}
