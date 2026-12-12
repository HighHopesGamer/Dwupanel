import AppKit
import SwiftUI

/// Common frame of the tool windows: title, content, buttons.
private struct ToolFrame<Content: View>: View {
    let title: String
    let width: CGFloat
    let action: String
    var isEnabled = true
    let cancel: () -> Void
    let run: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.title3.weight(.semibold)).lineLimit(1).truncationMode(.middle)
            content
            HStack {
                Spacer()
                Button(Localizer.shared("button.cancel"), action: cancel).keyboardShortcut(.cancelAction)
                Button(action, action: run).keyboardShortcut(.defaultAction).disabled(!isEnabled)
            }
        }
        .padding(20)
        .frame(width: width)
    }
}

struct WorkSheet: View {
    let work: Work
    let app: AppModel
    private let loc = Localizer.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(work.title).font(.title3.weight(.semibold)).lineLimit(1).truncationMode(.middle)
            if work.isRunning {
                ProgressDetails(fraction: work.fraction, current: work.detail, done: work.done, total: work.total, unit: work.unit,
                                started: work.started, isPaused: work.isPaused)
            } else {
                let isFine = work.issues.isEmpty && !work.isFailed
                Label(work.isFailed ? work.outcome : loc(isFine ? "report.done" : "report.issues") + (work.outcome.isEmpty ? "" : " · " + work.outcome),
                      systemImage: isFine ? "checkmark.circle" : "exclamationmark.triangle")
                    .fixedSize(horizontal: false, vertical: true)
                if !work.issues.isEmpty { IssueList(issues: work.issues) }
            }
            HStack {
                Spacer()
                if work.isRunning {
                    Button(loc("button.background")) { app.sendToBackground(work) }
                    Button(loc(work.isPaused ? "button.resume" : "button.pause")) { work.isPaused.toggle() }
                    Button(loc("button.stop")) { work.cancel() }.keyboardShortcut(.cancelAction)
                } else {
                    Button(loc("button.close"), action: app.closeSheet).keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 480)
        .interactiveDismissDisabled()
    }
}

// MARK: Packing

struct PackSheet: View {
    let sources: [String]
    let app: AppModel
    @State private var name = ""
    @State private var format = ArchiveFormat.zip
    @State private var password = ""
    @FocusState private var isFocused: Bool
    private let loc = Localizer.shared

    private var folder: String { app.other.isArchive ? app.active.path : app.other.path }
    private var target: String { folder.appendingPath(name + "." + format.suffix) }
    private var exists: Bool { !name.isEmpty && (try? Sys.info(target)) != .some(nil) }

