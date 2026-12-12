import CryptoKit
import Darwin
import Foundation
import zlib

/// Wildcards as in Total Commander: "*.jpg;*.png|*kopia*" means jpg and png, except names containing "kopia".
struct Mask: Equatable, Sendable {
    private let include: [String], exclude: [String]

    init(_ text: String) {
        func split(_ s: Substring) -> [String] {
            s.split(whereSeparator: { $0 == ";" || $0 == "," }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        let halves = text.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
        include = split(halves.first ?? "")
        exclude = halves.count > 1 ? split(halves[1]) : []
    }

    func matches(_ name: String) -> Bool {
        let n = name.precomposedStringWithCanonicalMapping.lowercased()
        func hit(_ pattern: String) -> Bool {
            let p = pattern.precomposedStringWithCanonicalMapping.lowercased()
            if p == "*.*" { return true }
            if !p.contains(where: { "*?[".contains($0) }) { return n.contains(p) }
            return fnmatch(p, n, 0) == 0
        }
        return (include.isEmpty || include.contains(where: hit)) && !exclude.contains(where: hit)
    }
}

enum FolderSize {
    static func measure(_ path: String, token: CancelToken) throws -> (bytes: Int64, files: Int, folders: Int) {
        try token.check()
        guard let info = try? Sys.info(path) else { return (0, 0, 0) }
        guard info.kind == .directory else { return (info.size, 1, 0) }
        var total: (bytes: Int64, files: Int, folders: Int) = (0, 0, 1)
        for name in (try? Sys.list(path)) ?? [] {
            let s = try measure(path.appendingPath(name), token: token)
            total = (total.bytes + s.bytes, total.files + s.files, total.folders + s.folders)
        }
        return total
    }
}

// MARK: Checksums

enum ChecksumKind: String, CaseIterable, Sendable {
    case sha256, sha1, md5, sfv
    var suffix: String { rawValue }
    var title: String { self == .sfv ? "CRC32 (SFV)" : rawValue.uppercased() }
}

enum Checksum {
    static func of(_ path: String, _ kind: ChecksumKind, token: CancelToken = CancelToken(),
                   limit: Int64 = .max, progress: (Int64) -> Void = { _ in }) throws -> String {
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { throw PosixError(code: errno) }
        defer { close(fd) }
        var sha256 = SHA256(), sha1 = Insecure.SHA1(), md5 = Insecure.MD5(), crc = crc32(0, nil, 0)
        let size = 1 << 20
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        defer { buffer.deallocate() }
        var left = limit
        while left > 0 {
            try token.check()
            let n = read(fd, buffer, Int(min(Int64(size), left)))
            if n < 0 { throw PosixError(code: errno) }
            if n == 0 { break }
            left -= Int64(n)
            let data = UnsafeRawBufferPointer(start: buffer, count: n)
            switch kind {
            case .sha256: sha256.update(bufferPointer: data)
            case .sha1: sha1.update(bufferPointer: data)
            case .md5: md5.update(bufferPointer: data)
            case .sfv: crc = crc32(crc, buffer.assumingMemoryBound(to: UInt8.self), UInt32(n))
            }
            progress(Int64(n))
        }
        func hex(_ d: some Sequence<UInt8>) -> String { d.map { String(format: "%02x", $0) }.joined() }
        return switch kind {
        case .sha256: hex(sha256.finalize())
        case .sha1: hex(sha1.finalize())
        case .md5: hex(md5.finalize())
        case .sfv: String(format: "%08X", UInt32(crc))
        }
    }

    /// All regular files under the given items, with paths relative to their folder.
    static func files(_ sources: [String]) -> [(path: String, name: String, size: Int64)] {
        var result: [(String, String, Int64)] = []
        func visit(_ path: String, _ name: String) {
            guard let info = try? Sys.info(path) else { return }
            if info.kind == .file { result.append((path, name, info.size)) }
            guard info.kind == .directory, let names = try? Sys.list(path) else { return }
            let all = Set(names)
            for child in names where !Planner.isIgnored(child, siblings: all) { visit(path.appendingPath(child), name + "/" + child) }
        }
        for source in sources { visit(source, source.fileName) }
        return result
    }

    static func create(_ target: String, sources: [String], kind: ChecksumKind, token: CancelToken,
                       progress: (Int64, String) -> Void = { _, _ in }) throws -> Int {
        if try Sys.info(target) != nil { throw PosixError(code: EEXIST) }
        var text = ""
        let files = files(sources)
        for file in files {
            let sum = try of(file.path, kind, token: token) { progress($0, file.name) }
            text += kind == .sfv ? "\(file.name) \(sum)\n" : "\(sum) *\(file.name)\n"
        }
        try Data(text.utf8).write(to: URL(fileURLWithPath: target), options: .withoutOverwriting)
        return files.count
    }

    static func isChecksumFile(_ name: String) -> Bool {
        ChecksumKind(rawValue: (name as NSString).pathExtension.lowercased()) != nil
    }

    /// Bytes that `verify` will have to read.
    static func listedBytes(_ file: String) -> Int64 {
        guard let text = try? String(contentsOfFile: file, encoding: .utf8) else { return 0 }
        let isSFV = (file as NSString).pathExtension.lowercased() == "sfv"
        return entries(text, isSFV: isSFV).reduce(0) { $0 + ((try? Sys.info(file.parentPath.appendingPath($1.name)))??.size ?? 0) }
    }

    private static func entries(_ text: String, isSFV: Bool) -> [(sum: String, name: String)] {
        text.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix(";") }.compactMap { line in
            let parts = line.trimmingCharacters(in: .whitespaces)
            guard let space = isSFV ? parts.lastIndex(of: " ") : parts.firstIndex(of: " ") else { return nil }
            let first = String(parts[..<space]), second = String(parts[parts.index(after: space)...])
            var name = isSFV ? first : second
            while let c = name.first, c == " " || c == "*" { name.removeFirst() }
            return (isSFV ? second : first, name.replacingOccurrences(of: "\\", with: "/"))
        }
    }

    static func verify(_ file: String, token: CancelToken,
                       progress: (Int64, String) -> Void = { _, _ in }) throws -> (good: Int, issues: [Issue]) {
        guard let kind = ChecksumKind(rawValue: (file as NSString).pathExtension.lowercased()) else { throw PosixError(code: EINVAL) }
        let text = String(decoding: try Data(contentsOf: URL(fileURLWithPath: file)), as: UTF8.self)
        var good = 0, issues: [Issue] = []
        for (sum, name) in entries(text, isSFV: kind == .sfv) {
            let path = file.parentPath.appendingPath(name)
            do {
                if try of(path, kind, token: token, progress: { progress($0, name) }).lowercased() == sum.lowercased() { good += 1 }
                else { issues.append(Issue(path: path, reason: .checksumMismatch)) }
            } catch let e as PosixError { issues.append(Issue(path: path, reason: .system(e.code))) }
        }
        return (good, issues)
    }
}

// MARK: Splitting

enum Splitter {
    static func split(_ path: String, into folder: String, partSize: Int64, token: CancelToken,
                      progress: (Int64, String) -> Void = { _, _ in }) throws -> Int {
        guard partSize > 0, let info = try Sys.info(path), info.kind == .file, info.size > partSize else { throw PosixError(code: EINVAL) }
        let count = Int((info.size + partSize - 1) / partSize)
        guard count <= 999 else { throw PosixError(code: EFBIG) }
        let names = (1...count).map { folder.appendingPath(path.fileName + String(format: ".%03d", $0)) }
        for name in names where try Sys.info(name) != nil { throw PosixError(code: EEXIST) }
        var written: [String] = [], finished = false
        defer { if !finished { written.forEach { unlink($0) } } }
        let source = open(path, O_RDONLY)
        guard source >= 0 else { throw PosixError(code: errno) }
        defer { close(source) }
        for name in names {
            let target = open(name, O_WRONLY | O_CREAT | O_EXCL, 0o644)
            guard target >= 0 else { throw PosixError(code: errno) }
            written.append(name)
            defer { close(target) }
            _ = try copy(source, target, partSize, token) { progress($0, name.fileName) }
        }
        guard try names.reduce(Int64(0), { $0 + (try Sys.info($1)?.size ?? 0) }) == info.size else { throw PosixError(code: EIO) }
        finished = true
        return count
    }

