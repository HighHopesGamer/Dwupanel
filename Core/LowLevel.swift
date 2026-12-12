import Darwin
import Foundation

/// Thin wrappers over the system calls the copy engine relies on.
/// Paths are passed as plain strings so that names reach the file system unchanged.
enum FileKind: Equatable, Sendable { case file, directory, symlink, other }

struct FileInfo: Equatable, Sendable {
    var kind: FileKind
    var size: Int64
    var modified: TimeInterval
    var device: Int32
    var inode: UInt64
    var flags: UInt32

    /// True when nothing that matters for the copy decision has changed.
    func looksUnchanged(since other: FileInfo) -> Bool {
        kind == other.kind && (kind == .directory || size == other.size) && abs(modified - other.modified) < 0.001
    }

    func isSameFile(as other: FileInfo) -> Bool { device == other.device && inode == other.inode }
}

struct PosixError: Error, Equatable { let code: Int32 }

/// Shared between the interface and a running operation. Asking it while paused waits until resumed.
final class CancelToken: @unchecked Sendable {
    private let state = NSCondition()
    private var cancelled = false
    private var paused = false

    var isCancelled: Bool {
        state.lock()
        defer { state.unlock() }
        while paused && !cancelled { state.wait() }
        return cancelled
    }
    func cancel() { state.withLock { cancelled = true; state.broadcast() } }
    func setPaused(_ value: Bool) { state.withLock { paused = value; state.broadcast() } }
    func check() throws { if isCancelled { throw CancellationError() } }
}

enum Sys {
    /// Returns nil only when the file certainly does not exist. Any other problem is thrown,
    /// so "could not check" is never mistaken for "is not there".
    static func info(_ path: String, followLinks: Bool = false) throws -> FileInfo? {
        var st = stat()
        let rc = followLinks ? stat(path, &st) : lstat(path, &st)
        if rc != 0 {
            if errno == ENOENT { return nil }
            throw PosixError(code: errno)
        }
        let kind: FileKind = switch st.st_mode & S_IFMT {
        case S_IFREG: .file
        case S_IFDIR: .directory
        case S_IFLNK: .symlink
        default: .other
        }
        return FileInfo(
            kind: kind, size: Int64(st.st_size),
            modified: TimeInterval(st.st_mtimespec.tv_sec) + TimeInterval(st.st_mtimespec.tv_nsec) / 1e9,
            device: st.st_dev, inode: st.st_ino, flags: st.st_flags)
    }

