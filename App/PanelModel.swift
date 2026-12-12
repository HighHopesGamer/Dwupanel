import AppKit
import Observation

struct FileEntry: Equatable, Identifiable, Sendable {
    /// Full path; inside an archive: the path within it.
    let path: String
    /// Shown text: the name or, in flat lists, the path relative to the folder.
    let name: String
    var isFolder = false
    var isParent = false
    var isHidden = false
    /// -1: a folder whose size has not been counted.
    var size: Int64 = 0
    var modified = Date.distantPast
    var id: String { path }
    var fileExtension: String { isFolder ? "" : (name as NSString).pathExtension }
}

enum SortKey: String, Sendable { case name, ext, size, date }

/// What a panel shows.
enum Place: Equatable, Sendable {
    case folder(String)
    case archive(file: String, inner: String)
    case flat(String)                                // all files below a folder
    case results(title: String, root: String, paths: [String])

    /// The folder on disk this place belongs to.
    var folder: String {
        switch self {
        case .folder(let p), .flat(let p): p
        case .archive(let file, _): file.parentPath
        case .results(_, let root, _): root
        }
    }
}

struct PanelTab: Identifiable, Equatable {
    let id = UUID()
    var place: Place
}

@MainActor @Observable
final class PanelModel: Identifiable {
    enum Side: String { case left, right }
    let side: Side
    nonisolated var id: ObjectIdentifier { ObjectIdentifier(self) }

    private(set) var place: Place
    private(set) var entries: [FileEntry] = []
    /// Grows with every change of the list so that the table knows when to refresh.
    private(set) var revision = 0
    private(set) var freeBytes: Int64?
    private(set) var error: String?
    private(set) var isLoading = false
    var note: String?

    /// The row with the cursor. Commands use it when nothing is marked.
    var cursor: String? { didSet { if cursor != oldValue { onCursorChange?() } } }
    /// Rows marked with the space bar; they stay marked while the cursor moves.
    var marks: Set<String> = [] { didSet { if marks != oldValue { note = nil; markRevision += 1 } } }
    private(set) var markRevision = 0
    private var lastMarks: Set<String> = []

    var sortKey: SortKey = .name { didSet { rebuild() } }
    var ascending = true { didSet { rebuild() } }
    var showHidden = false { didSet { if showHidden != oldValue { reload() } } }
    var filter = "" { didSet { if filter != oldValue { rebuild() } } }
    var isFiltering = false { didSet { if !isFiltering { filter = "" } } }

    var tabs: [PanelTab]
    var activeTab: UUID

    @ObservationIgnored weak var table: FileTableView?
    @ObservationIgnored var onCursorChange: (() -> Void)?
    @ObservationIgnored var archivePassword: String?
    @ObservationIgnored private var all: [FileEntry] = []
    @ObservationIgnored private var sizes: [String: Int64] = [:]
    @ObservationIgnored private var archiveCache: (file: String, stamp: FileInfo, entries: [ArchiveEntry])?
    @ObservationIgnored private var pendingCursor: String?
    @ObservationIgnored private var back: [Place] = []
    @ObservationIgnored private var forward: [Place] = []
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var loading = CancelToken()
    @ObservationIgnored private var watcher: DispatchSourceFileSystemObject?
    @ObservationIgnored private var pendingRefresh: Task<Void, Never>?

    init(side: Side, showHidden: Bool) {
        self.side = side
        self.showHidden = showHidden
        let defaults = UserDefaults.standard
        let saved = defaults.string(forKey: side.rawValue + "Path")
        // A network drive may be gone or slow; only local paths are checked before the window appears.
        let start = saved.flatMap { $0.hasPrefix("/Volumes/") || Self.isFolder($0) ? $0 : nil } ?? NSHomeDirectory()
        let stored = defaults.stringArray(forKey: side.rawValue + "Tabs") ?? []
        var tabs = stored.map { PanelTab(place: .folder($0)) }
        if !tabs.contains(where: { $0.place == .folder(start) }) { tabs.insert(PanelTab(place: .folder(start)), at: 0) }
        self.tabs = tabs
        activeTab = tabs.first { $0.place == .folder(start) }!.id
        place = .folder(start)
        reload()
        watch()
    }