    /// Parts "film.mov.001", "film.mov.002"… → "film.mov"
    static func parts(startingWith first: String) -> [String] {
        guard (first as NSString).pathExtension == "001" else { return [] }
        let stem = (first as NSString).deletingPathExtension
        var result: [String] = []
        while let path = Optional(stem + String(format: ".%03d", result.count + 1)), (try? Sys.info(path))??.kind == .file { result.append(path) }
        return result
    }

    static func combine(_ first: String, into folder: String, token: CancelToken,
                        progress: (Int64, String) -> Void = { _, _ in }) throws -> String {
        let parts = parts(startingWith: first)
        guard !parts.isEmpty else { throw PosixError(code: EINVAL) }
        let target = folder.appendingPath((first.fileName as NSString).deletingPathExtension)
        if try Sys.info(target) != nil { throw PosixError(code: EEXIST) }
        let partial = folder.appendingPath(Planner.partialPrefix + UUID().uuidString.prefix(8).lowercased() + ".part")
        let out = open(partial, O_WRONLY | O_CREAT | O_EXCL, 0o644)
        guard out >= 0 else { throw PosixError(code: errno) }
        defer { unlink(partial) }
        do {
            defer { close(out) }
            for part in parts {
                let fd = open(part, O_RDONLY)
                guard fd >= 0 else { throw PosixError(code: errno) }
                defer { close(fd) }
                let copied = try copy(fd, out, .max, token) { progress($0, part.fileName) }
                guard copied == (try Sys.info(part))?.size else { throw PosixError(code: EIO) }
            }
            if fsync(out) != 0 && errno != ENOTSUP && errno != EINVAL { throw PosixError(code: errno) }
        }
        try Sys.renameExclusive(partial, target)
        return target
    }

