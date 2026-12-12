import Foundation

struct TransferOptions: Sendable {
    var policy: ConflictPolicy = .onlyNewer
    /// Keep replaced versions: in the Trash or, on drives without one, in a folder next to the copied items.
    var keepReplacedInTrash = true
    /// Re-read and compare every copied file.
    var verify = false
}

struct TransferProgress: Equatable, Sendable {
    var doneItems = 0, totalItems = 0
    var doneBytes: Int64 = 0, totalBytes: Int64 = 0
    var current = ""
    var fraction: Double {
        totalBytes > 0 ? min(1, Double(doneBytes) / Double(totalBytes))
            : totalItems > 0 ? Double(doneItems) / Double(totalItems) : 0
    }
}

struct TransferReport: Sendable {
    var created = 0, replaced = 0, skipped = 0
    var bytes: Int64 = 0
    var issues: [Issue] = []
    var cancelled = false
}

/// Carries out a plan. Rules it never breaks:
/// 1. New data is first written next to the destination under a temporary name and only a complete,
///    checked file takes the final name. An interrupted copy leaves the previous version untouched.
/// 2. A file is replaced only if it is still exactly the one seen while planning.
/// 3. Items that exist only at the destination are never touched.
/// 4. When moving between volumes, the original is removed only after a byte-for-byte comparison.
struct TransferEngine {
    /// Where replaced versions go on drives without a Trash, such as network ones.
    static let archiveFolder = "Dwupanel – poprzednie wersje"

    private struct Failure: Error { let reason: Issue.Reason; var path: String? = nil }

    let plan: TransferPlan
    let options: TransferOptions
    let token: CancelToken
    let onProgress: (TransferProgress) -> Void

