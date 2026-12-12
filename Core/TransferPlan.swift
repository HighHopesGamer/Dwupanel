import Foundation

enum TransferKind: Sendable { case copy, move }

/// What to do when an item with the same name already exists at the destination.
/// None of the policies ever deletes items that exist only at the destination.
enum ConflictPolicy: String, CaseIterable, Sendable {
    case onlyNewer, onlyMissing, keepBoth, overwriteAll
}

/// How a source item relates to the item of the same name at the destination.
enum Relation: CaseIterable, Sendable {
    case missing            // not at the destination yet
    case newer              // source modified later
    case older              // destination modified later
    case same               // same date and size
    case sameDateOtherSize  // suspicious: same date, different size
    case typeMismatch       // folder versus file
}

enum PlannedAction: Sendable { case create, replace, createRenamed, skip }

struct PlanItem: Identifiable, Sendable {
    let id: Int
    let source: String
    let target: String
    /// Path relative to the folder the user started from, for display.
    let name: String
    let sourceInfo: FileInfo
    let targetInfo: FileInfo?
    /// Total size (for packages: of everything inside).
    let size: Int64
    let relation: Relation
    /// A package (.app, .photoslibrary…) or, when moving, a whole folder: never merged piece by piece.
    let isBundle: Bool

    func action(_ policy: ConflictPolicy) -> PlannedAction {
        switch (relation, policy) {
        case (.missing, _): .create
        case (.typeMismatch, .keepBoth): .createRenamed
        case (.typeMismatch, _): .skip
        case (.newer, .onlyNewer): .replace
        case (_, .onlyNewer), (_, .onlyMissing): .skip
        case (.same, .keepBoth): .skip
        case (_, .keepBoth): .createRenamed
        case (_, .overwriteAll): .replace
        }
    }
}

struct PlanFolder: Sendable {
    let source: String
    let target: String
    let existed: Bool
}

struct Issue: Identifiable, Equatable, Sendable {
    enum Reason: Equatable, Sendable {
        case system(Int32)
        case sourceChanged, targetChanged, targetAppeared, verificationFailed
        case trashFailed, bundleNeedsTrash, specialFile, oldVersionKeptAside, sourceKept
        case unsafeName, damaged, checksumMismatch
    }
    let id = UUID()
    let path: String
    let reason: Reason
    static func == (a: Issue, b: Issue) -> Bool { a.path == b.path && a.reason == b.reason }
}

struct TransferPlan: Sendable {
    var kind: TransferKind
    var destination: String
    var folders: [PlanFolder] = []
    var items: [PlanItem] = []
    var issues: [Issue] = []
    var targetHasTrash = true
    var freeBytes: Int64?
    /// Same APFS volume: copies share data, so they need no extra space.
    var needsNoSpace = false

    func count(_ relation: Relation) -> Int { items.lazy.filter { $0.relation == relation }.count }

    func summary(_ policy: ConflictPolicy) -> Summary {
        var s = Summary()
        for item in items {
            switch item.action(policy) {
            case .create, .createRenamed: s.create += 1; s.bytes += item.size
            case .replace: s.replace += 1; s.bytes += item.size
            case .skip: s.skip += 1
            }
        }
        s.newFolders = folders.lazy.filter { !$0.existed }.count
        return s
    }

    struct Summary: Equatable, Sendable {
        var create = 0, replace = 0, skip = 0, newFolders = 0
        var bytes: Int64 = 0
        var hasWork: Bool { create + replace + newFolders > 0 }
    }

    func lacksSpace(_ policy: ConflictPolicy) -> Bool {
        guard !needsNoSpace, let freeBytes else { return false }
        return summary(policy).bytes > freeBytes
    }
}

enum PlanError: Error, Equatable {
    case destinationNotFolder, intoItself, sameFolder
}

/// Compares the source with the destination. Only reads; never changes anything on disk.
struct Planner {
    /// FAT and exFAT store dates with a two-second precision.
    static let dateTolerance: TimeInterval = 2
    static let partialPrefix = ".komandor-"

