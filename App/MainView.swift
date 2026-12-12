import SwiftUI

struct MainView: View {
    @Bindable var app: AppModel
    private let loc = Localizer.shared

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                PanelView(panel: app.left, app: app)
                PanelView(panel: app.right, app: app)
            }
            .padding(.horizontal, 10)
            .padding(.top, 4)
            if !app.jobs.isEmpty { JobsBar(app: app) }
            FunctionBar(app: app)
        }
        .background(Color("Backdrop"))
        .toolbar {
            // Pushes the gear to the right corner.
            if #available(macOS 26, *) { ToolbarSpacer(.flexible) } else { ToolbarItem { Spacer() } }
            ToolbarItem { SettingsButton(app: app) }
        }
        .sheet(item: $app.sheet, onDismiss: { app.focus(app.activeSide) }) { sheet in
            switch sheet {
            case .help: HelpSheet(close: app.closeSheet)
            case .search(let root): SearchSheet(root: root, app: app)
            case .connect: ConnectSheet(app: app)
            case .work(let work): WorkSheet(work: work, app: app)
            case .pack(let paths): PackSheet(sources: paths, app: app)
            case .split(let path): SplitSheet(path: path, app: app)
            case .checksums(let paths): ChecksumSheet(sources: paths, app: app)
            case .multiRename(let entries): MultiRenameSheet(entries: entries, app: app)
            case .properties(let entries): PropertiesSheet(entries: entries, app: app)
            case .sync(let left, let right): SyncSheet(left: left, right: right, app: app)
            case .comparison(let a, let b): ComparisonSheet(left: a, right: b, close: app.closeSheet)
            case .hex(let path): HexSheet(path: path, close: app.closeSheet)
            case .prompt(let prompt): PromptSheet(prompt: prompt, app: app)
            case .delete(let deletion): DeleteSheet(deletion: deletion, app: app)
            case .transfer(let model): TransferSheet(model: model, app: app)
            case .message(let title, let issues): MessageSheet(title: title, issues: issues, close: app.closeSheet)
            }
        }
        .environment(\.locale, loc.locale)
        .tint(Color("AccentColor"))
    }
}

struct PanelView: View {
    let panel: PanelModel
    let app: AppModel
    private var isActive: Bool { app.activeSide == panel.side }

    var body: some View {
        VStack(spacing: 0) {
            DriveBar(panel: panel, app: app)
            if panel.tabs.count > 1 { TabsBar(panel: panel) { app.focus(panel.side) } }
            PathBar(panel: panel, app: app, isActive: isActive) { app.focus(panel.side) }
            FileTable(panel: panel, app: app)
                .overlay {
                    if let error = panel.error { PanelError(text: error, panel: panel, app: app) }
                    else if panel.isLoading { ProgressView().controlSize(.small) }
                }
                .overlay { if app.isQuickView, !isActive { QuickView(source: app.active).background(Color("Panel")) } }
            if panel.isFiltering { FilterBar(panel: panel) { app.focus(panel.side) } }
            StatusBar(panel: panel, isBusy: isActive && app.isComparing)
        }
        .background(Color("Panel"))
        .clipShape(.rect(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(isActive ? Color("AccentColor").opacity(0.75) : Color.primary.opacity(0.08), lineWidth: isActive ? 1.5 : 1)
                .allowsHitTesting(false)
        }
    }
}

private struct PanelError: View {
    let text: String
    let panel: PanelModel
    let app: AppModel
    var body: some View {
        VStack(spacing: 10) {
            Label(text, systemImage: "exclamationmark.triangle")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if panel.isArchive { Button(Localizer.shared("archive.enterPassword")) { app.focus(panel.side); app.unlock(panel) } }
        }
        .padding()
    }
}

private struct PathBar: View {
    let panel: PanelModel
    let app: AppModel
    let isActive: Bool
    let activate: () -> Void
    private let loc = Localizer.shared

    private struct Crumb: Identifiable {
        let id: String
        let name: String
        let place: Place
    }

    private var crumbs: [Crumb] {
        var result: [Crumb] = []
        switch panel.place {
        case .archive(let file, let inner):
            var path = inner
            while !path.isEmpty {
                result.insert(Crumb(id: file + "//" + path, name: path.fileName, place: .archive(file: file, inner: path)), at: 0)
                path = path.parentPath
            }
            result.insert(Crumb(id: file, name: file.fileName, place: .archive(file: file, inner: "")), at: 0)
        case .flat: result = [Crumb(id: "flat", name: loc("act.flatView"), place: panel.place)]
        case .results(let title, _, _): result = [Crumb(id: "results", name: title, place: panel.place)]
        case .folder: break
        }
        var path = panel.path
        while path != "/", !path.isEmpty {
            result.insert(Crumb(id: path, name: path.fileName, place: .folder(path)), at: 0)
            path = path.parentPath
        }
        return result
    }