    private static func copy(_ from: Int32, _ to: Int32, _ limit: Int64, _ token: CancelToken, _ progress: (Int64) -> Void) throws -> Int64 {
        let size = 1 << 20
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        defer { buffer.deallocate() }
        var total: Int64 = 0
        while total < limit {
            try token.check()
            let n = read(from, buffer, Int(min(Int64(size), limit - total)))
            if n < 0 { throw PosixError(code: errno) }
            if n == 0 { break }
            try Archive.writeAll(to, buffer, n)
            total += Int64(n)
            progress(Int64(n))
        }
        return total
    }
}

// MARK: Searching

struct SearchQuery: Equatable, Sendable {
    var mask = ""
    var text = ""
    var minBytes: Int64?
    var maxBytes: Int64?
    var newerThanDays: Int?
    var includeHidden = false
    var onlyDuplicates = false

    var isEmpty: Bool { mask.isEmpty && text.isEmpty && minBytes == nil && maxBytes == nil && newerThanDays == nil && !onlyDuplicates }
}

enum FileFinder {
    static func search(_ root: String, _ query: SearchQuery, limit: Int = 5000, token: CancelToken,
                       now: Date = .now, onFound: (String) -> Void = { _ in }) throws -> [String] {
        let mask = Mask(query.mask)
        let needsFile = !query.text.isEmpty || query.minBytes != nil || query.maxBytes != nil || query.onlyDuplicates
        var found: [String] = []
        var pending = [root]
        while let folder = pending.popLast() {
            try token.check()
            for name in (try? Sys.list(folder)) ?? [] {
                if !query.includeHidden && name.hasPrefix(".") { continue }
                let path = folder.appendingPath(name)
                guard let info = try? Sys.info(path) else { continue }
                if info.kind == .directory { pending.append(path) }
                guard mask.matches(name), !needsFile || info.kind == .file else { continue }
                if let min = query.minBytes, info.size < min { continue }
                if let max = query.maxBytes, info.size > max { continue }
                if let days = query.newerThanDays, info.modified < now.timeIntervalSince1970 - Double(days) * 86400 { continue }
                if !query.text.isEmpty, try !contains(path, query.text, token: token) { continue }
                found.append(path)
                if !query.onlyDuplicates { onFound(path) }
                if found.count >= limit && !query.onlyDuplicates { return found }
            }
        }
        return query.onlyDuplicates ? try duplicates(found, token: token).flatMap { $0 } : found
    }