    static func list(_ path: String) throws -> [String] {
        guard let dir = opendir(path) else { throw PosixError(code: errno) }
        defer { closedir(dir) }
        var names: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(dir) else {
                if errno != 0 { throw PosixError(code: errno) }
                break
            }
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) { String(cString: $0) }
            }
            if name != "." && name != ".." { names.append(name) }
        }
        return names.sorted()
    }

    static func makeDirectory(_ path: String) throws {
        if mkdir(path, 0o777) != 0 { throw PosixError(code: errno) }
    }

    /// Renames without ever overwriting an existing item.
    static func renameExclusive(_ from: String, _ to: String) throws {
        if renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 { return }
        let code = errno
        guard code == ENOTSUP || code == EINVAL || code == ENOSYS else { throw PosixError(code: code) }
        // exFAT, FAT and some network volumes: no atomic variant, so check first.
        if try info(to) != nil { throw PosixError(code: EEXIST) }
        if rename(from, to) != 0 { throw PosixError(code: errno) }
    }

    /// Atomically swaps two items. Returns false when the volume cannot do it.
    static func swap(_ a: String, _ b: String) throws -> Bool {
        if renamex_np(a, b, UInt32(RENAME_SWAP)) == 0 { return true }
        let code = errno
        if code == ENOTSUP || code == EINVAL || code == ENOSYS { return false }
        throw PosixError(code: code)
    }

    static func replace(_ from: String, _ to: String) throws {
        if rename(from, to) != 0 { throw PosixError(code: errno) }
    }

    static func flush(_ path: String) throws {
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { return } // unreadable permissions were copied; data is already written
        defer { close(fd) }
        if fsync(fd) != 0 && errno != ENOTSUP && errno != EINVAL { throw PosixError(code: errno) }
    }

    static let lockFlags = UInt32(UF_IMMUTABLE | UF_APPEND)

    private final class CopyContext {
        let token: CancelToken
        let progress: (Int64) -> Void
        var reported: Int64 = 0
        init(token: CancelToken, progress: @escaping (Int64) -> Void) {
            self.token = token
            self.progress = progress
        }
    }

    /// Copies data, dates, permissions, tags and other metadata to a path that must not exist yet.
    /// `progress` receives the number of newly written bytes.
    static func copy(_ from: String, _ to: String, recursive: Bool, token: CancelToken,
                     progress: @escaping (Int64) -> Void) throws {
        let state = copyfile_state_alloc()
        defer { copyfile_state_free(state) }
        let context = CopyContext(token: token, progress: progress)
        let callback: copyfile_callback_t = { what, stage, state, _, _, ctx in
            guard let ctx else { return COPYFILE_CONTINUE }
            let context = Unmanaged<CopyContext>.fromOpaque(ctx).takeUnretainedValue()
            if context.token.isCancelled { return COPYFILE_QUIT }
            if stage == COPYFILE_ERR { return COPYFILE_QUIT }
            if what == COPYFILE_COPY_DATA, stage == COPYFILE_PROGRESS {
                var copied: off_t = 0
                copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied)
                let delta = copied >= context.reported ? copied - context.reported : copied
                context.reported = copied
                context.progress(Int64(delta))
            } else if what == COPYFILE_RECURSE_FILE, stage == COPYFILE_START {
                context.reported = 0
            }
            return COPYFILE_CONTINUE
        }
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self))
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(context).toOpaque())

        var flags = UInt32(COPYFILE_CLONE)
        if recursive { flags |= UInt32(COPYFILE_RECURSIVE) }
        errno = 0
        var rc = copyfile(from, to, state, copyfile_flags_t(flags))
        var code = errno
        if rc != 0, !recursive, !token.isCancelled, [ENOTSUP, EPERM, EACCES, EINVAL, ENOATTR].contains(code),
           try info(from)?.kind == .file, access(from, R_OK) == 0 {
            // Some network drives refuse permissions or extended attributes. The content and its date still matter most.
            unlink(to)
            context.reported = 0
            errno = 0
            rc = copyfile(from, to, state, copyfile_flags_t(UInt32(COPYFILE_DATA) | UInt32(COPYFILE_EXCL) | UInt32(COPYFILE_NOFOLLOW)))
            code = errno
            var st = stat()
            if rc == 0, lstat(from, &st) == 0 {
                let times = [timeval(tv_sec: st.st_atimespec.tv_sec, tv_usec: 0),
                             timeval(tv_sec: st.st_mtimespec.tv_sec, tv_usec: Int32(st.st_mtimespec.tv_nsec / 1000))]
                if lutimes(to, times) != 0 { rc = -1; code = errno }
            }
        }
        withExtendedLifetime(context) {}
        if token.isCancelled { throw CancellationError() }
        if rc != 0 { throw PosixError(code: code == 0 ? EIO : code) }
    }

    /// Gives a newly created folder the dates, permissions and tags of the original.
    static func copyDirectoryMetadata(_ from: String, _ to: String) {
        _ = copyfile(from, to, nil, copyfile_flags_t(UInt32(COPYFILE_METADATA) | UInt32(COPYFILE_NOFOLLOW)))
    }

    /// Byte-for-byte comparison of files, links or whole folder trees.
    static func contentsEqual(_ a: String, _ b: String, token: CancelToken) throws -> Bool {
        guard let ia = try info(a), let ib = try info(b), ia.kind == ib.kind else { return false }
        switch ia.kind {
        case .directory:
            let skip: (String) -> Bool = { $0 == ".DS_Store" || $0.hasPrefix("._") }
            let na = try list(a).filter { !skip($0) }, nb = try list(b).filter { !skip($0) }
            guard na == nb else { return false }
            for name in na where try !contentsEqual(a.appendingPath(name), b.appendingPath(name), token: token) {
                return false
            }
            return true
        case .symlink:
            return try FileManager.default.destinationOfSymbolicLink(atPath: a)
                == FileManager.default.destinationOfSymbolicLink(atPath: b)
        case .other:
            return false
        case .file:
            guard ia.size == ib.size else { return false }
            let fa = open(a, O_RDONLY)
            guard fa >= 0 else { throw PosixError(code: errno) }
            defer { close(fa) }
            let fb = open(b, O_RDONLY)
            guard fb >= 0 else { throw PosixError(code: errno) }
            defer { close(fb) }
            _ = fcntl(fa, F_NOCACHE, 1)
            _ = fcntl(fb, F_NOCACHE, 1)
            let size = 1 << 20
            let ba = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16384)
            let bb = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16384)
            defer { ba.deallocate(); bb.deallocate() }
            while true {
                try token.check()
                let ra = try readFull(fa, ba, size), rb = try readFull(fb, bb, size)
                if ra != rb || memcmp(ba, bb, ra) != 0 { return false }
                if ra == 0 { return true }
            }
        }
    }

    private static func readFull(_ fd: Int32, _ buffer: UnsafeMutableRawPointer, _ size: Int) throws -> Int {
        var total = 0
        while total < size {
            let n = read(fd, buffer + total, size - total)
            if n < 0 {
                if errno == EINTR { continue }
                throw PosixError(code: errno)
            }
            if n == 0 { break }
            total += n
        }
        return total
    }

    static func realPath(_ path: String) -> String? {
        guard let p = realpath(path, nil) else { return nil }
        defer { free(p) }
        return String(cString: p)
    }

    static func freeBytes(at path: String) -> Int64? {
        var fs = statfs()
        guard statfs(path, &fs) == 0 else { return nil }
        let plain = Int64(fs.f_bavail) * Int64(fs.f_bsize)
        let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return max(plain, values?.volumeAvailableCapacityForImportantUsage ?? 0)
    }

    static func supportsCloning(_ path: String) -> Bool {
        (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeSupportsFileCloningKey]))?.volumeSupportsFileCloning ?? false
    }

    /// Local drives always have a Trash, although its folder appears only with the first deleted item.
    /// Network drives have one only if it can already be found.
    static func hasTrash(for path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        if let v = try? url.resourceValues(forKeys: [.volumeIsLocalKey, .volumeIsReadOnlyKey]),
           v.volumeIsLocal == true, v.volumeIsReadOnly != true { return true }
        return (try? FileManager.default.url(for: .trashDirectory, in: .userDomainMask,
                                             appropriateFor: url, create: false)) != nil
    }
}

extension String {
    func appendingPath(_ name: String) -> String { hasSuffix("/") ? self + name : self + "/" + name }
    var parentPath: String { (self as NSString).deletingLastPathComponent }
    var fileName: String { (self as NSString).lastPathComponent }
}