    var body: some View {
        ToolFrame(title: loc("act.pack"), width: 460, action: loc("act.pack"), isEnabled: !name.isEmpty && !name.contains("/") && !exists,
                  cancel: app.closeSheet, run: { app.pack(sources, to: target, format: format, password: format.allowsPassword ? password : nil) }) {
            Text(loc("pack.count", sources.count)).foregroundStyle(.secondary)
            Form {
                TextField(loc("col.name"), text: $name).focused($isFocused)
                Picker(loc("pack.format"), selection: $format) {
                    ForEach(ArchiveFormat.allCases, id: \.self) { Text(verbatim: $0.suffix).tag($0) }
                }
                .pickerStyle(.segmented)
                if format.allowsPassword { SecureField(loc("pack.password"), text: $password) }
            }
            Label(target, systemImage: "arrow.right").font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            if exists { Label(loc("issue.exists"), systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
        }
        .onAppear {
            name = sources.count == 1 ? (sources[0].fileName as NSString).deletingPathExtension : app.active.path.fileName
            isFocused = true
        }
    }
}

struct SplitSheet: View {
    let path: String
    let app: AppModel
    @State private var megabytes = 100
    private let loc = Localizer.shared

    var body: some View {
        let size = (try? Sys.info(path))??.size ?? 0, part = Int64(max(megabytes, 1)) * 1_000_000
        let count = (size + part - 1) / part
        ToolFrame(title: loc("act.split") + ": " + path.fileName, width: 420, action: loc("act.split"), isEnabled: megabytes > 0 && (2...999).contains(count),
                  cancel: app.closeSheet, run: { app.split(path, size: part) }) {
            Form { TextField(loc("split.size"), value: $megabytes, format: .number) }
            Text(loc("split.parts", loc.bytes(size), Int(count))).foregroundStyle(.secondary)
        }
    }
}

struct ChecksumSheet: View {
    let sources: [String]
    let app: AppModel
    @State private var kind = ChecksumKind.sha256
    private let loc = Localizer.shared

    var body: some View {
        let name = sources.count == 1 ? sources[0].fileName : app.active.path.fileName
        // The list must lie next to the files, because its paths are relative.
        let target = sources[0].parentPath.appendingPath(name + "." + kind.suffix)
        let exists = (try? Sys.info(target)) != .some(nil)
        ToolFrame(title: loc("act.createChecksums"), width: 440, action: loc("button.create"), isEnabled: !exists,
                  cancel: app.closeSheet, run: { app.createChecksums(sources, to: target, kind: kind) }) {
            Picker(loc("checksum.kind"), selection: $kind) { ForEach(ChecksumKind.allCases, id: \.self) { Text(verbatim: $0.title).tag($0) } }
                .pickerStyle(.segmented)
            Label(target, systemImage: "arrow.right").font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            if exists { Label(loc("issue.exists"), systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
        }
    }
}

// MARK: Multi-rename

struct MultiRenameSheet: View {
    let entries: [FileEntry]
    let app: AppModel
    @State private var rule = RenameRule()
    @State private var changes: [MultiRename.Change] = []
    @State private var problems: [String: MultiRename.Problem] = [:]
    @State private var error: String?
    private let loc = Localizer.shared

    var body: some View {
        let work = changes.filter { $0.from != $0.to }
        ToolFrame(title: loc("act.multiRename"), width: 760, action: loc("cmd.rename"), isEnabled: !work.isEmpty && problems.isEmpty,
                  cancel: app.closeSheet, run: run) {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text(loc("rename.name"))
                    TextField(loc("rename.name"), text: $rule.name)
                    Text(loc("rename.ext"))
                    TextField(loc("rename.ext"), text: $rule.ext)
                }
                GridRow {
                    Text(loc("rename.find"))
                    TextField(loc("rename.find"), text: $rule.find)
                    Text(loc("rename.replace"))
                    TextField(loc("rename.replace"), text: $rule.replace)
                }
            }
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            HStack(spacing: 14) {
                Stepper(loc("rename.start", rule.start), value: $rule.start, in: 0...99999)
                Stepper(loc("rename.step", rule.step), value: $rule.step, in: 1...1000)
                Stepper(loc("rename.digits", rule.digits), value: $rule.digits, in: 1...8)
                Picker(loc("rename.case"), selection: $rule.letterCase) {
                    ForEach(RenameRule.LetterCase.allCases, id: \.self) { Text(loc("case.\($0.rawValue)")).tag($0) }
                }
                Toggle(loc("rename.regex"), isOn: $rule.isRegex)
            }
            Text(loc("rename.tags")).font(.caption).foregroundStyle(.secondary)
            List(changes, id: \.from) { change in
                HStack {
                    Text(change.from.fileName).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: problems[change.from] == nil ? "arrow.right" : "exclamationmark.triangle")
                    Text(change.to.fileName)
                        .foregroundStyle(problems[change.from] == nil ? AnyShapeStyle(.primary) : AnyShapeStyle(.red))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .lineLimit(1).truncationMode(.middle)
                .help(problems[change.from].map { loc("rename.\($0)") } ?? change.to.fileName)
            }
            .listStyle(.bordered)
            .clipShape(.rect(cornerRadius: 8))
            .frame(height: 230)
            if let problem = changes.lazy.compactMap({ problems[$0.from] }).first {
                Label(loc("rename.\(problem)"), systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            }
            if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
        }
        .task(id: rule) {
            let rule = rule, entries = entries
            let result = await Task.detached {
                let changes = entries.enumerated().map { i, e in
                    MultiRename.Change(from: e.path, to: e.path.parentPath.appendingPath(rule.apply(to: e.path, index: i, modified: e.modified, isFolder: e.isFolder)))
                }
                return (changes, MultiRename.problems(changes))
            }.value
            guard !Task.isCancelled else { return }
            (changes, problems) = result
        }
    }

    private func run() {
        do {
            try MultiRename.perform(changes)
            app.active.finishMarks()
            app.closeSheet()
            app.refreshBoth()
        } catch { self.error = TransferModel.text(error) }
    }
}

// MARK: Properties

struct PropertiesSheet: View {
    let entries: [FileEntry]
    let app: AppModel
    @State private var old: FileAttributes?
    @State private var new = FileAttributes(modified: .now, permissions: 0, isLocked: false, isHidden: false)
    @State private var total: (bytes: Int64, files: Int, folders: Int)?
    @State private var error: String?
    private let loc = Localizer.shared

    var body: some View {
        ToolFrame(title: entries.count == 1 ? entries[0].name : loc("status.items", entries.count), width: 520, action: loc("button.save"),
                  isEnabled: old != nil && old != new, cancel: app.closeSheet, run: save) {
            if let total {
                Text(loc("properties.size", loc.bytes(total.bytes), total.files, total.folders)).foregroundStyle(.secondary)
            } else { ProgressView().controlSize(.small) }
            Form {
                DatePicker(loc("col.date"), selection: $new.modified, displayedComponents: [.date, .hourAndMinute])
                Toggle(loc("properties.locked"), isOn: $new.isLocked)
                Toggle(loc("properties.hidden"), isOn: $new.isHidden)
                LabeledContent(loc("properties.permissions")) {
                    Grid(horizontalSpacing: 14) {
                        ForEach([6, 3, 0], id: \.self) { shift in
                            GridRow {
                                Text(loc("permissions.\(shift)")).gridColumnAlignment(.leading)
                                ForEach([4, 2, 1], id: \.self) { bit in
                                    Toggle(loc("permissions.bit\(bit)"), isOn: permission(bit << shift))
                                }
                            }
                        }
                    }
                    .toggleStyle(.checkbox)
                }
            }
            if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
        }
        .task {
            do {
                let first = try FileAttributes.read(entries[0].path)
                old = first
                new = first
            } catch { self.error = TransferModel.text(error) }
            let paths = entries.map(\.path), token = CancelToken()
            total = await withTaskCancellationHandler {
                await Task.detached {
                    paths.reduce(into: (Int64(0), 0, 0)) { sum, path in
                        guard let one = try? FolderSize.measure(path, token: token) else { return }
                        sum = (sum.0 + one.bytes, sum.1 + one.files, sum.2 + one.folders)
                    }
                }.value
            } onCancel: { token.cancel() }
        }
    }

    private func permission(_ bit: Int) -> Binding<Bool> {
        Binding { new.permissions & bit != 0 } set: { new.permissions = $0 ? new.permissions | bit : new.permissions & ~bit }
    }

    /// Only what was changed here is applied to the other items.
    private func save() {
        guard let old else { return }
        do {
            for entry in entries {
                let mine = try FileAttributes.read(entry.path)
                var wanted = mine
                if new.modified != old.modified { wanted.modified = new.modified }
                if new.permissions != old.permissions { wanted.permissions = new.permissions }
                if new.isLocked != old.isLocked { wanted.isLocked = new.isLocked }
                if new.isHidden != old.isHidden { wanted.isHidden = new.isHidden }
                try wanted.apply(to: entry.path, changedFrom: mine)
            }
            app.closeSheet()
            app.refreshBoth()
        } catch { self.error = TransferModel.text(error) }
    }
}

// MARK: Synchronising

struct SyncSheet: View {
    let left: String
    let right: String
    let app: AppModel
    @State private var plan: SyncPlan?
    @State private var chosen: Set<Int> = []
    @State private var failure: String?
    private let loc = Localizer.shared

    var body: some View {
        let count = chosen.count
        ToolFrame(title: loc("act.sync"), width: 780, action: loc("sync.run", count), isEnabled: count > 0, cancel: app.closeSheet, run: run) {
            HStack {
                Text(left).frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "arrow.left.arrow.right")
                Text(right).frame(maxWidth: .infinity, alignment: .trailing)
            }
            .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            if let plan {
                HStack {
                    toggle(plan, .toRight, "sync.toRight", "arrow.right")
                    toggle(plan, .toLeft, "sync.toLeft", "arrow.left")
                    Spacer()
                    Text(loc("plan.same", plan.sameCount)).foregroundStyle(.secondary)
                }
                List(plan.rows) { row in
                    HStack(spacing: 10) {
                        Toggle(row.name, isOn: binding(row.id)).labelsHidden().disabled(row.direction == nil)
                        Text(row.name).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                        Text(date(row.left)).frame(width: 125, alignment: .trailing)
                        Image(systemName: row.direction == .toRight ? "arrow.right" : row.direction == .toLeft ? "arrow.left" : "questionmark")
                            .foregroundStyle(Color("AccentColor")).frame(width: 18)
                        Text(date(row.right)).frame(width: 125, alignment: .leading)
                    }
                    .monospacedDigit()
                    .help(row.direction == nil ? loc("sync.unclear") : row.name)
                }
                .listStyle(.bordered)
                .clipShape(.rect(cornerRadius: 8))
                .frame(height: 300)
                .overlay { if plan.rows.isEmpty { Text(loc("plan.nothing")).foregroundStyle(.secondary) } }
                let issues = plan.toRight.issues.count + plan.toLeft.issues.count
                if issues > 0 { Label(loc("plan.issues", issues), systemImage: "exclamationmark.triangle") }
                if plan.rows.contains(where: { $0.direction == nil }) { Text(loc("sync.unclear")).font(.callout).foregroundStyle(.secondary) }
                Label(loc("sync.safe"), systemImage: "checkmark.shield").font(.callout).foregroundStyle(.secondary)
            } else if let failure {
                Label(failure, systemImage: "exclamationmark.triangle")
            } else {
                HStack { ProgressView().controlSize(.small); Text(loc("plan.scanning")) }.padding(.vertical, 30)
            }
        }
        .task {
            let left = left, right = right, token = CancelToken()
            let result = await withTaskCancellationHandler {
                await Task.detached(priority: .userInitiated) { Result { try SyncPlan.make(left: left, right: right, token: token) } }.value
            } onCancel: { token.cancel() }
            switch result {
            case .success(let value):
                plan = value
                chosen = Set(value.rows.filter { $0.direction != nil }.map(\.id))
            case .failure(let error): failure = TransferModel.text(error)
            }
        }
    }

    private func date(_ info: FileInfo?) -> String { info.map { loc.date(Date(timeIntervalSince1970: $0.modified)) } ?? "—" }

    private func binding(_ id: Int) -> Binding<Bool> {
        Binding { chosen.contains(id) } set: { if $0 { chosen.insert(id) } else { chosen.remove(id) } }
    }

    private func toggle(_ plan: SyncPlan, _ direction: SyncPlan.Direction, _ key: String, _ symbol: String) -> some View {
        let ids = Set(plan.rows.filter { $0.direction == direction }.map(\.id))
        return Toggle(isOn: Binding { !ids.isEmpty && ids.isSubset(of: chosen) } set: { if $0 { chosen.formUnion(ids) } else { chosen.subtract(ids) } }) {
            Label(loc(key, ids.count), systemImage: symbol)
        }
        .disabled(ids.isEmpty)
    }

    private func run() {
        guard let plan else { return }
        let parts = [plan.plan(.toRight, rows: chosen), plan.plan(.toLeft, rows: chosen)].filter { !$0.items.isEmpty }
        if parts.contains(where: { $0.lacksSpace(.onlyNewer) }) { failure = loc("issue.noSpace"); self.plan = nil; return }
        app.synchronize(parts, title: loc("act.sync"))
    }
}

// MARK: Comparing contents and viewing bytes

struct ComparisonSheet: View {
    let left: String
    let right: String
    let close: () -> Void
    @State private var result: FileComparison?
    @State private var failure: String?
    private let loc = Localizer.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(loc("act.compareFiles")).font(.title3.weight(.semibold))
            HStack {
                Text(left).frame(maxWidth: .infinity, alignment: .leading)
                Text(right).frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            switch result {
            case nil:
                if let failure { Label(failure, systemImage: "exclamationmark.triangle") } else { ProgressView().controlSize(.small) }
            case .identical: Label(loc("comparison.identical"), systemImage: "checkmark.circle").padding(.vertical, 20)
            case .binary(let offset): Label(loc("comparison.binary", Int(offset)), systemImage: "exclamationmark.triangle").padding(.vertical, 20)
            case .text(let lines):
                Text(loc("comparison.text", lines.count(where: \.isChanged))).font(.callout)
                List(lines.indices, id: \.self) { i in
                    HStack(alignment: .top) {
                        Text(lines[i].left ?? "").frame(maxWidth: .infinity, alignment: .leading)
                        Text(lines[i].right ?? "").frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.system(size: 11.5, design: .monospaced))
                    .listRowBackground(lines[i].isChanged ? Color("Selection") : .clear)
                    .listRowSeparator(.hidden)
                }
                .listStyle(.plain)
                .frame(height: 400)
            }
            HStack { Spacer(); Button(loc("button.close"), action: close).keyboardShortcut(.defaultAction) }
        }
        .padding(20)
        .frame(width: 840)
        .task {
            let left = left, right = right, token = CancelToken()
            let outcome = await withTaskCancellationHandler {
                await Task.detached { Result { try FileComparison.compare(left, right, token: token) } }.value
            } onCancel: { token.cancel() }
            switch outcome {
            case .success(let value): result = value
            case .failure(let error): failure = TransferModel.text(error)
            }
        }
    }
}

struct HexSheet: View {
    let path: String
    let close: () -> Void
    @State private var page: Int64 = 0
    @State private var text = ""
    private static let pageSize: Int64 = 4096
    private let loc = Localizer.shared