    /// Case-insensitive search in the raw bytes, in UTF-8 and UTF-16.
    static func contains(_ path: String, _ text: String, token: CancelToken) throws -> Bool {
        guard let file = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? file.close() }
        // Both cases of every character are folded by comparing lowercased windows.
        let needle = text.precomposedStringWithCanonicalMapping.lowercased()
        let overlap = needle.utf8.count * 2 + 8
        var tail = Data()
        while true {
            try token.check()
            guard let chunk = try? file.read(upToCount: 1 << 20), !chunk.isEmpty else { return false }
            let window = tail + chunk
            if String(decoding: window, as: UTF8.self).precomposedStringWithCanonicalMapping.lowercased().contains(needle) { return true }
            if window.contains(0) {
                for start in [0, 1] {
                    let even = window.dropFirst(start)
                    if String(decoding: even.dropLast(even.count % 2).withUnsafeBytes { Array($0.bindMemory(to: UInt16.self)) }, as: UTF16.self)
                        .lowercased().contains(needle) { return true }
                }
            }
            tail = window.suffix(overlap)
        }
    }

    /// Groups of files with identical content. Hard links to one file do not count as duplicates.
    static func duplicates(_ paths: [String], token: CancelToken) throws -> [[String]] {
        var bySize: [Int64: [(String, FileInfo)]] = [:]
        for path in paths {
            if let info = try? Sys.info(path), info.kind == .file, info.size > 0 { bySize[info.size, default: []].append((path, info)) }
        }
        var groups: [[String]] = []
        for (_, files) in bySize where files.count > 1 {
            var seen: Set<UInt64> = []
            let unique = files.filter { seen.insert($0.1.inode).inserted || $0.1.device != files[0].1.device }.map(\.0)
            var byStart: [String: [String]] = [:]
            for path in unique { if let h = try? Checksum.of(path, .sha256, token: token, limit: 65536) { byStart[h, default: []].append(path) } }
            for (_, similar) in byStart where similar.count > 1 {
                var byAll: [String: [String]] = [:]
                for path in similar {
                    try token.check()
                    if let h = try? Checksum.of(path, .sha256, token: token) { byAll[h, default: []].append(path) }
                }
                groups += byAll.values.filter { $0.count > 1 }.map { $0.sorted() }
            }
        }
        try token.check()
        return groups.sorted { $0[0] < $1[0] }
    }
}

// MARK: Multi-rename

struct RenameRule: Equatable, Sendable {
    enum LetterCase: String, CaseIterable, Sendable { case keep, lower, upper, title }
    /// [N] name, [N2-5] part of the name, [E] extension, [C] counter, [P] parent folder, [Y][M][D][h][m][s] date
    var name = "[N]"
    var ext = "[E]"
    var find = ""
    var replace = ""
    var isRegex = false
    var letterCase = LetterCase.keep
    var start = 1
    var step = 1
    var digits = 1

    func apply(to path: String, index: Int, modified: Date, isFolder: Bool) -> String {
        let full = path.fileName as NSString
        let stem = isFolder ? full as String : full.deletingPathExtension
        let suffix = isFolder ? "" : full.pathExtension
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: modified)
        let counter = String(format: "%0\(max(1, min(digits, 12)))d", start + index * step)