    var path: String { place.folder }
    var isArchive: Bool { if case .archive = place { true } else { false } }
    var isPlainFolder: Bool { if case .folder = place { true } else { false } }

    /// Marked rows or, when nothing is marked, the row with the cursor.
    var selectedEntries: [FileEntry] {
        marks.isEmpty ? entries.filter { $0.path == cursor && !$0.isParent } : entries.filter { marks.contains($0.path) }
    }
    var cursorEntry: FileEntry? { entries.first { $0.path == cursor } }

    static func isFolder(_ path: String) -> Bool { (try? Sys.info(path, followLinks: true))??.kind == .directory }

    // MARK: Marking

    func toggleMark(_ path: String) {
        guard let entry = entries.first(where: { $0.path == path }), !entry.isParent else { return }
        if marks.remove(path) == nil { marks.insert(path) }
    }

    func markAll() { marks = Set(entries.lazy.filter { !$0.isParent }.map(\.path)) }
    func unmarkAll() { marks = [] }
    func invertMarks() { marks = Set(entries.lazy.filter { !$0.isParent }.map(\.path)).subtracting(marks) }
    func restoreMarks() { marks = lastMarks.intersection(entries.map(\.path)) }

    func mark(_ mask: Mask, add: Bool, folders: Bool) {
        let hits = entries.filter { !$0.isParent && (folders || !$0.isFolder) && mask.matches($0.name.fileName) }.map(\.path)
        if add { marks.formUnion(hits) } else { marks.subtract(hits) }
    }

    /// Called when an operation starts, so that the marks can be brought back later.
    func finishMarks() {
        if !marks.isEmpty { lastMarks = marks }
        marks = []
    }

    // MARK: Navigation

    func go(to newPath: String, select: String? = nil) {
        show(.folder(newPath.count > 1 && newPath.hasSuffix("/") ? String(newPath.dropLast()) : newPath), select: select)
    }

    func show(_ new: Place, select: String? = nil, record: Bool = true) {
        pendingCursor = select
        if new != place {
            if record {
                back.append(place)
                if back.count > 100 { back.removeFirst() }
                forward = []
            }
            if case .archive(let file, _) = new, case .archive(file, _) = place {} else { archivePassword = nil }
            place = new
            all = []
            entries = []
            revision += 1
            marks = []
            isFiltering = false
            cursor = nil
            if let i = tabs.firstIndex(where: { $0.id == activeTab }) { tabs[i].place = new }
            save()
            watch()
        }
        reload()
    }

    private func save() {
        UserDefaults.standard.set(path, forKey: side.rawValue + "Path")
        UserDefaults.standard.set(tabs.map(\.place.folder), forKey: side.rawValue + "Tabs")
    }

    func goUp() {
        switch place {
        case .folder(let p): if p != "/" { go(to: p.parentPath, select: p) }
        case .archive(let file, let inner):
            if inner.isEmpty { go(to: file.parentPath, select: file) }
            else { show(.archive(file: file, inner: inner.parentPath), select: inner) }
        case .flat(let p): go(to: p)
        case .results(_, let root, _): go(to: root)
        }
    }

    func goBack() {
        guard let last = back.popLast() else { return }
        forward.append(place)
        let from = path
        show(last, select: from, record: false)
    }

    func goForward() {
        guard let next = forward.popLast() else { return }
        back.append(place)
        show(next, record: false)
    }

    // MARK: Tabs

    func newTab() {
        let tab = PanelTab(place: .folder(path))
        tabs.insert(tab, at: (tabs.firstIndex { $0.id == activeTab } ?? tabs.count - 1) + 1)
        select(tab: tab.id)
    }

    func select(tab id: UUID) {
        guard let tab = tabs.first(where: { $0.id == id }) else { return }
        activeTab = id
        show(tab.place, record: false)
        save()
    }

