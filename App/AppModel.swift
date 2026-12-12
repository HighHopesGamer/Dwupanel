import AppKit
import Observation
import UniformTypeIdentifiers

enum Command: Int, CaseIterable, Identifiable {
    case help = 1, rename, view, edit, copy, move, newFolder, delete, compare, search, hidden, refresh
    var id: Int { rawValue }
    var titleKey: String { "cmd.\(self)" }
    var symbol: String {
        switch self {
        case .help: "questionmark.circle"
        case .rename: "character.cursor.ibeam"
        case .view: "eye"
        case .edit: "pencil"
        case .copy: "doc.on.doc"
        case .move: "arrow.right.doc.on.clipboard"
        case .newFolder: "folder.badge.plus"
        case .delete: "trash"
        case .compare: "arrow.left.arrow.right"
        case .search: "magnifyingglass"
        case .hidden: "eye.slash"
        case .refresh: "arrow.clockwise"
        }
    }
}

enum Appearance: String, CaseIterable {
    case automatic, light, dark
    var nsAppearance: NSAppearance? {
        switch self {
        case .automatic: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

struct Prompt: Equatable {
    enum Purpose: Equatable {
        case rename(FileEntry), newFolder, newFile, goTo, duplicate(FileEntry), symlink(FileEntry)
        case mark(add: Bool)
        case password(wrong: Bool)
    }
    let purpose: Purpose
    var initial: String
    var key: String {
        switch purpose {
        case .rename: "cmd.rename"
        case .newFolder: "cmd.newFolder"
        case .newFile: "act.newFile"
        case .goTo: "nav.goto"
        case .duplicate: "act.duplicate"
        case .symlink: "act.symlink"
        case .mark(let add): add ? "act.markMask" : "act.unmarkMask"
        case .password(let wrong): wrong ? "archive.wrongPassword" : "archive.password"
        }
    }
}

struct Deletion: Equatable {
    let entries: [FileEntry]
    let permanent: Bool
}

enum Sheet: Identifiable {
    case help, search(root: String), connect
    case prompt(Prompt), delete(Deletion), transfer(TransferModel), work(Work)
    case pack([String]), split(String), checksums([String])
    case multiRename([FileEntry]), properties([FileEntry]), sync(left: String, right: String)
    case comparison(String, String), hex(String)
    case message(title: String, issues: [Issue])
    var id: String {
        switch self {
        case .help: "help"
        case .search: "search"
        case .connect: "connect"
        case .prompt(let prompt): "prompt-\(prompt.key)-\(prompt.initial)"
        case .delete: "delete"
        case .transfer(let model): "transfer-\(ObjectIdentifier(model))"
        case .work(let work): "work-\(ObjectIdentifier(work))"
        case .pack: "pack"
        case .split: "split"
        case .checksums: "checksums"
        case .multiRename: "multiRename"
        case .properties: "properties"
        case .sync: "sync"
        case .comparison: "comparison"
        case .hex: "hex"
        case .message: "message"
        }
    }
}

@MainActor @Observable
final class AppModel {
    static let shared = AppModel()

    let left: PanelModel
    let right: PanelModel
    var activeSide: PanelModel.Side = .left
    var sheet: Sheet?
    var isComparing = false
    /// Operations sent to the background.
    private(set) var jobs: [any Job] = []
    /// The inactive panel shows a preview of the file under the cursor.
    var isQuickView = false
    var showsThumbnails = UserDefaults.standard.bool(forKey: "thumbnails") {
        didSet { UserDefaults.standard.set(showsThumbnails, forKey: "thumbnails") }
    }
    var spaceMovesDown = UserDefaults.standard.bool(forKey: "spaceMovesDown") {
        didSet { UserDefaults.standard.set(spaceMovesDown, forKey: "spaceMovesDown") }
    }
    var favorites = UserDefaults.standard.stringArray(forKey: "favorites") ?? [] {
        didSet { UserDefaults.standard.set(favorites, forKey: "favorites") }
    }
    @ObservationIgnored weak var window: NSWindow?
    @ObservationIgnored private var passwordRetry: ((String) -> Void)?

    var showHidden: Bool {
        didSet {
            UserDefaults.standard.set(showHidden, forKey: "showHidden")
            left.showHidden = showHidden
            right.showHidden = showHidden
        }
    }
    var appearance: Appearance {
        didSet {
            UserDefaults.standard.set(appearance.rawValue, forKey: "appearance")
            NSApp.appearance = appearance.nsAppearance
        }
    }

    var active: PanelModel { activeSide == .left ? left : right }
    var other: PanelModel { activeSide == .left ? right : left }
    private var loc: Localizer { .shared }

    private init() {
        let hidden = UserDefaults.standard.bool(forKey: "showHidden")
        showHidden = hidden
        appearance = UserDefaults.standard.string(forKey: "appearance").flatMap(Appearance.init) ?? .automatic
        left = PanelModel(side: .left, showHidden: hidden)
        right = PanelModel(side: .right, showHidden: hidden)
    }

    func focus(_ side: PanelModel.Side) {
        activeSide = side
        if let table = active.table { table.window?.makeFirstResponder(table) }
    }

    func closeSheet() {
        sheet = nil
        Task { focus(activeSide) }
    }

    func panel(_ side: PanelModel.Side) -> PanelModel { side == .left ? left : right }

    func refreshBoth() {
        left.reload()
        right.reload()
    }

    /// The folder on disk where copied items should land; nil while the other panel shows an archive.
    private var target: String? { other.isArchive ? nil : other.path }

    // MARK: F1–F12

    func isEnabled(_ command: Command) -> Bool {
        let panel = active, hasItems = !panel.selectedEntries.isEmpty, isArchive = panel.isArchive
        return switch command {
        case .copy: hasItems
        case .view: panel.cursorEntry?.isParent == false
        case .move, .delete: hasItems && !isArchive
        case .rename: hasItems && !isArchive
        case .edit: !isArchive && panel.selectedEntries.contains { !$0.isFolder }
        case .newFolder: !isArchive
        case .compare: left.isPlainFolder && right.isPlainFolder && left.path != right.path && !isComparing
        case .search: !isArchive
        default: true
        }
    }

    func perform(_ command: Command, shift: Bool = false) {
        guard sheet == nil else { return }
        guard isEnabled(command) else { NSSound.beep(); return }
        let selected = active.selectedEntries
        switch command {
        case .help: sheet = .help
        case .rename:
            if selected.count == 1 { sheet = .prompt(Prompt(purpose: .rename(selected[0]), initial: selected[0].path.fileName)) }
            else { sheet = .multiRename(selected) }
        case .view: active.table?.togglePreview()
        case .edit: edit(selected.filter { !$0.isFolder }.map(\.path))
        case .copy, .move:
            guard let target else { sheet = .message(title: loc("archive.readOnly"), issues: []); return }
            if active.isArchive { extract(selected.map(\.path), to: target) }
            else { transfer(selected.map(\.path), to: target, kind: command == .copy ? .copy : .move) }
        case .newFolder: sheet = .prompt(Prompt(purpose: .newFolder, initial: ""))
        case .delete: sheet = .delete(Deletion(entries: selected, permanent: shift || !Sys.hasTrash(for: active.path)))
        case .compare: compare()
        case .search: sheet = .search(root: active.path)
        case .hidden: showHidden.toggle()
        case .refresh:
            active.forgetSizes()
            refreshBoth()
        }
    }

    func transfer(_ sources: [String], to destination: String, kind: TransferKind) {
        guard sheet == nil, !sources.isEmpty else { return }
        let panel = active, marks = panel.marks
        let model = TransferModel(sources: sources, destination: destination, kind: kind) { completed in
            if completed, panel.marks == marks { panel.finishMarks() }
        }
        sheet = .transfer(model)
        model.prepare()
    }

    private func edit(_ files: [String]) {
        for file in files {
            let url = URL(fileURLWithPath: file)
            let type = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
            if type?.conforms(to: .text) == true, let editor = NSWorkspace.shared.urlForApplication(toOpen: .plainText) {
                NSWorkspace.shared.open([url], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
            } else {
                NSWorkspace.shared.open(url)
            }
        }
    }

    /// Marks everything in the active panel that the other panel lacks or has in an older version.
    private func compare() {
        let panel = active, destination = other.path
        let sources = panel.entries.filter { !$0.isParent }.map(\.path)
        let folder = panel.path
        isComparing = true
        Task {
            let found: Result<(Set<String>, Int), Error> = await Task.detached(priority: .userInitiated) {
                Result {
                    let plan = try Planner.makePlan(sources: sources, destination: destination, kind: .copy)
                    let pending = plan.items.filter { $0.action(.onlyNewer) != .skip }.map(\.source)
                        + plan.folders.filter { !$0.existed }.map(\.source)
                    // Every path is inside `folder`; keep just the item directly in it.
                    let prefix = folder.hasSuffix("/") ? folder : folder + "/"
                    let top = Set(pending.map { prefix + $0.dropFirst(prefix.count).prefix { $0 != "/" } })
                    return (top, plan.issues.count)
                }
            }.value
            isComparing = false
            guard panel.path == folder else { return }
            switch found {
            case .success((let paths, let issues)):
                panel.marks = paths
                panel.note = issues > 0 ? loc("compare.issues", paths.count, issues)
                    : paths.isEmpty ? loc("compare.equal") : loc("compare.found", paths.count)
            case .failure(let error):
                sheet = .message(title: TransferModel.text(error), issues: [])
            }
        }
    }

    /// Return or double click.
    func open(_ entry: FileEntry, in panel: PanelModel) {
        if entry.isParent { panel.goUp(); return }
        if case .archive(let file, _) = panel.place {
            if entry.isFolder { panel.show(.archive(file: file, inner: entry.path)) }
            else { materialize(entry) { NSWorkspace.shared.open(URL(fileURLWithPath: $0)) } }
        } else if entry.isFolder { panel.go(to: entry.path) }
        else if Archive.isArchive(entry.path) { panel.show(.archive(file: entry.path, inner: "")) }
        else { NSWorkspace.shared.open(URL(fileURLWithPath: entry.path)) }
    }

    /// An encrypted list of names (7z, rar) needs the password before the archive can be shown.
    func unlock(_ panel: PanelModel) {
        ask(password: false) {
            panel.archivePassword = $0
            panel.reload()
        }
    }

    // MARK: Other commands

    func isEnabled(_ action: Action) -> Bool {
        let panel = active, items = panel.selectedEntries
        let onDisk = !panel.isArchive && !items.isEmpty
        let oneFile = onDisk && items.count == 1 && !items[0].isFolder
        return switch action {
        case .markAll, .invertMarks, .markMask, .newTab, .favorites, .leftDrives, .rightDrives, .connect, .quickView, .thumbnails, .filter: true
        case .unmarkAll, .unmarkMask: !panel.marks.isEmpty
        case .restoreMarks: true
        case .markSameType: panel.cursorEntry?.isParent == false
        case .pack, .createChecksums, .multiRename, .properties: onDisk
        case .unpack: panel.isArchive || onDisk && items.contains { Archive.isArchive($0.path) }
        case .testArchive: panel.isArchive || oneFile && Archive.isArchive(items[0].path)
        case .duplicate, .symlink: onDisk && items.count == 1
        case .newFile, .terminal, .flatView, .countSizes: !panel.isArchive
        case .compareFiles: comparedFiles != nil
        case .sync: left.isPlainFolder && right.isPlainFolder && left.path != right.path
        case .split: oneFile
        case .combine: oneFile && items[0].path.hasSuffix(".001")
        case .verifyChecksums: oneFile && Checksum.isChecksumFile(items[0].path)
        case .copyPaths: !items.isEmpty
        case .hexView: oneFile
        case .closeTab, .nextTab: panel.tabs.count > 1
        case .eject: currentDrive != nil
        }
    }

    /// Two marked files, or the file under the cursor and its namesake in the other panel.
    private var comparedFiles: (String, String)? {
        guard !active.isArchive else { return nil }
        let items = active.selectedEntries
        if items.count == 2, items.allSatisfy({ !$0.isFolder }) { return (items[0].path, items[1].path) }
        guard items.count == 1, !items[0].isFolder, !other.isArchive else { return nil }
        if let twin = other.entries.first(where: { !$0.isFolder && $0.path.fileName == items[0].path.fileName }) { return (items[0].path, twin.path) }
        return other.cursorEntry.flatMap { $0.isFolder ? nil : (items[0].path, $0.path) }
    }

    private var currentDrive: Drive? {
        DriveModel.shared.drives.filter { $0.canEject && (active.path == $0.path || active.path.hasPrefix($0.path + "/")) }.max { $0.path.count < $1.path.count }
    }

    func perform(_ action: Action) {
        guard sheet == nil else { return }
        guard isEnabled(action) else { NSSound.beep(); return }
        let panel = active, items = panel.selectedEntries, paths = items.map(\.path)
        switch action {
        case .markAll: panel.markAll()
        case .unmarkAll: panel.unmarkAll()
        case .invertMarks: panel.invertMarks()
        case .markMask: sheet = .prompt(Prompt(purpose: .mark(add: true), initial: "*.*"))
        case .unmarkMask: sheet = .prompt(Prompt(purpose: .mark(add: false), initial: "*.*"))
        case .markSameType:
            guard let entry = panel.cursorEntry else { return }
            panel.marks.formUnion(panel.entries.filter { !$0.isParent && $0.isFolder == entry.isFolder && $0.fileExtension.lowercased() == entry.fileExtension.lowercased() }.map(\.path))
        case .restoreMarks: panel.restoreMarks()
        case .pack: sheet = .pack(paths)
        case .unpack: unpack(panel, paths)
        case .testArchive:
            if case .archive(let file, _) = panel.place { test(file, password: panel.archivePassword) } else { test(paths[0], password: nil) }
        case .duplicate: sheet = .prompt(Prompt(purpose: .duplicate(items[0]), initial: paths[0].fileName))
        case .newFile: sheet = .prompt(Prompt(purpose: .newFile, initial: ".txt"))
        case .symlink: sheet = .prompt(Prompt(purpose: .symlink(items[0]), initial: paths[0].fileName))
        case .multiRename: sheet = .multiRename(items)
        case .properties: sheet = .properties(items)
        case .countSizes: panel.countSizes((panel.marks.isEmpty ? panel.entries : items).filter { $0.isFolder && !$0.isParent }.map(\.path))
        case .compareFiles: if let pair = comparedFiles { sheet = .comparison(pair.0, pair.1) }
        case .sync: sheet = .sync(left: left.path, right: right.path)
        case .split: sheet = .split(paths[0])
        case .combine: combine(paths[0])
        case .createChecksums: sheet = .checksums(paths)
        case .verifyChecksums: verify(paths[0])
        case .copyPaths:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(paths.joined(separator: "\n"), forType: .string)
            panel.note = loc("note.copied")
        case .hexView: sheet = .hex(paths[0])
        case .terminal:
            if let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") {
                NSWorkspace.shared.open([URL(fileURLWithPath: panel.path)], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
            }
        case .filter: panel.isFiltering = true
        case .quickView: isQuickView.toggle()
        case .flatView:
            if case .flat(let p) = panel.place { panel.go(to: p) } else { panel.show(.flat(panel.path)) }
        case .thumbnails: showsThumbnails.toggle()
        case .newTab: panel.newTab()
        case .closeTab: panel.close(tab: panel.activeTab)
        case .nextTab: panel.nextTab()
        case .favorites: PlacesMenu.popUp(favoritesOnly: true, side: activeSide, app: self)
        case .leftDrives: PlacesMenu.popUp(favoritesOnly: false, side: .left, app: self)
        case .rightDrives: PlacesMenu.popUp(favoritesOnly: false, side: .right, app: self)
        case .connect: sheet = .connect
        case .eject: if let drive = currentDrive { eject(drive) }
        }
    }

    func eject(_ drive: Drive) {
        Task {
            if let error = await DriveModel.shared.eject(drive) { sheet = .message(title: error, issues: []) }
        }
    }

    // MARK: Background jobs

    func start(_ work: Work) { sheet = .work(work) }

    func sendToBackground(_ job: any Job) {
        if !jobs.contains(where: { $0 === job }) { jobs.append(job) }
        closeSheet()
    }

    func dismiss(_ job: any Job) { jobs.removeAll { $0 === job } }

    func open(_ job: any Job) {
        guard sheet == nil else { return }
        if let model = job as? TransferModel { sheet = .transfer(model) } else if let work = job as? Work { sheet = .work(work) }
        dismiss(job)
    }

    /// Everything that must not be cut off by quitting.
    var runningJobs: [any Job] {
        var all = jobs
        switch sheet {
        case .transfer(let model): all.append(model)
        case .work(let work): all.append(work)
        default: break
        }
        return all.filter(\.isRunning)
    }

    // MARK: Archives

    private func ask(password wrong: Bool, then retry: @escaping (String) -> Void) {
        passwordRetry = retry
        sheet = .prompt(Prompt(purpose: .password(wrong: wrong), initial: ""))
    }

    private func unpack(_ panel: PanelModel, _ paths: [String]) {
        guard let target else { sheet = .message(title: loc("archive.readOnly"), issues: []); return }
        if panel.isArchive { extract(nil, to: target) }
        else { extractNext(paths.filter { Archive.isArchive($0) }, to: target) }
    }

    /// F5 inside an archive, or the whole open archive when `selection` is nil.
    private func extract(_ selection: [String]?, to target: String) {
        guard case .archive(let file, let inner) = active.place else { return }
        let panel = active
        extract(file, selection: selection, base: selection == nil ? "" : inner, to: target, password: panel.archivePassword) { panel.archivePassword = $0 }
    }

    private func extractNext(_ files: [String], to target: String, separate: Bool = false) {
        guard let first = files.first else { return }
        let rest = Array(files.dropFirst())
        // Several archives: each into its own folder, like separate parcels.
        extract(first, selection: nil, base: "", to: target, ownFolder: separate || !rest.isEmpty, password: nil, remember: { _ in }, next: { self.extractNext(rest, to: target, separate: true) })
    }

    /// Extracts next to the destination first, then merges with the same careful engine as copying.
    private func extract(_ file: String, selection: [String]?, base: String, to target: String, ownFolder: Bool = false, password: String?,
                         remember: @escaping (String?) -> Void, next: @escaping () -> Void = {}) {
        let staging = target.appendingPath(Planner.partialPrefix + UUID().uuidString.prefix(8).lowercased())
        let content = ownFolder ? staging.appendingPath(Archive.stem(file.fileName)) : staging
        let total = (try? Archive.list(file, password: password))?.reduce(Int64(0)) { sum, e in
            guard let selection, !selection.contains(where: { e.path == $0 || e.path.hasPrefix($0 + "/") }) else { return sum + e.size }
            return sum
        } ?? 0
        let title = loc("unpack.title", file.fileName)
        let cleanUp: @Sendable () -> Void = { try? FileManager.default.removeItem(atPath: staging) }
        let work = Work(title, total: total) { token, report in
            try FileManager.default.createDirectory(atPath: content, withIntermediateDirectories: true)
            let issues = try Archive.extract(file, selection: selection, base: base, to: content, password: password, token: token, progress: report)
            return JobResult(text: "", issues: issues)
        } completion: { result in
            switch result {
            case .failure(ArchiveError.passwordNeeded(let wrong)):
                cleanUp()
                self.jobs.removeAll { $0.title == title && !$0.isRunning }
                self.ask(password: wrong) { text in
                    remember(text)
                    self.extract(file, selection: selection, base: base, to: target, ownFolder: ownFolder, password: text, remember: remember, next: next)
                }
                return true
            case .failure:
                cleanUp()
                return false
            case .success(let value):
                let names = ((try? Sys.list(staging)) ?? []).map { staging.appendingPath($0) }
                guard !names.isEmpty else {
                    cleanUp()
                    self.sheet = .message(title: self.loc("archive.nothing"), issues: value.issues)
                    return true
                }
                let model = TransferModel(sources: names, destination: target, kind: .move, title: title, startsWhenSafe: true) { completed in
                    cleanUp()
                    if !value.issues.isEmpty {
                        self.sheet = .message(title: self.loc("archive.partly"), issues: value.issues)
                    } else if completed { next() }
                }
                let background = self.jobs.contains { $0.title == title }
                self.jobs.removeAll { $0.title == title }
                if background && self.sheet != nil { self.jobs.append(model) } else { self.sheet = .transfer(model) }
                model.prepare()
                return true
            }
        }
        start(work)
    }

    func pack(_ sources: [String], to target: String, format: ArchiveFormat, password: String?) {
        let loc = loc
        active.finishMarks()
        start(Work(loc("pack.title", target.fileName), total: Checksum.files(sources).reduce(0) { $0 + $1.size }) { token, report in
            let r = try Archive.create(target, from: sources, format: format, password: password, token: token, progress: report)
            return JobResult(counts: [("report.packed", r.count)], issues: r.issues)
        } completion: { _ in false })
    }

    private func test(_ file: String, password: String?) {
        let total = (try? Archive.list(file, password: password))?.reduce(Int64(0)) { $0 + max(0, $1.size) } ?? 0
        start(Work(loc("act.testArchive") + ": " + file.fileName, total: total) { token, report in
            JobResult(counts: [("report.good", try Archive.test(file, password: password, token: token, progress: report))])
        } completion: { result in
            guard case .failure(ArchiveError.passwordNeeded(let wrong)) = result else { return false }
            self.ask(password: wrong) { self.test(file, password: $0) }
            return true
        })
    }

    /// Extracts items of the open archive to a temporary folder, for previews.
    func materialize(_ entry: FileEntry, then use: @escaping (String) -> Void) {
        guard case .archive(let file, let inner) = active.place, !entry.isFolder else { return }
        let panel = active, password = panel.archivePassword
        let folder = NSTemporaryDirectory().appendingPath("DwupanelPreview").appendingPath(UUID().uuidString)
        Task {
            let result = await Task.detached {
                Result {
                    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
                    return try Archive.extract(file, selection: [entry.path], base: inner, to: folder, password: password)
                }
            }.value
            switch result {
            case .success: use(folder.appendingPath(entry.path.fileName))
            case .failure(ArchiveError.passwordNeeded(let wrong)):
                ask(password: wrong) { panel.archivePassword = $0; self.materialize(entry, then: use) }
            case .failure(let error): sheet = .message(title: TransferModel.text(error), issues: [])
            }
        }
    }

    // MARK: Splitting and checksums

    func split(_ file: String, size: Int64) {
        guard let target else { return }
        let total = (try? Sys.info(file))??.size ?? 0
        start(Work(loc("act.split") + ": " + file.fileName, total: total) { token, report in
            JobResult(counts: [("report.parts", try Splitter.split(file, into: target, partSize: size, token: token, progress: report))])
        })
    }

    private func combine(_ first: String) {
        guard let target else { sheet = .message(title: loc("archive.readOnly"), issues: []); return }
        let total = Splitter.parts(startingWith: first).reduce(Int64(0)) { $0 + ((try? Sys.info($1))??.size ?? 0) }
        start(Work(loc("act.combine") + ": " + first.fileName, total: total) { token, report in
            JobResult(text: try Splitter.combine(first, into: target, token: token, progress: report).fileName)
        })
    }

    func createChecksums(_ sources: [String], to target: String, kind: ChecksumKind) {
        active.finishMarks()
        start(Work(loc("act.createChecksums") + ": " + target.fileName, total: Checksum.files(sources).reduce(0) { $0 + $1.size }) { token, report in
            JobResult(counts: [("report.files", try Checksum.create(target, sources: sources, kind: kind, token: token, progress: report))])
        })
    }

    private func verify(_ file: String) {
        start(Work(loc("act.verifyChecksums") + ": " + file.fileName, total: Checksum.listedBytes(file)) { token, report in
            let r = try Checksum.verify(file, token: token, progress: report)
            return JobResult(counts: [("report.good", r.good)], issues: r.issues)
        })
    }

    func synchronize(_ plans: [TransferPlan], title: String) {
        let options = TransferOptions(policy: .onlyNewer, keepReplacedInTrash: UserDefaults.standard.object(forKey: "keepReplaced") as? Bool ?? true)
        let total = plans.reduce(Int64(0)) { $0 + $1.summary(.onlyNewer).bytes }
        start(Work(title, total: total) { token, report in
            var created = 0, replaced = 0, issues: [Issue] = []
            for plan in plans {
                var last: Int64 = 0
                let r = TransferEngine.run(plan, options: options, token: token) { p in
                    report(max(0, p.doneBytes - last), p.current)
                    last = max(last, p.doneBytes)
                }
                created += r.created
                replaced += r.replaced
                issues += r.issues
                if r.cancelled { throw CancellationError() }
            }
            return JobResult(counts: [("report.created", created), ("report.replaced", replaced)], issues: issues)
        })
    }

    // MARK: Simple operations

    /// Returns an error text, or nil after success.
    func submit(_ prompt: Prompt, text: String, includesFolders: Bool = true) -> String? {
        let panel = active
        switch prompt.purpose {
        case .password:
            let retry = passwordRetry
            passwordRetry = nil
            sheet = nil
            // The next sheet can appear only after this one is gone.
            Task {
                try? await Task.sleep(for: .milliseconds(350))
                retry?(text)
            }
            return nil
        case .mark(let add):
            panel.mark(Mask(text), add: add, folders: includesFolders)
            closeSheet()
            return nil
        default: break
        }
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if prompt.purpose == .goTo {
            let path = (name as NSString).expandingTildeInPath
            guard path.hasPrefix("/"), PanelModel.isFolder(path) else { return loc("issue.notFound") }
            closeSheet()
            panel.go(to: path)
            return nil
        }
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else { return loc("issue.badName") }
        var folder = panel.path
        if case .rename(let entry) = prompt.purpose { folder = entry.path.parentPath }
        if case .duplicate(let entry) = prompt.purpose { folder = entry.path.parentPath }
        if case .symlink = prompt.purpose {
            guard let target else { return loc("archive.readOnly") }
            folder = target
        }
        let target = folder.appendingPath(name)
        do {
            switch prompt.purpose {
            case .newFolder: try Sys.makeDirectory(target)
            case .newFile:
                let fd = Darwin.open(target, O_WRONLY | O_CREAT | O_EXCL, 0o644)
                guard fd >= 0 else { throw PosixError(code: errno) }
                close(fd)
                edit([target])
            case .symlink(let entry):
                guard Darwin.symlink(entry.path, target) == 0 else { throw PosixError(code: errno) }
            case .duplicate(let entry):
                guard try Sys.info(target) == nil else { throw PosixError(code: EEXIST) }
                let total = Checksum.files([entry.path]).reduce(Int64(0)) { $0 + $1.size }
                let source = entry.path, isFolder = try entry.isFolder || Sys.info(entry.path)?.kind == .directory, home = folder
                sheet = nil
                let work = Work(loc("act.duplicate") + ": " + name, total: total) { token, report in
                    let partial = home.appendingPath(Planner.partialPrefix + UUID().uuidString.prefix(8).lowercased() + ".part")
                    defer { try? FileManager.default.removeItem(atPath: partial) }
                    try Sys.copy(source, partial, recursive: isFolder, token: token) { report($0, name) }
                    try Sys.renameExclusive(partial, target)
                    return JobResult(text: name)
                }
                Task {
                    try? await Task.sleep(for: .milliseconds(350))
                    start(work)
                }
                return nil
            case .rename(let entry):
                let source = try Sys.info(entry.path), existing = try Sys.info(target)
                if let source, let existing, existing.isSameFile(as: source), entry.path.fileName.lowercased() == name.lowercased() {
                    try Sys.replace(entry.path, target) // only the letter case changes
                } else {
                    try Sys.renameExclusive(entry.path, target)
                }
            case .goTo, .mark, .password: break
            }
        } catch let error as PosixError {
            return loc.text(.system(error.code))
        } catch { return error.localizedDescription }
        closeSheet()
        panel.reload(select: target)
        other.reload()
        return nil
    }

    func confirm(_ deletion: Deletion) {
        closeSheet()
        active.finishMarks()
        let failed = loc("delete.failed")
        let title = loc(deletion.permanent ? "delete.running" : "delete.runningTrash")
        let work = Work(title, total: deletion.entries.count > 1 ? Int64(deletion.entries.count) : 0, unit: .items) { token, report in
            var issues: [Issue] = []
            for entry in deletion.entries {
                try token.check()
                let url = URL(fileURLWithPath: entry.path)
                do {
                    if deletion.permanent { try FileManager.default.removeItem(at: url) }
                    else { try FileManager.default.trashItem(at: url, resultingItemURL: nil) }
                } catch {
                    let posix = (error as NSError).underlyingErrors.first as NSError?
                    let code = posix?.domain == NSPOSIXErrorDomain ? Int32(posix!.code) : EPERM
                    issues.append(Issue(path: entry.path, reason: .system(code)))
                }
                report(1, entry.name)
            }
            return JobResult(text: "", issues: issues)
        } completion: { result in
            // Finished deletions need no report, only failures do.
            if case .work = self.sheet { self.closeSheet() }
            self.jobs.removeAll { $0.title == title && !$0.isRunning }
            if case .success(let value) = result, !value.issues.isEmpty { self.sheet = .message(title: failed, issues: value.issues) }
            return true
        }
        // A window appears only when it takes longer than a moment.
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            if work.isRunning { if sheet == nil { start(work) } else { jobs.append(work) } }
        }
    }
}
