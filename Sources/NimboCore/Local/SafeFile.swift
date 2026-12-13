import Foundation

/// Guards for data that comes from a server and ends up on the local disk.
public enum SafeName {
    /// True if `name` can be used as ONE local path component. Server listings are untrusted: a name such as
    /// "../x" would write outside the destination folder. Checked per unicode scalar, because a "/" followed
    /// by a combining mark is a single `Character` and would slip through `String.contains`.
    public static func isSafe(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".."
            && !name.unicodeScalars.contains { $0 == "/" || $0.value < 0x20 || $0.value == 0x7F }
    }
}

enum SafeFile {
    /// Opens (creating if needed) a download target without following a symlink, and only if it is a regular
    /// file owned by the current user. The caller closes the descriptor.
    static func openForDownload(_ path: String) throws -> Int32 {
        // O_NONBLOCK: a FIFO planted at the path must not hang the open; it has no effect on regular files.
        let fd = open(path, O_WRONLY | O_CREAT | O_NOFOLLOW | O_NONBLOCK, 0o644)
        guard fd >= 0 else { throw RemoteError.localIO(String(cString: strerror(errno))) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_uid == getuid() else {
            close(fd)
            throw RemoteError.localIO(path)
        }
        return fd
    }
}
