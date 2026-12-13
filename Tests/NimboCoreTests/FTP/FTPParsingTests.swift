import Testing
import Foundation
@testable import NimboCore

@Suite struct FTPParsingTests {
    let dir = RemotePath("/srv/data")
    let now = FTPListingParser.utcDate(year: 2026, month: 10, day: 12, hour: 12, minute: 0, second: 0)!

    // MARK: MLSD
    @Test func mlsdFile() throws {
        let e = try #require(FTPListingParser.parseMLSD("type=file;size=1234;modify=20260105123456;unix.mode=0644;unix.owner=maria;unix.group=staff; archivo con espacios ñ.txt", directory: dir))
        #expect(e.name == "archivo con espacios ñ.txt")
        #expect(e.path == "/srv/data/archivo con espacios ñ.txt")
        #expect(e.kind == .file)
        #expect(e.size == 1234)
        #expect(e.permissions == 0o644)
        #expect(e.owner == "maria" && e.group == "staff")
        let c = Calendar(identifier: .gregorian)
        var utc = c; utc.timeZone = TimeZone(identifier: "UTC")!
        let comps = utc.dateComponents([.year, .month, .day, .hour, .minute, .second], from: try #require(e.modified))
        #expect(comps.year == 2026 && comps.month == 1 && comps.day == 5 && comps.hour == 12 && comps.minute == 34 && comps.second == 56)
    }

    @Test func mlsdPythonOctalMode() {
        #expect(FTPListingParser.parseMLSD("type=file;unix.mode=0o600; a", directory: dir)?.permissions == 0o600)
    }

    @Test func mlsdDirsAndSpecials() {
        #expect(FTPListingParser.parseMLSD("type=dir;modify=20260105123456; ñandú", directory: dir)?.kind == .directory)
        #expect(FTPListingParser.parseMLSD("type=cdir;modify=20260105123456; .", directory: dir) == nil)
        #expect(FTPListingParser.parseMLSD("type=pdir;modify=20260105123456; ..", directory: dir) == nil)
        #expect(FTPListingParser.parseMLSD("", directory: dir) == nil)
    }

    @Test func mlsdSymlinkAndFraction() throws {
        let e = try #require(FTPListingParser.parseMLSD("type=OS.unix=slink:/etc/hosts;size=10;modify=20260105123456.250; link", directory: dir))
        #expect(e.kind == .symlink)
        #expect(e.symlinkTarget == "/etc/hosts")
    }

    // MARK: Unix LIST
    @Test func unixBasic() throws {
        let f = try #require(FTPListingParser.parseList("-rw-r--r--   1 user group      4096 Jan  5 12:34 readme.txt", directory: dir, now: now))
        #expect(f.kind == .file && f.size == 4096 && f.name == "readme.txt")
        #expect(f.permissions == 0o644 && f.owner == "user" && f.group == "group")
        let d = try #require(FTPListingParser.parseList("drwxr-xr-x   2 user group      4096 Dec 31  2023 carpeta", directory: dir, now: now))
        #expect(d.kind == .directory && d.permissions == 0o755)
    }

    @Test func unixNamesWithSpacesAndAccents() throws {
        let e = try #require(FTPListingParser.parseList("-rw-r--r-- 1 u g 12 Mar  3  2022 mi  archivo ñandú.txt", directory: dir, now: now))
        #expect(e.name == "mi  archivo ñandú.txt")
    }

    @Test func unixSymlink() throws {
        let e = try #require(FTPListingParser.parseList("lrwxrwxrwx 1 u g 11 Jan  1 10:00 current -> releases/2026 v1", directory: dir, now: now))
        #expect(e.kind == .symlink && e.name == "current" && e.symlinkTarget == "releases/2026 v1")
    }

    @Test func unixYearInference() throws {
        // "Dec 31 10:00" is in the future relative to 12 Oct 2026, so it belongs to 2025.
        let e = try #require(FTPListingParser.parseList("-rw-r--r-- 1 u g 1 Dec 31 10:00 a", directory: dir, now: now))
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        #expect(cal.component(.year, from: try #require(e.modified)) == 2025)
    }

    @Test func unixSkipsTotalAndDots() {
        #expect(FTPListingParser.parseList("total 48", directory: dir) == nil)
        #expect(FTPListingParser.parseList("drwxr-xr-x 2 u g 4096 Jan  1  2020 .", directory: dir) == nil)
        #expect(FTPListingParser.parseList("drwxr-xr-x 2 u g 4096 Jan  1  2020 ..", directory: dir) == nil)
    }

    @Test func unixNoGroupColumn() throws {
        let e = try #require(FTPListingParser.parseList("-rw-r--r-- 1 ftp 1234 Jan  1  2020 file.bin", directory: dir, now: now))
        #expect(e.size == 1234 && e.name == "file.bin" && e.group == nil)
    }

    @Test func permissionBits() {
        #expect(FTPListingParser.parsePermissions("-rwxr-xr-x") == 0o755)
        #expect(FTPListingParser.parsePermissions("-rwsr-xr-x") == 0o4755)
        #expect(FTPListingParser.parsePermissions("drwxrwxrwt") == 0o1777)
        #expect(FTPListingParser.parsePermissions("----------") == 0)
    }

    // MARK: DOS / IIS
    @Test func dosListing() throws {
        let d = try #require(FTPListingParser.parseList("01-15-24  02:30PM       <DIR>          Mis Documentos", directory: dir))
        #expect(d.kind == .directory && d.name == "Mis Documentos")
        let f = try #require(FTPListingParser.parseList("12-31-2023  09:05AM              123456 informe final.pdf", directory: dir))
        #expect(f.kind == .file && f.size == 123456 && f.name == "informe final.pdf")
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let c = cal.dateComponents([.year, .month, .day, .hour], from: try #require(d.modified))
        #expect(c.year == 2024 && c.month == 1 && c.day == 15 && c.hour == 14)
    }

    @Test func wholeListing() {
        let text = "total 2\r\ndrwxr-xr-x 2 u g 4096 Jan  1  2020 .\r\n-rw-r--r-- 1 u g 5 Jan  1  2020 a b\r\nlixo sin formato\r\n"
        let entries = FTPListingParser.parse(text, format: .list, directory: .root, now: now)
        #expect(entries.map(\.name) == ["a b"])
        #expect(entries.first?.path == "/a b")
    }
}

@Suite struct FTPURLTests {
    let cfg = ConnectionConfig(kind: .ftp, host: "example.com", port: 2121, username: "u")

    @Test func absolutePathUsesPercent2F() {
        #expect(FTPURL.directory(cfg, .root) == "ftp://example.com:2121/%2F")
        #expect(FTPURL.directory(cfg, RemotePath("/var/www")) == "ftp://example.com:2121/%2Fvar/www/")
        #expect(FTPURL.file(cfg, RemotePath("/var/www/index.html")) == "ftp://example.com:2121/%2Fvar/www/index.html")
    }

    @Test func segmentsAreEncodedIndividually() {
        #expect(FTPURL.file(cfg, RemotePath("/a b/ñandú/c#d?e%.txt")) == "ftp://example.com:2121/%2Fa%20b/%C3%B1and%C3%BA/c%23d%3Fe%25.txt")
    }

    @Test func implicitSchemeAndIPv6() {
        var c = ConnectionConfig(kind: .ftps, host: "::1", port: 990, username: "u", ftpsMode: .implicit)
        #expect(FTPURL.base(c) == "ftps://[::1]:990/")
        c.ftpsMode = .explicit
        #expect(FTPURL.base(c).hasPrefix("ftp://"))
    }

    @Test func controlCharacters() {
        #expect(FTPURL.containsControlCharacters("a\r\nDELE x"))
        #expect(!FTPURL.containsControlCharacters("normal ñ"))
    }
}

@Suite struct FTPErrorMappingTests {
    func map(_ code: Int32, _ reply: (Int, String)? = nil, op: FTPOperation = .download, path: String = "/x") -> RemoteError {
        FTPErrorMapping.map(curlCode: code, reply: reply.map { FTPReply(code: $0.0, text: $0.1) },
                            message: "msg", path: path, operation: op)
    }

    @Test func transportCodes() {
        #expect(map(7) == .connectionFailed("msg"))
        #expect(map(6) == .connectionFailed("msg"))
        #expect(map(28) == .timeout)
        #expect(map(42) == .cancelled)
        #expect(map(67, (530, "Login incorrect")) == .authenticationFailed)
        #expect(map(35) == .tlsFailure("msg"))
        #expect(map(60) == .tlsFailure("msg"))
        #expect(map(64) == .tlsFailure("msg"))
        #expect(map(23) == .localIO("msg"))
        #expect(map(56) == .connectionFailed("msg"))
    }

    @Test func replyBased() {
        #expect(map(19, (550, "No such file or directory.")) == .notFound("/x"))
        #expect(map(9, (550, "Permission denied.")) == .permissionDenied("/x"))
        #expect(map(21, (550, "Directory not empty."), op: .removeDirectory) == .notEmpty("/x"))
        #expect(map(21, (550, "File exists."), op: .mkdir) == .alreadyExists("/x"))
        #expect(map(21, (521, "exists"), op: .mkdir) == .alreadyExists("/x"))
        #expect(map(25, (553, "Could not create file."), op: .upload) == .permissionDenied("/x"))
        #expect(map(21, (502, "not implemented"), op: .chmod).errorDescription != nil)
        if case .unsupported = map(21, (502, "not implemented"), op: .chmod) {} else { Issue.record("expected unsupported") }
    }

    @Test func transientCodes() {
        #expect(map(21, (421, "Service not available")).isTransient)
        #expect(map(19, (425, "Can't open data connection")).isTransient)
        #expect(map(19, (451, "Local error")).isTransient)
        #expect(map(28).isTransient)
        #expect(!map(19, (550, "No such file")).isTransient)
    }

    @Test func noReplyIsConnectionFailure() {
        #expect(map(21) == .connectionFailed("msg"))
    }

    @Test func replyParsing() {
        let lines = ["220 hello", "331 pass", "211-Features:", " MLSD", "211 End", "250-first", "250 done"]
        #expect(FTPErrorMapping.lastReply(in: lines) == FTPReply(code: 250, text: "done"))
        #expect(FTPErrorMapping.lastReply(in: ["250-only partial"]) == nil)
        #expect(FTPErrorMapping.parsePWDReply("257 \"/home/user\" is current directory") == "/home/user")
        #expect(FTPErrorMapping.parsePWDReply("257 \"/a \"\"quoted\"\" b\" created") == "/a \"quoted\" b")
    }

    @Test func passwordRedaction() {
        #expect(FTPLogRedaction.redact("PASS hunter2") == "PASS ********")
        #expect(FTPLogRedaction.redact("pass hunter2") == "PASS ********")
        #expect(FTPLogRedaction.redact("USER test") == "USER test")
    }
}
