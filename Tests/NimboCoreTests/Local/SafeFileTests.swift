import Testing
import Foundation
@testable import NimboCore

@Suite struct SafeFileTests {
    @Test func rejectsNamesThatEscapeTheFolder() {
        for bad in ["", ".", "..", "../x", "a/b", "/etc", "a/\u{301}b", "a\u{0}b", "a\nb"] {
            #expect(!SafeName.isSafe(bad), "\(bad.debugDescription)")
        }
        for good in ["informe.pdf", ".htaccess", "...", "ñandú con espacios", "a\\b"] {
            #expect(SafeName.isSafe(good), "\(good)")
        }
    }

    @Test func downloadTargetMustNotBeASymlink() throws {
        let tmp = try makeTempDir(); defer { try? FileManager.default.removeItem(at: tmp) }
        let victim = tmp.appending(path: "victim")
        try Data("keep".utf8).write(to: victim)
        let link = tmp.appending(path: "x.nimbopart")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: victim)
        #expect(throws: RemoteError.self) { try SafeFile.openForDownload(link.path) }
        #expect(try Data(contentsOf: victim) == Data("keep".utf8))
        let fd = try SafeFile.openForDownload(tmp.appending(path: "new").path)
        close(fd)
    }
}
