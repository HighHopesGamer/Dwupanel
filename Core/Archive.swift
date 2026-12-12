import Darwin
import Foundation

// libarchive ships with macOS, but without headers, so the few functions used are declared here.
private typealias Handle = OpaquePointer
@_silgen_name("archive_read_new") private func archive_read_new() -> Handle
@_silgen_name("archive_read_free") private func archive_read_free(_ a: Handle) -> Int32
@_silgen_name("archive_read_support_filter_all") private func archive_read_support_filter_all(_ a: Handle) -> Int32
@_silgen_name("archive_read_support_format_all") private func archive_read_support_format_all(_ a: Handle) -> Int32
@_silgen_name("archive_read_support_format_raw") private func archive_read_support_format_raw(_ a: Handle) -> Int32
@_silgen_name("archive_read_add_passphrase") private func archive_read_add_passphrase(_ a: Handle, _ p: UnsafePointer<CChar>) -> Int32
@_silgen_name("archive_read_open_filename") private func archive_read_open_filename(_ a: Handle, _ f: UnsafePointer<CChar>, _ block: Int) -> Int32
@_silgen_name("archive_read_next_header") private func archive_read_next_header(_ a: Handle, _ e: UnsafeMutablePointer<Handle?>) -> Int32
@_silgen_name("archive_read_data") private func archive_read_data(_ a: Handle, _ b: UnsafeMutableRawPointer, _ n: Int) -> Int
@_silgen_name("archive_error_string") private func archive_error_string(_ a: Handle) -> UnsafePointer<CChar>?
@_silgen_name("archive_entry_pathname_utf8") private func archive_entry_pathname_utf8(_ e: Handle) -> UnsafePointer<CChar>?
@_silgen_name("archive_entry_pathname") private func archive_entry_pathname(_ e: Handle) -> UnsafePointer<CChar>?
@_silgen_name("archive_entry_symlink_utf8") private func archive_entry_symlink_utf8(_ e: Handle) -> UnsafePointer<CChar>?
@_silgen_name("archive_entry_hardlink_utf8") private func archive_entry_hardlink_utf8(_ e: Handle) -> UnsafePointer<CChar>?
@_silgen_name("archive_entry_size") private func archive_entry_size(_ e: Handle) -> Int64
@_silgen_name("archive_entry_mtime") private func archive_entry_mtime(_ e: Handle) -> Int
@_silgen_name("archive_entry_filetype") private func archive_entry_filetype(_ e: Handle) -> mode_t
@_silgen_name("archive_entry_perm") private func archive_entry_perm(_ e: Handle) -> mode_t
@_silgen_name("archive_entry_is_encrypted") private func archive_entry_is_encrypted(_ e: Handle) -> Int32
@_silgen_name("archive_entry_new") private func archive_entry_new() -> Handle
@_silgen_name("archive_entry_free") private func archive_entry_free(_ e: Handle)
@_silgen_name("archive_entry_set_pathname") private func archive_entry_set_pathname(_ e: Handle, _ s: UnsafePointer<CChar>)
@_silgen_name("archive_entry_update_symlink_utf8") private func archive_entry_update_symlink_utf8(_ e: Handle, _ s: UnsafePointer<CChar>) -> Int32
@_silgen_name("archive_entry_set_size") private func archive_entry_set_size(_ e: Handle, _ n: Int64)
@_silgen_name("archive_entry_set_mtime") private func archive_entry_set_mtime(_ e: Handle, _ s: Int, _ ns: Int)
@_silgen_name("archive_entry_set_filetype") private func archive_entry_set_filetype(_ e: Handle, _ t: UInt32)
@_silgen_name("archive_entry_set_perm") private func archive_entry_set_perm(_ e: Handle, _ p: mode_t)
@_silgen_name("archive_write_new") private func archive_write_new() -> Handle
@_silgen_name("archive_write_free") private func archive_write_free(_ a: Handle) -> Int32
@_silgen_name("archive_write_close") private func archive_write_close(_ a: Handle) -> Int32
@_silgen_name("archive_write_set_format_zip") private func archive_write_set_format_zip(_ a: Handle) -> Int32
@_silgen_name("archive_write_set_format_7zip") private func archive_write_set_format_7zip(_ a: Handle) -> Int32
@_silgen_name("archive_write_set_format_pax_restricted") private func archive_write_set_format_pax_restricted(_ a: Handle) -> Int32
@_silgen_name("archive_write_add_filter_gzip") private func archive_write_add_filter_gzip(_ a: Handle) -> Int32
@_silgen_name("archive_write_add_filter_xz") private func archive_write_add_filter_xz(_ a: Handle) -> Int32
@_silgen_name("archive_write_set_options") private func archive_write_set_options(_ a: Handle, _ o: UnsafePointer<CChar>) -> Int32
@_silgen_name("archive_write_set_passphrase") private func archive_write_set_passphrase(_ a: Handle, _ p: UnsafePointer<CChar>) -> Int32
@_silgen_name("archive_write_open_filename") private func archive_write_open_filename(_ a: Handle, _ f: UnsafePointer<CChar>) -> Int32
@_silgen_name("archive_write_header") private func archive_write_header(_ a: Handle, _ e: Handle) -> Int32
@_silgen_name("archive_write_data") private func archive_write_data(_ a: Handle, _ b: UnsafeRawPointer, _ n: Int) -> Int