    func nextTab() {
        guard tabs.count > 1, let i = tabs.firstIndex(where: { $0.id == activeTab }) else { return }
        select(tab: tabs[(i + 1) % tabs.count].id)
    }

    func close(tab id: UUID) {
        guard tabs.count > 1, let i = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs.remove(at: i)
        if id == activeTab { select(tab: tabs[min(i, tabs.count - 1)].id) } else { save() }
    }

    // MARK: Loading

    func reload(select: String? = nil) {
        if let select { pendingCursor = select }
        generation += 1
        loading.cancel()
        let token = CancelToken(), current = generation, place = place, hidden = showHidden
        loading = token
        isLoading = all.isEmpty
        let cache = archiveCache, password = archivePassword
        Task.detached(priority: .userInitiated) {
            let result = Result { try Self.read(place, hidden: hidden, cache: cache, password: password, token: token) }
            let free = Sys.freeBytes(at: place.folder)
            await MainActor.run {
                guard self.generation == current else { return }
                self.isLoading = false
                self.freeBytes = free
                switch result {
                case .success(let (list, newCache)):
                    if let newCache { self.archiveCache = newCache }
                    self.error = nil
                    self.all = list
                    self.rebuild()
                case .failure(let failure): self.handle(failure)
                }
            }
        }
    }

    private func handle(_ failure: Error) {
        let loc = Localizer.shared
        switch failure {
        case is CancellationError: return
        case let e as PosixError:
            // The folder disappeared (deleted, drive removed): go to the nearest one that still exists.
            if e.code == ENOENT, case .folder(let p) = place, p != "/" {
                let up = p.parentPath
                go(to: up == "/Volumes" ? NSHomeDirectory() : up)
                return
            }
            error = loc.text(.system(e.code))
        case ArchiveError.unreadable(let text): error = loc("archive.unreadable", text)
        case ArchiveError.passwordNeeded: error = loc("archive.password")
        default: error = failure.localizedDescription
        }
        all = []
        rebuild()
    }

    private func rebuild() {
        var list = all
        for i in list.indices where list[i].size < 0 { if let s = sizes[list[i].path] { list[i].size = s } }
        if !filter.isEmpty {
            let mask = Mask(filter)
            list = list.filter { mask.matches($0.name) }
        }
        var rows = Self.sort(list, by: sortKey, ascending: ascending)
        if place != .folder("/") {
            rows.insert(FileEntry(path: "..", name: "..", isFolder: true, isParent: true), at: 0)
        }
        let known = Set(rows.map(\.path))
        let oldIndex = entries.firstIndex { $0.path == cursor }
        entries = rows
        if !marks.isSubset(of: known) { marks.formIntersection(known) }
        if let pendingCursor, known.contains(pendingCursor) { cursor = pendingCursor; self.pendingCursor = nil }
        else if cursor == nil || !known.contains(cursor!) {
            // After deleting, the cursor stays at the same height in the list.
            cursor = rows.isEmpty ? nil : rows[min(oldIndex ?? 0, rows.count - 1)].path
        }
        revision += 1
    }

    /// Counts the size of folders in the background and shows it in the list.
    func countSizes(_ paths: [String]) {
        guard !isArchive else { return }
        let token = loading, folder = place
        for path in paths where sizes[path] == nil {
            Task.detached(priority: .utility) {
                guard let total = try? FolderSize.measure(path, token: token) else { return }
                await MainActor.run {
                    self.sizes[path] = total.bytes
                    if self.place == folder { self.rebuild() }
                }
            }
        }
    }

    func forgetSizes() { sizes = [:] }

    private typealias ArchiveCache = (file: String, stamp: FileInfo, entries: [ArchiveEntry])

