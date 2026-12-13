import Foundation

/// Parsers for FTP directory listings: MLSD facts (RFC 3659), Unix `ls -l` style LIST and DOS/IIS style LIST.
/// All functions are pure so they can be unit tested without a server.
enum FTPListingParser {

    /// Parses a whole listing, choosing the format per line. `directory` is the absolute directory that was listed.
    static func parse(_ text: String, format: Format, directory: RemotePath, now: Date = Date()) -> [FileEntry] {
        var result: [FileEntry] = []
        text.enumerateLines { line, _ in
            let entry: FileEntry?
            switch format {
            case .mlsd: entry = parseMLSD(line, directory: directory)
            case .list: entry = parseList(line, directory: directory, now: now)
            }
            if let entry { result.append(entry) }
        }
        return result
    }

    enum Format { case mlsd, list }

    // MARK: MLSD

    static func parseMLSD(_ rawLine: String, directory: RemotePath) -> FileEntry? {
        var line = rawLine
        while line.hasSuffix("\r") || line.hasSuffix("\n") { line.removeLast() }
        if line.isEmpty { return nil }
        // "fact=value;fact=value; name": facts end at the first space, the name is everything after it.
        guard let space = line.firstIndex(of: " ") else { return nil }
        let factsPart = line[line.startIndex..<space]
        let name = String(line[line.index(after: space)...])
        if name.isEmpty || name == "." || name == ".." { return nil }

        var facts: [String: String] = [:]
        for item in factsPart.split(separator: ";", omittingEmptySubsequences: true) {
            guard let eq = item.firstIndex(of: "=") else { continue }
            facts[item[item.startIndex..<eq].lowercased()] = String(item[item.index(after: eq)...])
        }

        var kind: FileKind = .file
        var linkTarget: String?
        let rawType = facts["type"] ?? "file"
        switch rawType.lowercased() {
        case "file": kind = .file
        case "dir": kind = .directory
        case "cdir", "pdir": return nil
        case let t where t.hasPrefix("os.unix=slink"):
            kind = .symlink
            if let colon = rawType.firstIndex(of: ":") { linkTarget = String(rawType[rawType.index(after: colon)...]) }
        case let t where t.hasPrefix("os.unix=symlink"): kind = .symlink
        default: kind = .other
        }

        let size: Int64? = (facts["size"] ?? facts["sizd"]).flatMap { Int64($0) }
        let modified = (facts["modify"]).flatMap { parseMLSDTime($0) }

        var permissions: UInt16?
        if let mode = facts["unix.mode"].map({ $0.hasPrefix("0o") ? String($0.dropFirst(2)) : $0 }),   // pyftpdlib sends "0o644"
           let value = UInt16(mode, radix: 8) {
            permissions = value & 0o7777
        }
        let owner = facts["unix.owner"] ?? facts["unix.uid"]
        let group = facts["unix.group"] ?? facts["unix.gid"]

        return FileEntry(path: directory.appending(name).string, name: name, kind: kind, size: size,
                         modified: modified, permissions: permissions, owner: owner, group: group,
                         symlinkTarget: linkTarget)
    }

    /// `YYYYMMDDHHMMSS[.sss]` in UTC.
    static func parseMLSDTime(_ value: String) -> Date? {
        let digits = value.prefix { $0.isNumber }
        guard digits.count >= 14 else { return nil }
        let d = Array(digits.utf8).map { Int($0) - 48 }
        func num(_ r: Range<Int>) -> Int { r.reduce(0) { $0 * 10 + d[$1] } }
        var fraction = 0.0
        if let dot = value.firstIndex(of: ".") {
            let frac = value[value.index(after: dot)...].prefix { $0.isNumber }
            if let f = Double("0." + frac) { fraction = f }
        }
        return utcDate(year: num(0..<4), month: num(4..<6), day: num(6..<8),
                       hour: num(8..<10), minute: num(10..<12), second: num(12..<14), fraction: fraction)
    }