    let kind: TransferKind
    let token: CancelToken
    var onProgress: (Int) -> Void = { _ in }

    private var plan: TransferPlan
    private var targetDevice: Int32 = 0
    private var ignored: Set<String> = []

    static func makePlan(sources: [String], destination: String, kind: TransferKind, ignored: Set<String> = [],
                         token: CancelToken = CancelToken(),
                         onProgress: @escaping (Int) -> Void = { _ in }) throws -> TransferPlan {
        var planner = Planner(kind: kind, token: token, plan: TransferPlan(kind: kind, destination: destination))
        planner.onProgress = onProgress
        planner.ignored = ignored
        return try planner.run(sources)
    }

    private init(kind: TransferKind, token: CancelToken, plan: TransferPlan) {
        self.kind = kind
        self.token = token
        self.plan = plan
    }

    private mutating func run(_ sources: [String]) throws -> TransferPlan {
        let destination = plan.destination
        guard let destInfo = try? Sys.info(destination, followLinks: true), destInfo.kind == .directory else {
            throw PlanError.destinationNotFolder
        }
        targetDevice = destInfo.device
        let realDest = Sys.realPath(destination) ?? destination
        var allOnTargetDevice = true

        for source in sources {
            let realParent = Sys.realPath(source.parentPath) ?? source.parentPath
            if realParent == realDest { throw PlanError.sameFolder }
            if let info = try? Sys.info(source) {
                if info.device != targetDevice { allOnTargetDevice = false }
                if info.kind == .directory, try contains(directory: info, path: realDest) {
                    throw PlanError.intoItself
                }
            }
        }
        for source in sources {
            try visit(source: source, target: destination.appendingPath(source.fileName),
                      name: source.fileName, targetMayExist: true)
        }
        plan.targetHasTrash = Sys.hasTrash(for: destination)
        plan.freeBytes = Sys.freeBytes(at: destination)
        plan.needsNoSpace = allOnTargetDevice && (kind == .move || Sys.supportsCloning(destination))
        return plan
    }

    /// Is `path` this directory or somewhere inside it? Compares identities, not names.
    private func contains(directory: FileInfo, path: String) throws -> Bool {
        var current = path
        while true {
            if let info = try? Sys.info(current), info.isSameFile(as: directory) { return true }
            let parent = current.parentPath
            if parent == current || parent.isEmpty { return false }
            current = parent
        }
    }

    private mutating func visit(source: String, target: String, name: String, targetMayExist: Bool) throws {
        try token.check()
        let sourceInfo: FileInfo, targetInfo: FileInfo?
        do {
            guard let info = try Sys.info(source) else { throw PosixError(code: ENOENT) }
            sourceInfo = info
        } catch let error as PosixError {
            plan.issues.append(Issue(path: source, reason: .system(error.code)))
            return
        }
        do {
            targetInfo = targetMayExist ? try Sys.info(target) : nil
        } catch let error as PosixError {
            plan.issues.append(Issue(path: target, reason: .system(error.code)))
            return
        }
        if sourceInfo.kind == .other {
            plan.issues.append(Issue(path: source, reason: .specialFile))
            return
        }
        // The same file reached by two paths (hard link): nothing to do, and nothing may be replaced.
        if let targetInfo, targetInfo.isSameFile(as: sourceInfo), sourceInfo.kind != .directory {
            add(source, target, name, sourceInfo, targetInfo, sourceInfo.size, .same, bundle: false)
            return
        }

        guard sourceInfo.kind == .directory else {
            let relation: Relation = if let targetInfo {
                targetInfo.kind == .directory || targetInfo.kind == .other
                    ? .typeMismatch : Self.relation(sourceInfo, targetInfo)
            } else { .missing }
            add(source, target, name, sourceInfo, targetInfo, sourceInfo.size, relation, bundle: false)
            return
        }

        // Moving a folder that is not there yet, within one volume: a single rename.
        if kind == .move, targetInfo == nil, sourceInfo.device == targetDevice {
            add(source, target, name, sourceInfo, nil, 0, .missing, bundle: true)
            return
        }
        if isPackage(source) {
            try visitPackage(source, target, name, sourceInfo, targetInfo)
            return
        }
        if let targetInfo, targetInfo.kind != .directory {
            add(source, target, name, sourceInfo, targetInfo, try treeStats(source).size, .typeMismatch, bundle: true)
            return
        }

        let names: [String]
        do { names = try Sys.list(source) } catch let error as PosixError {
            plan.issues.append(Issue(path: source, reason: .system(error.code)))
            return
        }
        plan.folders.append(PlanFolder(source: source, target: target, existed: targetInfo != nil))
        let all = Set(names)
        for child in names where !Self.isIgnored(child, siblings: all) && !ignored.contains(child) {
            try visit(source: source.appendingPath(child), target: target.appendingPath(child),
                      name: name.appendingPath(child), targetMayExist: targetInfo != nil)
        }
    }

