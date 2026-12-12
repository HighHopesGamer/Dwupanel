import SwiftUI

struct PromptSheet: View {
    let prompt: Prompt
    let app: AppModel
    @State private var text = ""
    @State private var error: String?
    @FocusState private var isFocused: Bool
    private let loc = Localizer.shared

    @State private var includesFolders = true
    private var title: String { loc(prompt.key) }
    private var isPassword: Bool { if case .password = prompt.purpose { true } else { false } }
    private var isMask: Bool { if case .mark = prompt.purpose { true } else { false } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title3.weight(.semibold))
            Group {
                if isPassword { SecureField(title, text: $text) } else { TextField(title, text: $text) }
            }
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .focused($isFocused)
            .onSubmit(submit)
            if isMask {
                Text(loc("mask.info")).font(.callout).foregroundStyle(.secondary)
                Toggle(loc("mask.folders"), isOn: $includesFolders)
            }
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
            let entry: FileEntry
            switch prompt.purpose {
            case .rename(let e), .duplicate(let e), .symlink(let e): entry = e
            default: return
            }
            guard !entry.isFolder else { return }
            let stem = (entry.path.fileName as NSString).deletingPathExtension
            DispatchQueue.main.async {
                (NSApp.keyWindow?.firstResponder as? NSTextView)?.setSelectedRange(NSRange(location: 0, length: (stem as NSString).length))
            }
        }
    }

    private func submit() { error = app.submit(prompt, text: text, includesFolders: includesFolders) }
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
            ScrollView {
                let actions = ([Action.marking] + Action.files + Action.view + [Action.places]).flatMap { $0 }.filter { !$0.shortcutText.isEmpty }
                LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], alignment: .leading, spacing: 4) {
                    ForEach(actions) { action in
                        HStack(spacing: 8) {
                            Text(verbatim: action.shortcutText).fontWeight(.semibold).foregroundStyle(Color("AccentColor")).frame(width: 52, alignment: .leading)
                            Text(loc(action.titleKey)).lineLimit(1)
                        }
                    }
                }
                .font(.callout)
            }
            .frame(height: 150)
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
        .frame(width: 680)
        .onExitCommand(perform: close)
    }
}
