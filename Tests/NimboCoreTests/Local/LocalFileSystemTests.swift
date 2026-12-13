import Testing
import Foundation
@testable import NimboCore

@Suite struct LocalFileSystemTests {
    @Test func listKindsSizesAndSymlinks() throws {
        let tmp = try makeTempDir(); defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp.appending(path: "ñandú"), withIntermediateDirectories: false)
        try Data(count: 1234).write(to: tmp.appending(path: "con espacios.bin"))
        try Data().write(to: tmp.appending(path: ".oculto"))
        try FileManager.default.createSymbolicLink(atPath: tmp.appending(path: "enlace").path,
                                                   withDestinationPath: "con espacios.bin")
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: tmp.appending(path: "con espacios.bin").path)
        let entries = Dictionary(uniqueKeysWithValues: try LocalFileSystem.list(tmp).map { ($0.name, $0) })
        #expect(entries.count == 4)
        #expect(entries["ñandú"]?.kind == .directory && entries["ñandú"]?.size == nil)
        #expect(entries["con espacios.bin"]?.kind == .file && entries["con espacios.bin"]?.size == 1234)
        #expect(entries["con espacios.bin"]?.permissions == 0o640)
        #expect(entries["con espacios.bin"]?.modified != nil)
        #expect(entries["enlace"]?.kind == .symlink && entries["enlace"]?.symlinkTarget == "con espacios.bin")
        #expect(entries[".oculto"]?.isHidden == true)
        #expect(entries["ñandú"]?.path == tmp.appending(path: "ñandú").path)
    }

    @Test func listMissingThrowsNotFound() throws {
        let tmp = try makeTempDir(); defer { try? FileManager.default.removeItem(at: tmp) }
        #expect(throws: RemoteError.self) { try LocalFileSystem.list(tmp.appending(path: "nope")) }
    }

    @Test func mkdirRenameTrash() throws {
        let tmp = try makeTempDir(); defer { try? FileManager.default.removeItem(at: tmp) }
        let d = tmp.appending(path: "nueva")
        try LocalFileSystem.createDirectory(d)
        #expect(throws: RemoteError.alreadyExists(d.path)) { try LocalFileSystem.createDirectory(d) }
        try LocalFileSystem.rename(d, to: "renombrada")
        let r = tmp.appending(path: "renombrada")
        #expect(FileManager.default.fileExists(atPath: r.path) && !FileManager.default.fileExists(atPath: d.path))
        try Data().write(to: tmp.appending(path: "otra"))
        #expect(throws: RemoteError.self) { try LocalFileSystem.rename(r, to: "otra") }
        #expect(throws: RemoteError.self) { try LocalFileSystem.rename(r, to: "a/b") }
        // Trash a uniquely named file (it lands in the user's Trash, never deleted permanently).
        let victim = tmp.appending(path: "nimbo-trash-test-\(UUID().uuidString).txt")
        try Data("x".utf8).write(to: victim)
        try LocalFileSystem.moveToTrash(victim)
        #expect(!FileManager.default.fileExists(atPath: victim.path))
        #expect(throws: RemoteError.self) { try LocalFileSystem.moveToTrash(victim) }
    }
}