    nonisolated private static func read(_ place: Place, hidden: Bool, cache: (file: String, stamp: FileInfo, entries: [ArchiveEntry])?,
                                         password: String?, token: CancelToken) throws
        -> ([FileEntry], (file: String, stamp: FileInfo, entries: [ArchiveEntry])?) {
        switch place {
        case .folder(let path):
            return (try Sys.list(path).compactMap { entry(path.appendingPath($0), name: $0, hidden: hidden) }, nil)
        case .flat(let root):
            var found: [FileEntry] = []
            func visit(_ folder: String, _ prefix: String) throws {
                for name in (try? Sys.list(folder)) ?? [] {
                    try token.check()
                    guard found.count < 50_000, let e = entry(folder.appendingPath(name), name: prefix + name, hidden: hidden) else { continue }
                    if e.isFolder, (try? Sys.info(e.path))??.kind == .directory { try visit(e.path, prefix + name + "/") } else { found.append(e) }
                }
            }
            try visit(root, "")
            return (found, nil)
        case .results(_, let root, let paths):
            let prefix = root == "/" ? "/" : root + "/"
            return (paths.compactMap { entry($0, name: $0.hasPrefix(prefix) ? String($0.dropFirst(prefix.count)) : $0, hidden: true) }, nil)
        case .archive(let file, let inner):
            guard let stamp = try Sys.info(file) else { throw PosixError(code: ENOENT) }
            let list = if let cache, cache.file == file, cache.stamp == stamp { cache.entries } else { try Archive.list(file, password: password, token: token) }
            let rows = list.filter { $0.path.parentPath == inner }.map {
                FileEntry(path: $0.path, name: $0.path.fileName, isFolder: $0.isFolder, size: $0.isFolder ? -1 : $0.size, modified: $0.modified)
            }
            return (rows, (file, stamp, list))
        }
    }

    nonisolated private static func entry(_ full: String, name: String, hidden: Bool) -> FileEntry? {
        guard let info = try? Sys.info(full) else { return nil }
        let isHidden = full.fileName.hasPrefix(".") || info.flags & UInt32(UF_HIDDEN) != 0
        if isHidden && !hidden { return nil }
        var folder = info.kind == .directory
        if info.kind == .symlink { folder = isFolderDetached(full) }
        // Only names with an extension can be packages; asking for every folder would be slow on network drives.
        if folder, full.fileName.contains("."),
           (try? URL(fileURLWithPath: full).resourceValues(forKeys: [.isPackageKey]))?.isPackage == true { folder = false }
        return FileEntry(path: full, name: name, isFolder: folder, isHidden: isHidden,
                         size: info.kind == .directory ? -1 : info.size, modified: Date(timeIntervalSince1970: info.modified))
    }

    nonisolated private static func isFolderDetached(_ path: String) -> Bool { (try? Sys.info(path, followLinks: true))??.kind == .directory }

    nonisolated static func sort(_ list: [FileEntry], by key: SortKey, ascending: Bool) -> [FileEntry] {
        list.sorted { a, b in
            if a.isFolder != b.isFolder { return a.isFolder }
            let order: ComparisonResult = switch key {
            case .name: .orderedSame
            case .ext: a.fileExtension.localizedStandardCompare(b.fileExtension)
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
        guard case .folder(let path) = place else { return }
        Task.detached {
            // Opening a folder on a sleeping network drive can take seconds.
            let fd = Darwin.open(path, O_EVTONLY)
            guard fd >= 0 else { return }
            await MainActor.run {
                guard self.place == .folder(path), self.watcher == nil else { Darwin.close(fd); return }
                let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .delete, .rename], queue: .main)
                source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.scheduleRefresh() } }
                source.setCancelHandler { Darwin.close(fd) }
                source.resume()
                self.watcher = source
            }
        }
    }

    /// Lets a drive be ejected.
    func leave(volume: String) {
        for i in tabs.indices where tabs[i].place.folder == volume || tabs[i].place.folder.hasPrefix(volume + "/") {
            if tabs[i].id == activeTab { go(to: NSHomeDirectory()) } else { tabs[i].place = .folder(NSHomeDirectory()) }
        }
    }

    private func scheduleRefresh() {
        guard pendingRefresh == nil else { return }
        pendingRefresh = Task {
            try? await Task.sleep(for: .milliseconds(400))
            pendingRefresh = nil
            reload()
        }
    }
}
