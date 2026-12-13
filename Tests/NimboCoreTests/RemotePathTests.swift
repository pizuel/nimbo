import Testing
import Foundation
@testable import NimboCore

@Suite struct RemotePathTests {
    @Test func normalizes() {
        #expect(RemotePath("").string == "/")
        #expect(RemotePath("/").string == "/")
        #expect(RemotePath("a/b").string == "/a/b")
        #expect(RemotePath("/a//b/").string == "/a/b")
        #expect(RemotePath("/a/./b/../c").string == "/a/c")
        #expect(RemotePath("/../..").string == "/")
        #expect(RemotePath("/carpeta con espacios/ñandú").string == "/carpeta con espacios/ñandú")
    }

    @Test func nameAndParent() {
        let p = RemotePath("/var/www/html")
        #expect(p.name == "html")
        #expect(p.parent == RemotePath("/var/www"))
        #expect(RemotePath("/var").parent == .root)
        #expect(RemotePath.root.parent == .root)
        #expect(RemotePath.root.isRoot)
        #expect(!p.isRoot)
        #expect(RemotePath.root.name == "/")
    }

    @Test func appending() {
        #expect(RemotePath.root.appending("a") == RemotePath("/a"))
        #expect(RemotePath("/a").appending("b c") == RemotePath("/a/b c"))
        #expect(RemotePath("/a").appending("..") == .root)
    }

    @Test func comparableAndCodable() throws {
        #expect(RemotePath("/a") < RemotePath("/b"))
        let data = try JSONEncoder().encode([RemotePath("x/y")])
        #expect(String(decoding: data, as: UTF8.self) == "[\"\\/x\\/y\"]")
        #expect(try JSONDecoder().decode([RemotePath].self, from: data) == [RemotePath("/x/y")])
        #expect(RemotePath("/a/b").description == "/a/b")
    }

    @Test func errorSemantics() {
        #expect(RemoteError.timeout.isTransient)
        #expect(RemoteError.protocolError(code: 421, message: "").isTransient)
        #expect(!RemoteError.protocolError(code: 550, message: "").isTransient)
        #expect(!RemoteError.authenticationFailed.isTransient)
        #expect(RemoteError.authenticationFailed.errorDescription?.isEmpty == false)
    }
}
