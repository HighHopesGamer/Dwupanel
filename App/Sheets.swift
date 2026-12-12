import SwiftUI

struct PromptSheet: View {
    let prompt: Prompt
    let app: AppModel
    @State private var text = ""
    @State private var error: String?
    @FocusState private var isFocused: Bool
    private let loc = Localizer.shared

    private var title: String {
        switch prompt.purpose {
        case .rename: loc("cmd.rename")
        case .newFolder: loc("cmd.newFolder")
        case .goTo: loc("nav.goto")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title3.weight(.semibold))
            TextField(title, text: $text)
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .focused($isFocused)
                .onSubmit(submit)
            if let error { Text(error).font(.callout).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button(loc("button.cancel"), action: app.closeSheet).keyboardShortcut(.cancelAction)
                Button(loc("button.ok"), action: submit).keyboardShortcut(.defaultAction).disabled(text.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear {
            text = prompt.initial
            isFocused = true
            // Like Finder: select the name without its extension.
            guard case .rename(let entry) = prompt.purpose, !entry.isFolder else { return }
            let stem = (entry.name as NSString).deletingPathExtension
            DispatchQueue.main.async {
                (NSApp.keyWindow?.firstResponder as? NSTextView)?.setSelectedRange(NSRange(location: 0, length: (stem as NSString).length))
            }
        }
    }

    private func submit() { error = app.submit(prompt, text: text) }
}

struct DeleteSheet: View {
    let deletion: Deletion
    let app: AppModel
    private let loc = Localizer.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(loc(deletion.permanent ? "delete.permanent" : "delete.trash", deletion.entries.count))
                .font(.title3.weight(.semibold))
            VStack(alignment: .leading, spacing: 3) {
                ForEach(deletion.entries.prefix(6)) { Text($0.name).lineLimit(1).truncationMode(.middle) }
                if deletion.entries.count > 6 { Text(loc("delete.more", deletion.entries.count - 6)) }
            }
            .foregroundStyle(.secondary)
            if deletion.permanent {
                Label(loc("delete.warning"), systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button(loc("button.cancel"), action: app.closeSheet).keyboardShortcut(.cancelAction)
                let delete = Button(loc(deletion.permanent ? "delete.confirmPermanent" : "delete.confirm"), role: .destructive) { app.confirm(deletion) }
                // Permanent deletion must be clicked on purpose, never confirmed by a stray Return.
                if deletion.permanent { delete } else { delete.keyboardShortcut(.defaultAction) }
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

struct MessageSheet: View {
    let title: String
    let issues: [Issue]
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: "exclamationmark.triangle").font(.headline)
                .fixedSize(horizontal: false, vertical: true)
            if !issues.isEmpty { IssueList(issues: issues) }
            HStack {
                Spacer()
                Button(Localizer.shared("button.close"), action: close).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}

struct SearchSheet: View {
    let root: String
    let app: AppModel
    private struct Hit: Identifiable, Hashable { let id: String; let relative: String }
    @State private var query = ""
    @State private var hits: [Hit] = []
    @State private var chosen: String?
    @State private var isSearching = false
    @FocusState private var isFocused: Bool
    private let loc = Localizer.shared
    private nonisolated static let limit = 1000

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(loc("search.title", root == "/" ? "/" : root.fileName)).font(.title3.weight(.semibold)).lineLimit(1)
            TextField(loc("search.prompt"), text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($isFocused)
                .onSubmit(show)
            List(hits, selection: $chosen) { hit in
                Label {
                    Text(hit.relative).lineLimit(1).truncationMode(.middle)
                } icon: {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: hit.id)).resizable().frame(width: 16, height: 16)
                }
            }
            .listStyle(.bordered)
            .clipShape(.rect(cornerRadius: 8))
            .frame(height: 280)
            HStack {
                if isSearching { ProgressView().controlSize(.small) }
                if !query.isEmpty { Text(loc("search.count", hits.count)).foregroundStyle(.secondary).font(.callout) }
                Spacer()
                Button(loc("button.cancel"), action: app.closeSheet).keyboardShortcut(.cancelAction)
                Button(loc("search.show"), action: show).keyboardShortcut(.defaultAction).disabled(hits.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 560)
        .onAppear { isFocused = true }
        .task(id: query) { await search() }
    }

    private func show() {
        guard let path = chosen ?? hits.first?.id else { return }
        app.closeSheet()
        app.active.go(to: path.parentPath, select: path)
    }

    private func search() async {
        hits = []
        chosen = nil
        guard !query.isEmpty else { isSearching = false; return }
        isSearching = true
        do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
        let root = root, query = query, hidden = app.showHidden
        let work = Task.detached(priority: .userInitiated) { () -> [Hit] in
            var found: [Hit] = []
            let options: FileManager.DirectoryEnumerationOptions = hidden ? [.skipsPackageDescendants] : [.skipsHiddenFiles, .skipsPackageDescendants]
            let walker = FileManager.default.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: nil, options: options)
            while let url = walker?.nextObject() as? URL {
                if Task.isCancelled || found.count >= Self.limit { break }
                guard url.lastPathComponent.localizedStandardContains(query) else { continue }
                let path = url.path(percentEncoded: false).trimmedSlash
                found.append(Hit(id: path, relative: String(path.dropFirst(root == "/" ? 1 : root.count + 1))))
            }
            return found.sorted { $0.relative.localizedStandardCompare($1.relative) == .orderedAscending }
        }
        let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        guard !Task.isCancelled else { return }
        hits = result
        isSearching = false
    }
}

struct HelpSheet: View {
    let close: () -> Void
    private let loc = Localizer.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(loc("help.title")).font(.title3.weight(.semibold))
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 5) {
                ForEach(Command.allCases) { command in
                    GridRow {
                        Text(verbatim: "F\(command.rawValue)").fontWeight(.semibold).foregroundStyle(Color("AccentColor"))
                        Text(loc(command.titleKey)).fontWeight(.medium)
                        Text(loc("help.\(command)")).foregroundStyle(.secondary)
                    }
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                Text(loc("help.keys"))
                Text(loc("help.fn"))
                Text(loc("help.safety"))
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(loc("button.close"), action: close).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 620)
        .onExitCommand(perform: close)
    }
}