private let archiveEOF: Int32 = 1
private let archiveWarn: Int32 = -20

/// Names inside archives need a UTF-8 locale; GUI apps start with the plain "C" one.
private let prepareLocale: Void = { _ = setlocale(LC_CTYPE, "en_US.UTF-8") }()

enum ArchiveError: Error, Equatable {
    case passwordNeeded(wrong: Bool)
    case unreadable(String)
}

struct ArchiveEntry: Equatable, Sendable {
    var path: String
    var isFolder: Bool
    var size: Int64
    var modified: Date
}

enum ArchiveFormat: String, CaseIterable, Sendable {
    case zip, sevenZip, tarGz, tarXz
    var suffix: String {
        switch self {
        case .zip: "zip"
        case .sevenZip: "7z"
        case .tarGz: "tar.gz"
        case .tarXz: "tar.xz"
        }
    }
    var allowsPassword: Bool { self == .zip }
}

enum Archive {
    private static let containerTypes: Set<String> = [
        "zip", "7z", "rar", "tar", "tgz", "tbz", "tbz2", "txz", "tzst", "iso", "cab", "lha", "lzh", "cpio", "xar", "jar", "cbz", "cbr", "ar", "deb", "rpm",
    ]
    private static let singleTypes: Set<String> = ["gz", "bz2", "xz", "zst", "lzma", "z"]

    /// Can the file be opened like a folder?
    static func isArchive(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        return containerTypes.contains(ext) || singleTypes.contains(ext)
    }

    /// "photos.tar.gz" → "photos"
    static func stem(_ name: String) -> String {
        let one = (name as NSString).deletingPathExtension
        return (one as NSString).pathExtension.lowercased() == "tar" ? (one as NSString).deletingPathExtension : one
    }

    private static func isSingleFile(_ path: String) -> Bool {
        let name = path.fileName.lowercased() as NSString
        return singleTypes.contains(name.pathExtension) && !name.deletingPathExtension.hasSuffix(".tar")
    }