    private var report = TransferReport()
    private var progress = TransferProgress()
    /// One dated subfolder per operation.
    private let stamp: String = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return f.string(from: .now)
    }()

    static func run(_ plan: TransferPlan, options: TransferOptions, token: CancelToken = CancelToken(),
                    onProgress: @escaping (TransferProgress) -> Void = { _ in }) -> TransferReport {
        var engine = TransferEngine(plan: plan, options: options, token: token, onProgress: onProgress)
        return engine.execute()
    }

    private init(plan: TransferPlan, options: TransferOptions, token: CancelToken,
                 onProgress: @escaping (TransferProgress) -> Void) {
        self.plan = plan
        self.options = options
        self.token = token
        self.onProgress = onProgress
    }

    private mutating func execute() -> TransferReport {
        let summary = plan.summary(options.policy)
        progress.totalItems = summary.create + summary.replace
        progress.totalBytes = summary.bytes
        report.issues = plan.issues

        var createdFolders: [PlanFolder] = []
        for folder in plan.folders {
            if token.isCancelled { break }
            do {
                try Sys.makeDirectory(folder.target)
                createdFolders.append(folder)
            } catch let error as PosixError where error.code == EEXIST {
                if (try? Sys.info(folder.target))??.kind != .directory {
                    report.issues.append(Issue(path: folder.target, reason: .targetAppeared))
                }
            } catch {
                report.issues.append(Issue(path: folder.target, reason: Self.reason(error)))
            }
        }

        for item in plan.items {
            if token.isCancelled { break }
            let action = item.action(options.policy)
            guard action != .skip else { report.skipped += 1; continue }
            progress.current = item.name
            onProgress(progress)
            let before = progress.doneBytes
            do {
                try perform(item, action)
                if action == .replace { report.replaced += 1 } else { report.created += 1 }
                report.bytes += item.size
            } catch is CancellationError {
                break
            } catch {
                report.issues.append(Issue(path: (error as? Failure)?.path ?? item.source, reason: Self.reason(error)))
            }
            progress.doneBytes = before + item.size
            progress.doneItems += 1
            onProgress(progress)
        }

        // Deepest first, so that adding files does not change the dates again.
        for folder in createdFolders.reversed() where (try? Sys.info(folder.source))??.kind == .directory {
            Sys.copyDirectoryMetadata(folder.source, folder.target)
        }
        if plan.kind == .move, !token.isCancelled { removeEmptiedFolders() }
        report.cancelled = token.isCancelled
        return report
    }

    private static func reason(_ error: Error) -> Issue.Reason {
        switch error {
        case let failure as Failure: failure.reason
        case let posix as PosixError where posix.code == EEXIST: .targetAppeared
        case let posix as PosixError: .system(posix.code)
        default: .system(Int32((error as NSError).domain == NSPOSIXErrorDomain ? (error as NSError).code : Int(EIO)))
        }
    }

    // MARK: One item

    private mutating func perform(_ item: PlanItem, _ action: PlannedAction) throws {
        guard let now = try Sys.info(item.source), now.looksUnchanged(since: item.sourceInfo) else {
            throw Failure(reason: .sourceChanged)
        }
        var target = item.target
        switch action {
        case .skip: return
        case .createRenamed: target = try freeName(for: item.target)
        case .create:
            if try Sys.info(target) != nil { throw Failure(reason: .targetAppeared, path: target) }
        case .replace:
            guard let planned = item.targetInfo, let current = try Sys.info(target),
                  current.looksUnchanged(since: planned) else {
                throw Failure(reason: .targetChanged, path: target)
            }
            // Replacing a package drops what was inside it, so the old one must be recoverable.
            if item.isBundle && !keepsOld { throw Failure(reason: .bundleNeedsTrash, path: target) }
        }

        let parentDevice = try Sys.info(target.parentPath, followLinks: true)?.device
        if plan.kind == .move, now.device == parentDevice {
            if action == .replace {
                try commitReplacing(new: item.source, target: target)
            } else {
                try Sys.renameExclusive(item.source, target)
            }
            return
        }

        try copyInPlace(item, to: target, replacing: action == .replace)
        if plan.kind == .move { try removeOriginal(item) }
    }

    private var keepsOld: Bool { options.keepReplacedInTrash }

    private mutating func copyInPlace(_ item: PlanItem, to target: String, replacing: Bool) throws {
        // A private folder lets the temporary file carry its real name, so the old version
        // also has its proper name in the Trash after the swap.
        let tag = Planner.partialPrefix + UUID().uuidString.prefix(8).lowercased()
        let staging = target.parentPath.appendingPath(tag)
        let temporary: String
        if replacing {
            try Sys.makeDirectory(staging)
            temporary = staging.appendingPath(target.fileName)
        } else {
            temporary = staging + ".part"
        }
        defer {
            // Only ever removes our own unfinished copy: after a successful commit nothing is left here.
            if !replacing {
                try? FileManager.default.removeItem(atPath: temporary)
            } else {
                rmdir(staging)
            }
        }
        var committed = false
        var holdsOldVersion = false
        defer { if replacing && !committed && !holdsOldVersion { discardUnfinished(temporary) } }

        var written: Int64 = 0
        let base = progress, report = onProgress
        var last = Date.distantPast
        try Sys.copy(item.source, temporary, recursive: item.isBundle, token: token) { delta in
            written += delta
            guard Date.now.timeIntervalSince(last) > 0.05 else { return }
            last = .now
            var p = base
            p.doneBytes += min(written, item.size)
            report(p)
        }

        guard let copied = try Sys.info(temporary), copied.kind == item.sourceInfo.kind,
              copied.kind == .directory || copied.size == item.sourceInfo.size else {
            throw Failure(reason: .verificationFailed)
        }
        if copied.kind == .file { try Sys.flush(temporary) }
        if options.verify || plan.kind == .move {
            guard try Sys.contentsEqual(item.source, temporary, token: token) else {
                throw Failure(reason: .verificationFailed)
            }
        }
        guard let after = try Sys.info(item.source), after.looksUnchanged(since: item.sourceInfo) else {
            throw Failure(reason: .sourceChanged)
        }
        // A locked file (Finder: Get Info > Locked) cannot be renamed; lock it again afterwards.
        let locked = copied.flags & Sys.lockFlags != 0
        if locked { lchflags(temporary, copied.flags & ~Sys.lockFlags) }

        if replacing {
            do { try commitReplacing(new: temporary, target: target) } catch {
                if let failure = error as? Failure, failure.reason == .oldVersionKeptAside { holdsOldVersion = true }
                throw error
            }
        } else {
            try Sys.renameExclusive(temporary, target)
        }
        committed = true
        if locked { lchflags(target, copied.flags) }
    }

    private func discardUnfinished(_ path: String) {
        guard let info = try? Sys.info(path) else { return }
        if info.flags & Sys.lockFlags != 0 { lchflags(path, info.flags & ~Sys.lockFlags) }
        try? FileManager.default.removeItem(atPath: path)
    }

    /// Puts `new` in place of `target`. On any error the previous `target` is back where it was.
    private func commitReplacing(new: String, target: String) throws {
        guard keepsOld else {
            try Sys.replace(new, target)
            return
        }
        if try Sys.swap(new, target) {
            // `new` now holds the previous version.
            do { try putAside(new, replacedAt: target) } catch {
                guard (try? Sys.swap(new, target)) == true else {
                    throw Failure(reason: .oldVersionKeptAside, path: new)
                }
                throw Failure(reason: .trashFailed, path: target)
            }
            return
        }
        // Volumes without an atomic swap (exFAT, some network drives).
        let aside = target.parentPath.appendingPath(Planner.partialPrefix + UUID().uuidString.prefix(8).lowercased())
        try Sys.makeDirectory(aside)
        defer { rmdir(aside) }
        let old = aside.appendingPath(target.fileName)
        try Sys.renameExclusive(target, old)
        do { try Sys.renameExclusive(new, target) } catch {
            do { try Sys.renameExclusive(old, target) } catch {
                throw Failure(reason: .oldVersionKeptAside, path: old)
            }
            throw error
        }
        do { try putAside(old, replacedAt: target) } catch {
            do {
                try Sys.renameExclusive(target, new)
                try Sys.renameExclusive(old, target)
            } catch { throw Failure(reason: .oldVersionKeptAside, path: old) }
            throw Failure(reason: .trashFailed, path: target)
        }
    }

    private func putAside(_ path: String, replacedAt target: String) throws {
        if plan.targetHasTrash {
            try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
            return
        }
        let root = plan.destination.hasSuffix("/") ? plan.destination : plan.destination + "/"
        let relative = target.hasPrefix(root) ? String(target.dropFirst(root.count)) : target.fileName
        let kept = plan.destination.appendingPath(Self.archiveFolder).appendingPath(stamp).appendingPath(relative)
        try FileManager.default.createDirectory(atPath: kept.parentPath, withIntermediateDirectories: true)
        try Sys.renameExclusive(path, try Sys.info(kept) == nil ? kept : freeName(for: kept))
    }

    private func freeName(for path: String) throws -> String {
        let name = path.fileName as NSString
        let ext = name.pathExtension, stem = name.deletingPathExtension
        for n in 2...9999 {
            let candidate = path.parentPath.appendingPath(ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)")
            if try Sys.info(candidate) == nil { return candidate }
        }
        throw PosixError(code: EEXIST)
    }

    // MARK: Moving

    private func removeOriginal(_ item: PlanItem) throws {
        guard let now = try Sys.info(item.source), now.looksUnchanged(since: item.sourceInfo) else {
            throw Failure(reason: .sourceKept)
        }
        do { try FileManager.default.removeItem(atPath: item.source) } catch {
            throw Failure(reason: .sourceKept)
        }
    }

    /// Removes source folders that became empty. `rmdir` refuses to remove anything that has content.
    private func removeEmptiedFolders() {
        for folder in plan.folders.reversed() {
            guard let names = try? Sys.list(folder.source) else { continue }
            let leftovers = names.filter { $0 != ".DS_Store" && !$0.hasPrefix("._") }
            guard leftovers.isEmpty, !names.contains(where: { $0.hasPrefix("._") && $0 != "._.DS_Store" }) else { continue }
            for junk in names { unlink(folder.source.appendingPath(junk)) }
            rmdir(folder.source)
        }
    }
}