    // MARK: LIST (Unix and DOS)

    static func parseList(_ rawLine: String, directory: RemotePath, now: Date = Date()) -> FileEntry? {
        var line = rawLine
        while line.hasSuffix("\r") || line.hasSuffix("\n") { line.removeLast() }
        guard !line.isEmpty else { return nil }
        if line.lowercased().hasPrefix("total ") { return nil }
        guard let first = line.first else { return nil }
        if first.isNumber { return parseDOS(line, directory: directory) }
        if "-dlbcps".contains(first) { return parseUnix(line, directory: directory, now: now) }
        return nil
    }

    private static let months: [String: Int] = [
        "jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6,
        "jul": 7, "aug": 8, "sep": 9, "oct": 10, "nov": 11, "dec": 12,
    ]

    /// Splits off `count` whitespace-separated tokens and returns them with the remainder of the line
    /// (preserving the exact spacing of what follows, which matters for names).
    private static func tokens(_ line: String, count: Int) -> (tokens: [Substring], rest: Substring)? {
        var tokens: [Substring] = []
        var idx = line.startIndex
        while tokens.count < count {
            while idx < line.endIndex, line[idx] == " " || line[idx] == "\t" { idx = line.index(after: idx) }
            guard idx < line.endIndex else { return nil }
            let start = idx
            while idx < line.endIndex, line[idx] != " ", line[idx] != "\t" { idx = line.index(after: idx) }
            tokens.append(line[start..<idx])
        }
        // exactly one separator belongs to the format; the rest (if any) is part of the name
        if idx < line.endIndex { idx = line.index(after: idx) }
        return (tokens, line[idx...])
    }

    static func parseUnix(_ line: String, directory: RemotePath, now: Date = Date()) -> FileEntry? {
        // Standard: perms links owner group size month day time|year name (8 tokens before the name).
        // Some servers omit the group column (7 tokens).
        if let t = tokens(line, count: 8), months[t.tokens[5].lowercased()] != nil, Int64(t.tokens[4]) != nil {
            return buildUnix(perms: String(t.tokens[0]), owner: t.tokens[2], group: t.tokens[3], size: t.tokens[4],
                             month: t.tokens[5], day: t.tokens[6], timeOrYear: t.tokens[7], rest: t.rest,
                             directory: directory, now: now)
        }
        if let t = tokens(line, count: 7), months[t.tokens[4].lowercased()] != nil, Int64(t.tokens[3]) != nil {
            return buildUnix(perms: String(t.tokens[0]), owner: t.tokens[2], group: nil, size: t.tokens[3],
                             month: t.tokens[4], day: t.tokens[5], timeOrYear: t.tokens[6], rest: t.rest,
                             directory: directory, now: now)
        }
        return nil
    }

    private static func buildUnix(perms: String, owner: Substring?, group: Substring?, size: Substring,
                                  month monthTok: Substring, day dayTok: Substring, timeOrYear: Substring,
                                  rest: Substring, directory: RemotePath, now: Date) -> FileEntry? {
        guard perms.count >= 10, let month = months[monthTok.lowercased()], let day = Int(dayTok) else { return nil }
        var nameField = String(rest)
        guard !nameField.isEmpty else { return nil }

        let kind: FileKind
        switch perms.first! {
        case "d": kind = .directory
        case "l": kind = .symlink
        case "-": kind = .file
        default: kind = .other
        }

        var linkTarget: String?
        if kind == .symlink, let r = nameField.range(of: " -> ") {
            linkTarget = String(nameField[r.upperBound...])
            nameField = String(nameField[..<r.lowerBound])
        }
        if nameField == "." || nameField == ".." { return nil }

        return FileEntry(path: directory.appending(nameField).string, name: nameField, kind: kind,
                         size: Int64(size), modified: unixDate(month: month, day: day, timeOrYear: String(timeOrYear), now: now),
                         permissions: parsePermissions(perms), owner: owner.map(String.init),
                         group: group.map(String.init), symlinkTarget: linkTarget)
    }

