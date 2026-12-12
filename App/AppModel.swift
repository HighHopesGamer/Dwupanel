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
    enum Purpose: Equatable { case rename(FileEntry), newFolder, goTo }
    let purpose: Purpose
    var initial: String
}

struct Deletion: Equatable {
    let entries: [FileEntry]
    let permanent: Bool
}

enum Sheet: Identifiable {
    case help, search(root: String)
    case prompt(Prompt), delete(Deletion), transfer(TransferModel)
    case message(title: String, issues: [Issue])
    var id: String {
        switch self {
        case .help: "help"
        case .search: "search"
        case .prompt(let prompt): "prompt-\(prompt.initial)-\(prompt.purpose)"
        case .delete: "delete"
        case .transfer: "transfer"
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

    func refreshBoth() {
        left.reload()
        right.reload()
    }

    // MARK: F1–F12

    func isEnabled(_ command: Command) -> Bool {
        switch command {
        case .copy, .move, .delete, .view: !active.selectedEntries.isEmpty
        case .rename: active.selectedEntries.count == 1
        case .edit: active.selectedEntries.contains { !$0.isFolder }
        case .compare: left.path != right.path && !isComparing
        default: true
        }
    }

    func perform(_ command: Command, shift: Bool = false) {
        guard sheet == nil else { return }
        guard isEnabled(command) else { NSSound.beep(); return }
        let selected = active.selectedEntries
        switch command {
        case .help: sheet = .help
        case .rename: sheet = .prompt(Prompt(purpose: .rename(selected[0]), initial: selected[0].name))
        case .view: active.table?.togglePreview()
        case .edit: edit(selected.filter { !$0.isFolder })
        case .copy: transfer(selected.map(\.path), to: other.path, kind: .copy)
        case .move: transfer(selected.map(\.path), to: other.path, kind: .move)
        case .newFolder: sheet = .prompt(Prompt(purpose: .newFolder, initial: ""))
        case .delete: sheet = .delete(Deletion(entries: selected, permanent: shift || !Sys.hasTrash(for: active.path)))
        case .compare: compare()
        case .search: sheet = .search(root: active.path)
        case .hidden: showHidden.toggle()
        case .refresh: refreshBoth()
        }
    }

    func transfer(_ sources: [String], to destination: String, kind: TransferKind) {
        guard sheet == nil, !sources.isEmpty else { return }
        let model = TransferModel(sources: sources, destination: destination, kind: kind)
        sheet = .transfer(model)
        model.prepare()
    }

    private func edit(_ files: [FileEntry]) {
        for file in files {
            let url = URL(fileURLWithPath: file.path)
            let type = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
            if type?.conforms(to: .text) == true, let editor = NSWorkspace.shared.urlForApplication(toOpen: .plainText) {
                NSWorkspace.shared.open([url], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
            } else {
                NSWorkspace.shared.open(url)
            }
        }
    }

    /// Selects everything in the active panel that the other panel lacks or has in an older version.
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
                panel.selection = paths
                panel.table?.syncSelection()
                panel.note = issues > 0 ? loc("compare.issues", paths.count, issues)
                    : paths.isEmpty ? loc("compare.equal") : loc("compare.found", paths.count)
            case .failure(let error):
                sheet = .message(title: TransferModel.text(error), issues: [])
            }
        }
    }

    // MARK: Simple operations

    /// Returns an error text, or nil after success.
    func submit(_ prompt: Prompt, text: String) -> String? {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let panel = active
        if prompt.purpose == .goTo {
            let path = (name as NSString).expandingTildeInPath
            guard path.hasPrefix("/"), PanelModel.isFolder(path) else { return loc("issue.notFound") }
            closeSheet()
            panel.go(to: path)
            return nil
        }
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else { return loc("issue.badName") }
        let target = panel.path.appendingPath(name)
        do {
            switch prompt.purpose {
            case .newFolder: try Sys.makeDirectory(target)
            case .rename(let entry):
                let source = try Sys.info(entry.path), existing = try Sys.info(target)
                if let source, let existing, existing.isSameFile(as: source), entry.name.lowercased() == name.lowercased() {
                    try Sys.replace(entry.path, target) // only the letter case changes
                } else {
                    try Sys.renameExclusive(entry.path, target)
                }
            case .goTo: break
            }
        } catch let error as PosixError {
            return loc.text(.system(error.code))
        } catch { return error.localizedDescription }
        closeSheet()
        panel.reload(select: target)
        if other.path == panel.path { other.reload() }
        return nil
    }

    func confirm(_ deletion: Deletion) {
        closeSheet()
        Task {
            let issues = await Task.detached(priority: .userInitiated) {
                var issues: [Issue] = []
                for entry in deletion.entries {
                    let url = URL(fileURLWithPath: entry.path)
                    do {
                        if deletion.permanent { try FileManager.default.removeItem(at: url) }
                        else { try FileManager.default.trashItem(at: url, resultingItemURL: nil) }
                    } catch {
                        let posix = (error as NSError).underlyingErrors.first as NSError?
                        let code = posix?.domain == NSPOSIXErrorDomain ? Int32(posix!.code) : EPERM
                        issues.append(Issue(path: entry.path, reason: .system(code)))
                    }
                }
                return issues
            }.value
            refreshBoth()
            if !issues.isEmpty { sheet = .message(title: loc("delete.failed"), issues: issues) }
        }
    }
}