        func expand(_ pattern: String) -> String {
            var out = "", rest = Substring(pattern)
            while let open = rest.firstIndex(of: "["), let close = rest[open...].firstIndex(of: "]") {
                out += rest[..<open]
                let tag = String(rest[rest.index(after: open)..<close])
                func two(_ n: Int?) -> String { String(format: "%02d", n ?? 0) }
                switch tag {
                case "N": out += stem
                case "E": out += suffix
                case "C": out += counter
                case "P": out += path.parentPath.fileName
                case "Y": out += String(format: "%04d", parts.year ?? 0)
                case "M": out += two(parts.month)
                case "D": out += two(parts.day)
                case "h": out += two(parts.hour)
                case "m": out += two(parts.minute)
                case "s": out += two(parts.second)
                default:
                    let range = tag.dropFirst().split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
                    if tag.hasPrefix("N"), let from = range.first.flatMap({ Int($0) }), from >= 1 {
                        let to = range.count == 1 ? from : Int(range[1]) ?? stem.count
                        out += stem.dropFirst(from - 1).prefix(max(0, to - from + 1))
                    } else { out += "[\(tag)]" }
                }
                rest = rest[rest.index(after: close)...]
            }
            return out + rest
        }
        var result = expand(name)
        if !find.isEmpty {
            result = result.replacingOccurrences(of: find, with: replace, options: isRegex ? .regularExpression : .caseInsensitive)
        }
        let extended = expand(ext)
        if !extended.isEmpty { result += "." + extended }
        return switch letterCase {
        case .keep: result
        case .lower: result.lowercased()
        case .upper: result.uppercased()
        case .title: result.prefix(1).uppercased() + result.dropFirst().lowercased()
        }
    }
}

enum MultiRename {
    struct Change: Equatable, Sendable { let from: String; let to: String }
    enum Problem: Equatable, Sendable { case badName, duplicate, exists }

    static func problems(_ changes: [Change]) -> [String: Problem] {
        var result: [String: Problem] = [:], used: [String: String] = [:]
        let moving = Set(changes.map(\.from))
        for change in changes {
            let name = change.to.fileName, key = change.to.precomposedStringWithCanonicalMapping.lowercased()
            if name.isEmpty || name == "." || name == ".." || change.to.parentPath != change.from.parentPath || name.utf8.count > 255 { result[change.from] = .badName }
            else if let other = used[key] { result[change.from] = .duplicate; result[other] = .duplicate }
            else if change.from != change.to, !moving.contains(change.to), let existing = try? Sys.info(change.to),
                    let mine = try? Sys.info(change.from), !existing.isSameFile(as: mine) { result[change.from] = .exists }
            used[key] = change.from
        }
        return result
    }

    /// All or nothing: every file first gets a temporary name, so names may be swapped freely. Any error restores the old names.
    static func perform(_ changes: [Change]) throws {
        let changes = changes.filter { $0.from != $0.to }
        guard problems(changes).isEmpty else { throw PosixError(code: EEXIST) }
        var done: [(now: String, before: String)] = []
        do {
            var temporary: [(String, Change)] = []
            for change in changes {
                let temp = change.from.parentPath.appendingPath(Planner.partialPrefix + UUID().uuidString.lowercased())
                try Sys.renameExclusive(change.from, temp)
                done.append((temp, change.from))
                temporary.append((temp, change))
            }
            for (index, (temp, change)) in temporary.enumerated() {
                try Sys.renameExclusive(temp, change.to)
                done[index].now = change.to
            }
        } catch {
            // First back to temporary names, in case old and new names overlap.
            for index in done.indices where !done[index].now.fileName.hasPrefix(Planner.partialPrefix) {
                let temp = done[index].before.parentPath.appendingPath(Planner.partialPrefix + UUID().uuidString.lowercased())
                if (try? Sys.renameExclusive(done[index].now, temp)) != nil { done[index].now = temp }
            }
            for item in done { try? Sys.renameExclusive(item.now, item.before) }
            throw error
        }
    }
}

// MARK: Attributes

struct FileAttributes: Equatable, Sendable {
    var modified: Date
    var permissions: Int
    var isLocked: Bool
    var isHidden: Bool