    var body: some View {
        HStack(spacing: 6) {
            Button(loc("act.favorites"), systemImage: app.favorites.contains(panel.path) ? "star.fill" : "star") {
                activate()
                PlacesMenu.popUp(favoritesOnly: true, side: panel.side, app: app)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help(loc("act.favorites") + " (⌃D)")
            ScrollView(.horizontal) {
                HStack(spacing: 2) {
                    let crumbs = crumbs
                    ForEach(crumbs) { crumb in
                        let isLast = crumb.id == crumbs.last?.id
                        HStack(spacing: 2) {
                            Image(systemName: "chevron.compact.right").foregroundStyle(.tertiary)
                            Button(crumb.name) {
                                activate()
                                panel.show(crumb.place)
                            }
                            .buttonStyle(.plain)
                            .fontWeight(isLast ? .semibold : .regular)
                            .foregroundStyle(isLast ? .primary : .secondary)
                        }
                    }
                }
            }
            .scrollIndicators(.never)
            .defaultScrollAnchor(.trailing)
            .id(panel.path)
            Spacer(minLength: 0)
            Button(loc("nav.up"), systemImage: "arrow.up") {
                activate()
                panel.goUp()
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .disabled(panel.place == .folder("/"))
            .help(loc("nav.up"))
        }
        .lineLimit(1)
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(isActive ? Color("Selection").opacity(0.55) : .clear)
    }
}

private struct StatusBar: View {
    let panel: PanelModel
    let isBusy: Bool
    private let loc = Localizer.shared

    var body: some View {
        HStack(spacing: 6) {
            if isBusy {
                ProgressView().controlSize(.mini)
                Text(loc("compare.running"))
            } else if let note = panel.note {
                Image(systemName: "checkmark.circle")
                Text(note)
            } else {
                let selected = panel.marks.isEmpty ? [] : panel.selectedEntries
                if selected.isEmpty {
                    Text(loc("status.items", panel.entries.lazy.filter { !$0.isParent }.count))
                } else {
                    let bytes = selected.reduce(Int64(0)) { $0 + max(0, $1.size) }
                    Text(loc("status.selected", selected.count) + (bytes > 0 ? " · " + loc.bytes(bytes) : ""))
                }
            }
            Spacer()
            if let free = panel.freeBytes { Text(loc("status.free", loc.bytes(free))) }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(height: 24)
    }
}

private struct FunctionBar: View {
    let app: AppModel

    var body: some View {
        HStack(spacing: 5) {
            ForEach(Command.allCases) { command in
                FunctionButton(number: command.rawValue, title: Localizer.shared(command.titleKey)) { app.perform(command) }
                    .disabled(!app.isEnabled(command))
            }
        }
        .padding(10)
    }
}

private struct FunctionButton: View {
    let number: Int
    let title: String
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 1) {
                Text(verbatim: "F\(number)")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color("AccentColor"))
                Text(title)
                    .font(.system(size: 11.5))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 36)
            .padding(.horizontal, 3)
            .background(isHovered && isEnabled ? Color("Selection") : Color("Panel"), in: .rect(cornerRadius: 8))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.45)
        .onHover { isHovered = $0 }
        .help("F\(number) · \(title)\(number <= 10 ? " · ⌘\(number % 10)" : number == 11 ? " · ⌘⇧." : " · ⌘R")")
    }
}

private struct SettingsButton: View {
    let app: AppModel
    @State private var isShown = false

    var body: some View {
        Button(Localizer.shared("settings.title"), systemImage: "gearshape") { isShown.toggle() }
            .popover(isPresented: $isShown, arrowEdge: .bottom) { SettingsView(app: app) }
    }
}

private struct SettingsView: View {
    @Bindable var app: AppModel
    @Bindable private var loc = Localizer.shared

    var body: some View {
        Form {
            Picker(loc("settings.appearance"), selection: $app.appearance) {
                ForEach(Appearance.allCases, id: \.self) { Text(loc("appearance.\($0.rawValue)")).tag($0) }
            }
            .pickerStyle(.segmented)
            Picker(loc("settings.language"), selection: $loc.choice) {
                Text(loc("language.automatic")).tag(AppLanguage.automatic)
                Text(verbatim: "Polski").tag(AppLanguage.pl)
                Text(verbatim: "English").tag(AppLanguage.en)
                Text(verbatim: "Deutsch").tag(AppLanguage.de)
            }
            Toggle(loc("settings.hidden"), isOn: $app.showHidden)
            Toggle(loc("act.thumbnails"), isOn: $app.showsThumbnails)
            Toggle(loc("settings.spaceMoves"), isOn: $app.spaceMovesDown)
        }
        .padding(16)
        .frame(width: 440)
        .background(Color("Panel").opacity(0.75))
    }
}
