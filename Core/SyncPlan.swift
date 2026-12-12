import Foundation

/// Two-way comparison of folders. Synchronising only ever adds or updates files; it never deletes.
struct SyncPlan: Sendable {
    enum Direction: Sendable { case toRight, toLeft }
    struct Row: Identifiable, Sendable {
        let id: Int
        let name: String
        let direction: Direction?   // nil: same date but different size, or file versus folder; left for the user
        let left: FileInfo?
        let right: FileInfo?
        let size: Int64
        fileprivate let itemID: Int
    }

    let toRight: TransferPlan
    let toLeft: TransferPlan
    private(set) var rows: [Row] = []
    let sameCount: Int

    /// Service folders of macOS and network drives that nobody wants to synchronise.
    private static let ignored: Set<String> = [".DS_Store", ".Trashes", ".Spotlight-V100", ".fseventsd", ".TemporaryItems", "@eaDir", "#recycle",
                                               ".DocumentRevisions-V100", TransferEngine.archiveFolder]

    static func make(left: String, right: String, token: CancelToken = CancelToken(),
                     onProgress: @escaping (Int) -> Void = { _ in }) throws -> SyncPlan {
        func children(_ path: String) throws -> [String] {
            // Also not the unfinished files of an operation that still runs in the background.
            let names = try Sys.list(path), all = Set(names)
            return names.filter { !ignored.contains($0) && !$0.hasPrefix(Planner.partialPrefix) && !Planner.isIgnored($0, siblings: all) }.map { path.appendingPath($0) }
        }
        let toRight = try Planner.makePlan(sources: try children(left), destination: right, kind: .copy, ignored: ignored, token: token, onProgress: onProgress)
        let toLeft = try Planner.makePlan(sources: try children(right), destination: left, kind: .copy, ignored: ignored, token: token, onProgress: onProgress)
        return SyncPlan(toRight: toRight, toLeft: toLeft)
    }

    private init(toRight: TransferPlan, toLeft: TransferPlan) {
        self.toRight = toRight
        self.toLeft = toLeft
        sameCount = toRight.count(.same)
        func add(_ item: PlanItem, _ direction: Direction?) {
            let mirrored = direction == .toLeft
            rows.append(Row(id: rows.count, name: item.name, direction: direction,
                            left: mirrored ? item.targetInfo : item.sourceInfo, right: mirrored ? item.sourceInfo : item.targetInfo,
                            size: item.size, itemID: item.id))
        }
        for item in toRight.items {
            switch item.relation {
            case .missing, .newer: add(item, .toRight)
            case .sameDateOtherSize, .typeMismatch: add(item, nil)
            case .older, .same: break
            }
        }
        for item in toLeft.items where item.relation == .missing || item.relation == .newer { add(item, .toLeft) }
        rows.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The part of one direction's plan that covers the chosen rows.
    func plan(_ direction: Direction, rows chosen: Set<Int>) -> TransferPlan {
        let ids = Set(rows.filter { $0.direction == direction && chosen.contains($0.id) }.map(\.itemID))
        return (direction == .toRight ? toRight : toLeft).limited(to: ids)
    }
}

extension TransferPlan {
    func limited(to ids: Set<Int>) -> TransferPlan {
        var copy = self
        copy.items = items.filter { ids.contains($0.id) }
        var needed: Set<String> = []
        for item in copy.items {
            var parent = item.target.parentPath
            while parent.count >= destination.count, needed.insert(parent).inserted, parent != "/" { parent = parent.parentPath }
        }
        copy.folders = folders.filter { needed.contains($0.target) }
        return copy
    }
}