    /// "rwxr-xr-x" (optionally preceded by the type character and followed by "+"/"@") to mode bits.
    static func parsePermissions(_ s: String) -> UInt16? {
        let chars = Array(s)
        guard chars.count >= 10 else { return nil }
        var mode: UInt16 = 0
        let rwx = chars[1...9]
        for (i, c) in rwx.enumerated() {
            let bit = UInt16(1 << (8 - i))
            switch c {
            case "r", "w", "x": mode |= bit
            case "s": mode |= bit; mode |= (i == 2 ? 0o4000 : 0o2000)
            case "S": mode |= (i == 2 ? 0o4000 : 0o2000)
            case "t": mode |= bit; mode |= 0o1000
            case "T": mode |= 0o1000
            default: break
            }
        }
        return mode
    }

    private static func unixDate(month: Int, day: Int, timeOrYear: String, now: Date) -> Date? {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let nowYear = cal.component(.year, from: now)
        if timeOrYear.contains(":") {
            let hm = timeOrYear.split(separator: ":")
            guard hm.count >= 2, let h = Int(hm[0]), let m = Int(hm[1]) else { return nil }
            var year = nowYear
            if let candidate = utcDate(year: year, month: month, day: day, hour: h, minute: m, second: 0),
               candidate > now.addingTimeInterval(2 * 86_400) {
                year -= 1   // a "time" format date in the future belongs to the previous year
            }
            return utcDate(year: year, month: month, day: day, hour: h, minute: m, second: 0)
        }
        guard let year = Int(timeOrYear) else { return nil }
        return utcDate(year: year, month: month, day: day, hour: 0, minute: 0, second: 0)
    }

    /// `01-15-24  02:30PM       <DIR>          name` or `01-15-2024 14:30 1234 name`.
    static func parseDOS(_ line: String, directory: RemotePath) -> FileEntry? {
        guard let t = tokens(line, count: 3) else { return nil }
        let dateParts = t.tokens[0].split(separator: "-")
        guard dateParts.count == 3, let a = Int(dateParts[0]), let b = Int(dateParts[1]), var year = Int(dateParts[2]) else { return nil }
        var month = a, day = b
        if a > 12 { month = b; day = a }                      // dd-mm-yy variant
        if dateParts[2].count <= 2 { year += year < 70 ? 2000 : 1900 }

        var timeStr = t.tokens[1].uppercased()
        var pm = false, am = false
        if timeStr.hasSuffix("PM") { pm = true; timeStr.removeLast(2) }
        else if timeStr.hasSuffix("AM") { am = true; timeStr.removeLast(2) }
        let hm = timeStr.split(separator: ":")
        guard hm.count >= 2, var hour = Int(hm[0]), let minute = Int(hm[1]) else { return nil }
        if pm && hour < 12 { hour += 12 }
        if am && hour == 12 { hour = 0 }

        var kind: FileKind = .file
        var size: Int64?
        if t.tokens[2].uppercased() == "<DIR>" { kind = .directory }
        else if let s = Int64(t.tokens[2]) { size = s }
        else { return nil }

        var name = String(t.rest)
        // IIS pads between the size/<DIR> column and the name with extra spaces
        while name.hasPrefix(" ") { name.removeFirst() }
        guard !name.isEmpty, name != ".", name != ".." else { return nil }

        return FileEntry(path: directory.appending(name).string, name: name, kind: kind, size: size,
                         modified: utcDate(year: year, month: month, day: day, hour: hour, minute: minute, second: 0))
    }

    // MARK: helpers

    static func utcDate(year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int,
                        fraction: Double = 0) -> Date? {
        var comps = DateComponents()
        comps.year = year; comps.month = month; comps.day = day
        comps.hour = hour; comps.minute = minute; comps.second = second
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        guard let d = cal.date(from: comps) else { return nil }
        return d.addingTimeInterval(fraction)
    }
}
