import AppKit
import Observation

struct FileEntry: Equatable, Identifiable, Sendable {
    let path: String
    let name: String
    var isFolder = false
    var isParent = false
    var isHidden = false
    var size: Int64 = 0
    var modified = Date.distantPast
    var id: String { path }
}

enum SortKey: String, Sendable { case name, size, date }

@MainActor @Observable
final class PanelModel: Identifiable {
    enum Side: String { case left, right }
    let side: Side
    nonisolated var id: ObjectIdentifier { ObjectIdentifier(self) }

    private(set) var path: String
    private(set) var entries: [FileEntry] = []
    /// Grows with every reload so that the table knows when to refresh.
    private(set) var revision = 0
    private(set) var freeBytes: Int64?
    private(set) var error: String?
    var note: String?
    var selection: Set<String> = [] { didSet { if selection != oldValue { note = nil } } }
    var sortKey: SortKey = .name { didSet { resort() } }
    var ascending = true { didSet { resort() } }
    var showHidden = false { didSet { if showHidden != oldValue { reload() } } }

    private(set) var back: [String] = []
    private(set) var forward: [String] = []

    @ObservationIgnored weak var table: FileTableView?
    /// Row to place the cursor on after the next load.
    @ObservationIgnored private(set) var cursorPath: String?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var watcher: DispatchSourceFileSystemObject?
    @ObservationIgnored private var pendingRefresh: Task<Void, Never>?

    init(side: Side, showHidden: Bool) {
        self.side = side
        self.showHidden = showHidden
        let home = NSHomeDirectory()
        let saved = UserDefaults.standard.string(forKey: side.rawValue + "Path")
        path = saved.flatMap { Self.isFolder($0) ? $0 : nil } ?? home
        reload()
        watch()
    }

    var selectedEntries: [FileEntry] { entries.filter { selection.contains($0.path) && !$0.isParent } }

    static func isFolder(_ path: String) -> Bool {
        (try? Sys.info(path, followLinks: true))??.kind == .directory
    }

    // MARK: Navigation

    func go(to newPath: String, select: String? = nil, record: Bool = true) {
        let target = newPath.count > 1 && newPath.hasSuffix("/") ? String(newPath.dropLast()) : newPath
        cursorPath = select
        if target != path {
            if record { back.append(path); forward = [] }
            path = target
            entries = []
            selection = []
            UserDefaults.standard.set(target, forKey: side.rawValue + "Path")
            watch()
        }
        reload()
    }

    func goUp() {
        guard path != "/" else { return }
        // The top of an external drive leads back to the list of drives.
        go(to: path.parentPath, select: path)
    }

    func goBack() {
        guard let last = back.popLast() else { return }
        forward.append(path)
        go(to: last, select: path, record: false)
    }

    func goForward() {
        guard let next = forward.popLast() else { return }
        back.append(path)
        go(to: next, record: false)
    }

    func open(_ entry: FileEntry) {
        if entry.isParent { goUp() }
        else if entry.isFolder { go(to: entry.path) }
        else { NSWorkspace.shared.open(URL(fileURLWithPath: entry.path)) }
    }

    // MARK: Loading

    func reload(select: String? = nil) {
        if let select { cursorPath = select }
        generation += 1
        let current = generation, path = path, hidden = showHidden, key = sortKey, up = ascending
        Task.detached(priority: .userInitiated) {
            let result = Result { try Self.read(path, hidden: hidden) }
            let free = Sys.freeBytes(at: path)
            let sorted = (try? result.get()).map { Self.sort($0, by: key, ascending: up) }
            await MainActor.run {
                guard self.generation == current else { return }
                self.freeBytes = free
                if let sorted {
                    self.error = nil
                    self.apply(sorted)
                } else {
                    let code = ({ if case .failure(let e as PosixError) = result { e.code } else { EIO } })()
                    if code == ENOENT, path != "/" { self.go(to: path.parentPath, record: false); return }
                    self.error = Localizer.shared.text(.system(code))
                    self.apply([])
                }
            }
        }
    }

    private func apply(_ list: [FileEntry]) {
        var rows = list
        if path != "/" { rows.insert(FileEntry(path: path + "/..", name: "..", isFolder: true, isParent: true), at: 0) }
        let known = Set(rows.map(\.path))
        var chosen = selection.intersection(known)
        if let cursorPath, known.contains(cursorPath) { chosen = [cursorPath] }
        if chosen.isEmpty, let first = rows.first { chosen = [first.path] }
        cursorPath = nil
        entries = rows
        if chosen != selection { selection = chosen }
        revision += 1
    }

    private func resort() {
        let head = entries.filter(\.isParent)
        entries = head + Self.sort(entries.filter { !$0.isParent }, by: sortKey, ascending: ascending)
        revision += 1
    }

    nonisolated private static func read(_ path: String, hidden: Bool) throws -> [FileEntry] {
        let names = try Sys.list(path)
        let keys: Set<URLResourceKey> = [.isPackageKey, .isHiddenKey]
        return names.compactMap { name in
            let full = path.appendingPath(name)
            guard let info = try? Sys.info(full) else { return nil }
            let values = try? URL(fileURLWithPath: full).resourceValues(forKeys: keys)
            let isHidden = name.hasPrefix(".") || values?.isHidden == true
            if isHidden && !hidden { return nil }
            var folder = info.kind == .directory
            if info.kind == .symlink { folder = (try? Sys.info(full, followLinks: true))??.kind == .directory }
            if folder, values?.isPackage == true { folder = false }
            return FileEntry(path: full, name: name, isFolder: folder, isHidden: isHidden,
                             size: info.kind == .directory ? -1 : info.size,
                             modified: Date(timeIntervalSince1970: info.modified))
        }
    }

    nonisolated static func sort(_ list: [FileEntry], by key: SortKey, ascending: Bool) -> [FileEntry] {
        list.sorted { a, b in
            if a.isFolder != b.isFolder { return a.isFolder }
            let order: ComparisonResult = switch key {
            case .name: .orderedSame
            case .size: a.size == b.size ? .orderedSame : a.size < b.size ? .orderedAscending : .orderedDescending
            case .date: a.modified.compare(b.modified)
            }
            if order == .orderedSame {
                let names = a.name.localizedStandardCompare(b.name)
                return key == .name && !ascending ? names == .orderedDescending : names == .orderedAscending
            }
            return ascending ? order == .orderedAscending : order == .orderedDescending
        }
    }

    // MARK: Watching for changes made elsewhere

    private func watch() {
        watcher?.cancel()
        watcher = nil
        let fd = Darwin.open(path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .delete, .rename], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.scheduleRefresh() }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
    }

    private func scheduleRefresh() {
        guard pendingRefresh == nil else { return }
        pendingRefresh = Task {
            try? await Task.sleep(for: .milliseconds(300))
            pendingRefresh = nil
            reload()
        }
    }
}