    static func read(_ path: String) throws -> FileAttributes {
        guard let info = try Sys.info(path) else { throw PosixError(code: ENOENT) }
        let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int ?? 0
        return FileAttributes(modified: Date(timeIntervalSince1970: info.modified), permissions: mode & 0o777,
                              isLocked: info.flags & UInt32(UF_IMMUTABLE) != 0, isHidden: info.flags & UInt32(UF_HIDDEN) != 0)
    }

    func apply(to path: String, changedFrom old: FileAttributes) throws {
        guard let info = try Sys.info(path) else { throw PosixError(code: ENOENT) }
        func check(_ rc: Int32) throws { if rc != 0 { throw PosixError(code: errno) } }
        let unlocked = info.flags & ~UInt32(UF_IMMUTABLE)
        if unlocked != info.flags { try check(lchflags(path, unlocked)) }
        if permissions != old.permissions { try check(lchmod(path, mode_t(permissions & 0o777))) }
        if modified != old.modified {
            let t = timeval(tv_sec: Int(modified.timeIntervalSince1970), tv_usec: 0)
            try check(lutimes(path, [t, t]))
        }
        var flags = unlocked
        if isHidden { flags |= UInt32(UF_HIDDEN) } else { flags &= ~UInt32(UF_HIDDEN) }
        if isLocked { flags |= UInt32(UF_IMMUTABLE) }
        if flags != unlocked { try check(lchflags(path, flags)) }
    }
}

// MARK: Comparing two files

enum FileComparison: Equatable, Sendable {
    case identical
    case binary(firstDifference: Int64)
    case text([Line])

    struct Line: Equatable, Sendable { var left: String?; var right: String? ; var isChanged: Bool }

    static func compare(_ a: String, _ b: String, token: CancelToken = CancelToken()) throws -> FileComparison {
        if try Sys.contentsEqual(a, b, token: token) { return .identical }
        let limit: Int64 = 2 << 20
        if let ia = try Sys.info(a, followLinks: true), let ib = try Sys.info(b, followLinks: true), ia.size <= limit, ib.size <= limit,
           let ta = String(data: try Data(contentsOf: URL(fileURLWithPath: a)), encoding: .utf8),
           let tb = String(data: try Data(contentsOf: URL(fileURLWithPath: b)), encoding: .utf8),
           !ta.contains("\0"), !tb.contains("\0") {
            let la = ta.components(separatedBy: .newlines), lb = tb.components(separatedBy: .newlines)
            if la.count <= 5000, lb.count <= 5000 { return .text(align(la, lb)) }
        }
        return .binary(firstDifference: try firstDifference(a, b, token))
    }

    private static func align(_ a: [String], _ b: [String]) -> [Line] {
        var removed: Set<Int> = [], inserted: Set<Int> = []
        for change in b.difference(from: a) {
            switch change {
            case .remove(let i, _, _): removed.insert(i)
            case .insert(let i, _, _): inserted.insert(i)
            }
        }
        var lines: [Line] = [], i = 0, j = 0
        while i < a.count || j < b.count {
            let r = i < a.count && removed.contains(i), n = j < b.count && inserted.contains(j)
            if r || n {
                lines.append(Line(left: r ? a[i] : nil, right: n ? b[j] : nil, isChanged: true))
                if r { i += 1 }
                if n { j += 1 }
            } else {
                lines.append(Line(left: i < a.count ? a[i] : nil, right: j < b.count ? b[j] : nil, isChanged: false))
                i += 1
                j += 1
            }
        }
        return lines
    }

    private static func firstDifference(_ a: String, _ b: String, _ token: CancelToken) throws -> Int64 {
        guard let fa = FileHandle(forReadingAtPath: a), let fb = FileHandle(forReadingAtPath: b) else { throw PosixError(code: EACCES) }
        defer { try? fa.close(); try? fb.close() }
        var offset: Int64 = 0
        while true {
            try token.check()
            let da = try fa.read(upToCount: 1 << 20) ?? Data(), db = try fb.read(upToCount: 1 << 20) ?? Data()
            if da != db {
                let same = zip(da, db).prefix { $0 == $1 }.count
                return offset + Int64(same)
            }
            if da.isEmpty { return offset }
            offset += Int64(da.count)
        }
    }
}