    private mutating func visitPackage(_ source: String, _ target: String, _ name: String,
                                       _ sourceInfo: FileInfo, _ targetInfo: FileInfo?) throws {
        do {
            let stats = try treeStats(source)
            var relation = Relation.missing
            if let targetInfo {
                if targetInfo.kind != .directory {
                    relation = .typeMismatch
                } else {
                    let other = try treeStats(target)
                    let delta = stats.newest - other.newest
                    relation = delta > Self.dateTolerance ? .newer
                        : delta < -Self.dateTolerance ? .older
                        : stats.size == other.size && stats.count == other.count ? .same : .sameDateOtherSize
                }
            }
            add(source, target, name, sourceInfo, targetInfo, stats.size, relation, bundle: true)
        } catch let error as PosixError {
            plan.issues.append(Issue(path: source, reason: .system(error.code)))
        }
    }

    private mutating func add(_ source: String, _ target: String, _ name: String, _ sourceInfo: FileInfo,
                              _ targetInfo: FileInfo?, _ size: Int64, _ relation: Relation, bundle: Bool) {
        plan.items.append(PlanItem(id: plan.items.count, source: source, target: target, name: name,
                                   sourceInfo: sourceInfo, targetInfo: targetInfo, size: size,
                                   relation: relation, isBundle: bundle))
        if plan.items.count % 200 == 0 { onProgress(plan.items.count) }
    }

    static func relation(_ source: FileInfo, _ target: FileInfo) -> Relation {
        let delta = source.modified - target.modified
        if delta > dateTolerance { return .newer }
        if delta < -dateTolerance { return .older }
        return source.size == target.size && source.kind == target.kind ? .same : .sameDateOtherSize
    }

    /// Finder's per-folder view settings and "._" companions (copied together with their file anyway).
    static func isIgnored(_ name: String, siblings: Set<String>) -> Bool {
        if name == ".DS_Store" { return true }
        if name.hasPrefix(partialPrefix), name.hasSuffix(".part") { return true }
        return name.hasPrefix("._") && siblings.contains(String(name.dropFirst(2)))
    }

    private func isPackage(_ path: String) -> Bool {
        guard path.fileName.contains(".") else { return false }
        return (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isPackageKey]))?.isPackage ?? false
    }

    private func treeStats(_ path: String) throws -> (size: Int64, newest: TimeInterval, count: Int) {
        try token.check()
        guard let info = try Sys.info(path) else { throw PosixError(code: ENOENT) }
        guard info.kind == .directory else { return (info.size, info.modified, 1) }
        var result: (size: Int64, newest: TimeInterval, count: Int) = (0, 0, 0)
        let names = try Sys.list(path), all = Set(names)
        for child in names where !Self.isIgnored(child, siblings: all) {
            let s = try treeStats(path.appendingPath(child))
            result = (result.size + s.size, max(result.newest, s.newest), result.count + s.count)
        }
        return result
    }
}