    var body: some View {
        let size = (try? Sys.info(path, followLinks: true))??.size ?? 0
        let pages = max(1, (size + Self.pageSize - 1) / Self.pageSize)
        VStack(alignment: .leading, spacing: 12) {
            Text(path.fileName).font(.title3.weight(.semibold)).lineLimit(1)
            ScrollView { Text(text).font(.system(size: 11.5, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                .frame(height: 420)
            HStack {
                Button(loc("nav.back"), systemImage: "chevron.left") { page -= 1 }.disabled(page == 0)
                Text(verbatim: "\(page + 1) / \(pages)").monospacedDigit()
                Button(loc("nav.forward"), systemImage: "chevron.right") { page += 1 }.disabled(page + 1 >= pages)
                Spacer()
                Button(loc("button.close"), action: close).keyboardShortcut(.defaultAction)
            }
            .labelStyle(.iconOnly)
        }
        .padding(20)
        .frame(width: 640)
        .task(id: page) { text = Self.dump(path, at: page * Self.pageSize) }
    }

    private static func dump(_ path: String, at offset: Int64) -> String {
        guard let file = FileHandle(forReadingAtPath: path) else { return Localizer.shared("issue.permission") }
        defer { try? file.close() }
        try? file.seek(toOffset: UInt64(offset))
        let bytes = [UInt8]((try? file.read(upToCount: Int(pageSize))) ?? Data())
        return stride(from: 0, to: bytes.count, by: 16).map { start in
            let row = bytes[start..<min(start + 16, bytes.count)]
            let hex = row.map { String(format: "%02x", $0) }.joined(separator: " ").padding(toLength: 48, withPad: " ", startingAt: 0)
            let plain = String(row.map { (32...126).contains($0) ? Character(UnicodeScalar($0)) : "." })
            return String(format: "%08llx  ", offset + Int64(start)) + hex + "  " + plain
        }.joined(separator: "\n")
    }
}

// MARK: Searching

struct SearchSheet: View {
    let root: String
    let app: AppModel
    private enum Age: Int, CaseIterable { case any = 0, day = 1, week = 7, month = 31, year = 366 }
    private struct Request: Equatable { var query: SearchQuery; var run: Int }

    @State private var query = SearchQuery()
    @State private var minMB = ""
    @State private var maxMB = ""
    @State private var age = Age.any
    @State private var hits: [String] = []
    @State private var chosen: String?
    @State private var isSearching = false
    @FocusState private var isFocused: Bool
    private let loc = Localizer.shared

    private var fullQuery: SearchQuery {
        func bytes(_ s: String) -> Int64? { Double(s.replacingOccurrences(of: ",", with: ".")).flatMap { $0 >= 0 && $0 < 1e9 ? Int64($0 * 1_000_000) : nil } }
        var q = query
        q.minBytes = bytes(minMB)
        q.maxBytes = bytes(maxMB)
        q.newerThanDays = age == .any ? nil : age.rawValue
        q.includeHidden = app.showHidden
        return q
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(loc("search.title", root == "/" ? "/" : root.fileName)).font(.title3.weight(.semibold)).lineLimit(1)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text(loc("search.mask"))
                    TextField(String("*.jpg;*.heic"), text: $query.mask).focused($isFocused).gridCellColumns(3)
                }
                GridRow {
                    Text(loc("search.text"))
                    TextField(loc("search.text"), text: $query.text, prompt: Text(verbatim: "")).gridCellColumns(3)
                }
                GridRow {
                    Text(loc("search.size"))
                    HStack {
                        TextField(loc("search.from"), text: $minMB).frame(width: 70)
                        Text(verbatim: "–")
                        TextField(loc("search.to"), text: $maxMB).frame(width: 70)
                    }
                    Picker(loc("search.age"), selection: $age) { ForEach(Age.allCases, id: \.self) { Text(loc("age.\($0)")).tag($0) } }
                    Toggle(loc("search.duplicates"), isOn: $query.onlyDuplicates)
                }
            }
            .textFieldStyle(.roundedBorder)
            List(hits, id: \.self, selection: $chosen) { path in
                Label {
                    Text(relative(path)).lineLimit(1).truncationMode(.middle)
                } icon: {
                    Image(nsImage: NSWorkspace.shared.icon(for: .init(filenameExtension: (path as NSString).pathExtension) ?? .data)).resizable().frame(width: 16, height: 16)
                }
            }
            .listStyle(.bordered)
            .clipShape(.rect(cornerRadius: 8))
            .frame(height: 260)
            HStack {
                if isSearching { ProgressView().controlSize(.small) }
                if !fullQuery.isEmpty { Text(loc("search.count", hits.count)).foregroundStyle(.secondary).font(.callout) }
                Spacer()
                Button(loc("button.cancel"), action: app.closeSheet).keyboardShortcut(.cancelAction)
                Button(loc("search.toPanel")) {
                    app.closeSheet()
                    app.active.show(.results(title: loc("search.results"), root: root, paths: hits))
                }
                .disabled(hits.isEmpty || isSearching)
                Button(loc("search.show"), action: show).keyboardShortcut(.defaultAction).disabled(hits.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 720)
        .onAppear { isFocused = true }
        .task(id: fullQuery) { await search(fullQuery) }
    }

    private func relative(_ path: String) -> String { String(path.dropFirst(root == "/" ? 1 : root.count + 1)) }

    private func show() {
        guard let path = chosen ?? hits.first else { return }
        app.closeSheet()
        app.active.go(to: path.parentPath, select: path)
    }

    private func search(_ query: SearchQuery) async {
        hits = []
        chosen = nil
        guard !query.isEmpty else { isSearching = false; return }
        isSearching = true
        do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
        let root = root, token = CancelToken()
        let found = await withTaskCancellationHandler {
            await Task.detached(priority: .userInitiated) { try? FileFinder.search(root, query, token: token) }.value
        } onCancel: { token.cancel() }
        guard !Task.isCancelled else { return }
        // Groups of duplicates stay together; everything else is sorted by name.
        hits = query.onlyDuplicates ? found ?? [] : (found ?? []).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        isSearching = false
    }
}

// MARK: Network

struct ConnectSheet: View {
    let app: AppModel
    private let drives = DriveModel.shared
    @State private var address = ""
    @State private var isConnecting = false
    @State private var error: String?
    @FocusState private var isFocused: Bool
    private let loc = Localizer.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(loc("act.connect")).font(.title3.weight(.semibold))
            TextField(String("smb://nas.local/zdjecia"), text: $address)
                .textFieldStyle(.roundedBorder).focused($isFocused).onSubmit(connect)
            Text(loc("connect.info")).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !drives.nearby.isEmpty {
                section("connect.nearby") {
                    ForEach(drives.nearby, id: \.self) { name in row(name, "server.rack") { open(host: name) } }
                }
            }
            if !drives.servers.isEmpty {
                section("connect.recent") {
                    ForEach(drives.servers, id: \.self) { server in
                        HStack {
                            row(server, "clock") { address = server; connect() }
                            Button(loc("connect.forget"), systemImage: "xmark") { drives.forget(server) }.labelStyle(.iconOnly).buttonStyle(.borderless)
                        }
                    }
                }
            }
            if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
            HStack {
                if isConnecting { ProgressView().controlSize(.small) }
                Spacer()
                Button(loc("button.cancel"), action: app.closeSheet).keyboardShortcut(.cancelAction)
                Button(loc("connect.run"), action: connect).keyboardShortcut(.defaultAction).disabled(address.isEmpty || isConnecting)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onAppear {
            isFocused = true
            drives.startBrowsing()
        }
        .onDisappear { drives.stopBrowsing() }
    }

    private func section(_ key: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(loc(key)).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }
    }

    private func row(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func open(host: String) {
        let name = host.addingPercentEncoding(withAllowedCharacters: .urlHostAllowed) ?? host
        if let url = URL(string: "smb://\(name)._smb._tcp.local") { hand(url) }
    }

    /// Without a share name macOS shows its own window for choosing one; the new drive then appears on the bar.
    private func hand(_ url: URL) {
        NSWorkspace.shared.open(url)
        app.closeSheet()
    }

    private func connect() {
        guard let url = DriveModel.address(address) else { error = loc("connect.badAddress"); return }
        guard url.path().count > 1 else { hand(url); return }
        error = nil
        isConnecting = true
        Task {
            let result = await drives.connect(url)
            isConnecting = false
            switch result {
            case .success(let path):
                app.closeSheet()
                app.active.go(to: path)
            // -128 and ECANCELED: the sign-in window was closed on purpose.
            case .failure(let e): if e.code != -128 && e.code != ECANCELED { error = loc("connect.failed", Int(e.code)) }
            }
        }
    }
}