    /// Strips what could lead outside the destination. Returns nil for names that must not be extracted.
    static func safePath(_ raw: String) -> String? {
        var parts: [Substring] = []
        for part in raw.replacingOccurrences(of: "\\", with: "/").split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." || part.contains("\0") { return nil }
            parts.append(part)
        }
        return parts.isEmpty ? nil : parts.joined(separator: "/")
    }

    private static func isMacJunk(_ path: String) -> Bool {
        path == "__MACOSX" || path.hasPrefix("__MACOSX/") || path.fileName == ".DS_Store"
    }

    // MARK: Reading

    private static func text(_ a: Handle) -> String { archive_error_string(a).map { String(cString: $0) } ?? "?" }

    private static func failure(_ a: Handle, hasPassword: Bool) -> ArchiveError {
        let message = text(a), lower = message.lowercased()
        if lower.contains("passphrase") || lower.contains("encrypt") || lower.contains("password") {
            return .passwordNeeded(wrong: hasPassword)
        }
        return .unreadable(message)
    }

    private static func read(_ path: String, password: String?, token: CancelToken,
                             _ visit: (Handle, Handle, String) throws -> Void) throws {
        _ = prepareLocale
        let a = archive_read_new()
        defer { _ = archive_read_free(a) }
        _ = archive_read_support_filter_all(a)
        _ = archive_read_support_format_all(a)
        let single = isSingleFile(path)
        if single { _ = archive_read_support_format_raw(a) }
        if let password, !password.isEmpty { _ = archive_read_add_passphrase(a, password) }
        let hasPassword = password?.isEmpty == false
        guard archive_read_open_filename(a, path, 1 << 18) == 0 else { throw failure(a, hasPassword: hasPassword) }
        while true {
            try token.check()
            var pointer: Handle?
            let rc = archive_read_next_header(a, &pointer)
            if rc == archiveEOF { return }
            guard rc >= archiveWarn, let entry = pointer else { throw failure(a, hasPassword: hasPassword) }
            let cName = archive_entry_pathname_utf8(entry) ?? archive_entry_pathname(entry)
            var name = cName.map { String(cString: $0) } ?? "?"
            if single && name == "data" { name = stem(path.fileName) }
            try visit(a, entry, name)
        }
    }

    static func list(_ path: String, password: String? = nil, token: CancelToken = CancelToken()) throws -> [ArchiveEntry] {
        var found: [String: ArchiveEntry] = [:]
        try read(path, password: password, token: token) { _, entry, raw in
            guard let name = safePath(raw), !isMacJunk(name) else { return }
            let isFolder = archive_entry_filetype(entry) == S_IFDIR || raw.hasSuffix("/")
            let date = Date(timeIntervalSince1970: TimeInterval(archive_entry_mtime(entry)))
            found[name] = ArchiveEntry(path: name, isFolder: isFolder, size: isFolder ? 0 : archive_entry_size(entry), modified: date)
            // Many archives do not list their folders.
            var parent = name.parentPath
            while !parent.isEmpty, found[parent] == nil {
                found[parent] = ArchiveEntry(path: parent, isFolder: true, size: 0, modified: date)
                parent = parent.parentPath
            }
        }
        // "._name" next to "name" only holds Finder details of a Mac.
        return found.values.filter { entry in
            let name = entry.path.fileName
            return !name.hasPrefix("._") || found[entry.path.parentPath.isEmpty ? String(name.dropFirst(2)) : entry.path.parentPath + "/" + name.dropFirst(2)] == nil
        }.sorted { $0.path < $1.path }
    }

    /// Reads everything and checks the stored checksums without writing. Returns the number of files.
    static func test(_ path: String, password: String? = nil, token: CancelToken = CancelToken(),
                     progress: (Int64, String) -> Void = { _, _ in }) throws -> Int {
        var count = 0
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: 1 << 18, alignment: 16)
        defer { buffer.deallocate() }
        try read(path, password: password, token: token) { a, entry, name in
            guard archive_entry_filetype(entry) != S_IFDIR else { return }
            while true {
                try token.check()
                let n = archive_read_data(a, buffer, 1 << 18)
                if n < 0 { throw failure(a, hasPassword: password?.isEmpty == false) }
                if n == 0 { break }
                progress(Int64(n), name)
            }
            count += 1
        }
        return count
    }

    /// Extracts into an empty folder created by the caller.
    /// - Parameters:
    ///   - selection: paths inside the archive (with everything below them); nil extracts all.
    ///   - base: the part of the path to drop, so that selected items land directly in `folder`.
    static func extract(_ path: String, selection: [String]? = nil, base: String = "", to folder: String,
                        password: String? = nil, token: CancelToken = CancelToken(),
                        progress: (Int64, String) -> Void = { _, _ in }) throws -> [Issue] {
        var issues: [Issue] = []
        var made: Set<String> = [folder]
        var folderDates: [(String, Int)] = []
        var companions: [String] = []
        var links: [(link: String, target: String, depth: Int)] = []
        let prefix = base.isEmpty ? "" : base + "/"
        let quarantine = attribute("com.apple.quarantine", of: path)
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: 1 << 18, alignment: 16)
        defer { buffer.deallocate() }

        func makeFolder(_ target: String) throws {
            guard !made.contains(target) else { return }
            try makeFolder(target.parentPath)
            do { try Sys.makeDirectory(target) } catch let e as PosixError where e.code == EEXIST {
                guard try Sys.info(target)?.kind == .directory else { throw e }
            }
            made.insert(target)
        }

        try read(path, password: password, token: token) { a, entry, raw in
            guard let name = safePath(raw) else {
                if raw != "." && raw != "./" && raw != "/" { issues.append(Issue(path: raw, reason: .unsafeName)) }
                return
            }
            guard !isMacJunk(name), name.hasPrefix(prefix) else { return }
            if let selection, !selection.contains(where: { name == $0 || name.hasPrefix($0 + "/") }) { return }
            let relative = String(name.dropFirst(prefix.count))
            let target = folder.appendingPath(relative)
            let type = archive_entry_filetype(entry)
            do {
                if type == S_IFDIR || raw.hasSuffix("/") {
                    try makeFolder(target)
                    folderDates.append((target, archive_entry_mtime(entry)))
                    return
                }
                try makeFolder(target.parentPath)
                if type == S_IFLNK {
                    // Created at the very end, so nothing can ever be written through a link.
                    links.append((target, archive_entry_symlink_utf8(entry).map { String(cString: $0) } ?? "", relative.split(separator: "/").count - 1))
                    return
                }
                if let hard = archive_entry_hardlink_utf8(entry).map({ String(cString: $0) }) {
                    guard let source = safePath(hard), source.hasPrefix(prefix) else { throw PosixError(code: ENOENT) }
                    try Sys.copy(folder.appendingPath(String(source.dropFirst(prefix.count))), target, recursive: false, token: token) { _ in }
                    return
                }
                guard type == S_IFREG || type == 0 else {
                    issues.append(Issue(path: raw, reason: .specialFile))
                    return
                }
                let fd = open(target, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
                guard fd >= 0 else { throw PosixError(code: errno) }
                var complete = false
                defer {
                    close(fd)
                    if !complete { unlink(target) }
                }
                while true {
                    try token.check()
                    let n = archive_read_data(a, buffer, 1 << 18)
                    if n < 0 { throw failure(a, hasPassword: password?.isEmpty == false) }
                    if n == 0 { break }
                    try writeAll(fd, buffer, n)
                    progress(Int64(n), name)
                }
                if let quarantine { _ = quarantine.withUnsafeBytes { fsetxattr(fd, "com.apple.quarantine", $0.baseAddress, $0.count, 0, 0) } }
                let permissions = archive_entry_perm(entry) & 0o777
                fchmod(fd, permissions == 0 ? 0o644 : permissions | 0o600)
                setDate(fd, archive_entry_mtime(entry))
                complete = true
                if target.fileName.hasPrefix("._") { companions.append(target) }
            } catch let e as PosixError {
                if e.code == ENOSPC { throw e }
                issues.append(Issue(path: name, reason: .system(e.code)))
            } catch ArchiveError.unreadable {
                issues.append(Issue(path: name, reason: .damaged))
            }
        }
        for path in companions where (try? Sys.info(path.parentPath.appendingPath(String(path.fileName.dropFirst(2))))) != .some(nil) {
            // Removed only when it really is such a companion file (AppleDouble, 0x00051607).
            if let file = FileHandle(forReadingAtPath: path), let start = try? file.read(upToCount: 4), start == Data([0, 5, 22, 7]) { unlink(path) }
        }
        for link in links {
            // Only links that stay inside the extracted folder.
            var depth = link.depth, safe = !link.target.isEmpty && !link.target.hasPrefix("/")
            for part in link.target.split(separator: "/") {
                if part == ".." { depth -= 1 } else if part != "." { depth += 1 }
                if depth < 0 { safe = false }
            }
            if !safe { issues.append(Issue(path: link.link, reason: .unsafeName)) }
            else if symlink(link.target, link.link) != 0 { issues.append(Issue(path: link.link, reason: .system(errno))) }
        }
        for (target, date) in folderDates.reversed() {
            let fd = open(target, O_RDONLY)
            if fd >= 0 { setDate(fd, date); close(fd) }
        }
        return issues
    }

    private static func setDate(_ fd: Int32, _ seconds: Int) {
        guard seconds > 0 else { return }
        var times = [timeval(tv_sec: seconds, tv_usec: 0), timeval(tv_sec: seconds, tv_usec: 0)]
        futimes(fd, &times)
    }

    private static func attribute(_ name: String, of path: String) -> [UInt8]? {
        let size = getxattr(path, name, nil, 0, 0, 0)
        guard size > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        return getxattr(path, name, &bytes, size, 0, 0) == size ? bytes : nil
    }

    static func writeAll(_ fd: Int32, _ buffer: UnsafeRawPointer, _ count: Int) throws {
        var done = 0
        while done < count {
            let n = write(fd, buffer + done, count - done)
            if n < 0 {
                if errno == EINTR { continue }
                throw PosixError(code: errno)
            }
            done += n
        }
    }

    // MARK: Writing

    /// Packs files and folders. Reading and the final check each report half of the bytes. The archive appears under its name only once complete and checked;
    /// an existing file is never replaced.
    static func create(_ target: String, from sources: [String], format: ArchiveFormat, password: String? = nil,
                       token: CancelToken = CancelToken(),
                       progress: (Int64, String) -> Void = { _, _ in }) throws -> (count: Int, issues: [Issue]) {
        _ = prepareLocale
        if try Sys.info(target) != nil { throw PosixError(code: EEXIST) }
        let partial = target.parentPath.appendingPath(Planner.partialPrefix + UUID().uuidString.prefix(8).lowercased() + ".part")
        defer { unlink(partial) }
        let a = archive_write_new()
        var isOpen = true
        defer { if isOpen { _ = archive_write_free(a) } }
        func require(_ rc: Int32) throws { if rc < archiveWarn { throw ArchiveError.unreadable(text(a)) } }

        switch format {
        case .zip: try require(archive_write_set_format_zip(a))
        case .sevenZip: try require(archive_write_set_format_7zip(a))
        case .tarGz: try require(archive_write_set_format_pax_restricted(a)); try require(archive_write_add_filter_gzip(a))
        case .tarXz: try require(archive_write_set_format_pax_restricted(a)); try require(archive_write_add_filter_xz(a))
        }
        if let password, !password.isEmpty {
            guard format.allowsPassword else { throw ArchiveError.unreadable("password") }
            let rc = archive_write_set_options(a, "zip:encryption=aes256")
            guard rc == 0, archive_write_set_passphrase(a, password) == 0 else { throw ArchiveError.unreadable(text(a)) }
        }
        try require(archive_write_open_filename(a, partial))

        var count = 0, issues: [Issue] = []
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: 1 << 18, alignment: 16)
        defer { buffer.deallocate() }

        func add(_ path: String, _ name: String) throws {
            try token.check()
            let info: FileInfo
            do {
                guard let i = try Sys.info(path) else { throw PosixError(code: ENOENT) }
                info = i
            } catch let e as PosixError { issues.append(Issue(path: path, reason: .system(e.code))); return }
            guard info.kind != .other else { issues.append(Issue(path: path, reason: .specialFile)); return }

            var fd: Int32 = -1
            if info.kind == .file {
                fd = open(path, O_RDONLY | O_NOFOLLOW)
                // Opened before its header is written, so an unreadable file leaves no trace in the archive.
                if fd < 0 { issues.append(Issue(path: path, reason: .system(errno))); return }
            }
            defer { if fd >= 0 { close(fd) } }

            let entry = archive_entry_new()
            defer { archive_entry_free(entry) }
            // Composed characters: other systems show "ó" correctly only this way.
            let stored = name.precomposedStringWithCanonicalMapping + (info.kind == .directory ? "/" : "")
            // (The "utf8" variant of this function would decompose them again on a Mac.)
            archive_entry_set_pathname(entry, stored)
            archive_entry_set_mtime(entry, Int(info.modified), 0)
            let mode = (try? FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int) ?? 0o644
            archive_entry_set_perm(entry, mode_t(mode & 0o777))
            switch info.kind {
            case .directory: archive_entry_set_filetype(entry, UInt32(S_IFDIR))
            case .symlink:
                archive_entry_set_filetype(entry, UInt32(S_IFLNK))
                _ = archive_entry_update_symlink_utf8(entry, try FileManager.default.destinationOfSymbolicLink(atPath: path))
            default:
                archive_entry_set_filetype(entry, UInt32(S_IFREG))
                archive_entry_set_size(entry, info.size)
            }
            try require(archive_write_header(a, entry))
            if info.kind == .file {
                var left = info.size
                while left > 0 {
                    try token.check()
                    let n = Darwin.read(fd, buffer, Int(min(left, 1 << 18)))
                    // The size is already in the header, so a file that shrank or failed spoils the archive.
                    if n < 0 { throw PosixError(code: errno) }
                    if n == 0 { throw PosixError(code: EIO) }
                    if archive_write_data(a, buffer, n) < 0 { throw ArchiveError.unreadable(text(a)) }
                    left -= Int64(n)
                    progress(Int64(n) / 2, name)
                }
            }
            count += 1
            if info.kind == .directory {
                let names: [String]
                do { names = try Sys.list(path) } catch let e as PosixError {
                    issues.append(Issue(path: path, reason: .system(e.code)))
                    return
                }
                let all = Set(names)
                for child in names where !Planner.isIgnored(child, siblings: all) {
                    try add(path.appendingPath(child), name + "/" + child)
                }
            }
        }
        for source in sources { try add(source, source.fileName) }
        try require(archive_write_close(a))
        isOpen = false
        _ = archive_write_free(a)
        try Sys.flush(partial)
        _ = try test(partial, password: password, token: token) { progress($0 / 2, $1) }
        try Sys.renameExclusive(partial, target)
        return (count, issues)
    }
}
