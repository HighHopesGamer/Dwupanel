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
            case .prompt(let prompt): PromptSheet(prompt: prompt, app: app)
            case .delete(let deletion): DeleteSheet(deletion: deletion, app: app)
            case .transfer(let model): TransferSheet(model: model, close: app.closeSheet)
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
            PathBar(panel: panel, isActive: isActive) { app.focus(panel.side) }
            FileTable(panel: panel, app: app)
                .overlay { if let error = panel.error { PanelError(text: error) } }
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
    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle")
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding()
    }
}

private struct PathBar: View {
    let panel: PanelModel
    let isActive: Bool
    let activate: () -> Void
    private let loc = Localizer.shared

    private var crumbs: [(path: String, name: String)] {
        var result: [(String, String)] = []
        var path = panel.path
        while path != "/", !path.isEmpty {
            result.insert((path, path.fileName), at: 0)
            path = path.parentPath
        }
        return result
    }

    var body: some View {
        HStack(spacing: 6) {
            PlacesMenu(panel: panel, activate: activate)
            ScrollView(.horizontal) {
                HStack(spacing: 2) {
                    let crumbs = crumbs
                    ForEach(crumbs, id: \.path) { crumb in
                        HStack(spacing: 2) {
                            Image(systemName: "chevron.compact.right").foregroundStyle(.tertiary)
                            Button(crumb.name) {
                                activate()
                                panel.go(to: crumb.path)
                            }
                            .buttonStyle(.plain)
                            .fontWeight(crumb.path == panel.path ? .semibold : .regular)
                            .foregroundStyle(crumb.path == panel.path ? .primary : .secondary)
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
            .disabled(panel.path == "/")
            .help(loc("nav.up"))
        }
        .lineLimit(1)
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(isActive ? Color("Selection").opacity(0.55) : .clear)
    }
}

private struct PlacesMenu: View {
    let panel: PanelModel
    let activate: () -> Void
    private let loc = Localizer.shared

    var body: some View {
        Menu {
            let home = NSHomeDirectory()
            place(loc("nav.home"), "house", home)
            place(loc("place.desktop"), "menubar.dock.rectangle", home + "/Desktop")
            place(loc("place.documents"), "doc", home + "/Documents")
            place(loc("place.downloads"), "arrow.down.circle", home + "/Downloads")
            place(loc("place.pictures"), "photo", home + "/Pictures")
            let cloud = home + "/Library/Mobile Documents/com~apple~CloudDocs"
            if PanelModel.isFolder(cloud) { place("iCloud Drive", "icloud", cloud) }
            Divider()
            ForEach(Self.volumes, id: \.path) { volume in
                place(volume.name, volume.path == "/" ? "internaldrive" : "externaldrive", volume.path)
            }
        } label: {
            Image(systemName: "externaldrive").accessibilityLabel(loc("place.help"))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help(loc("place.help"))
    }

    private func place(_ title: String, _ symbol: String, _ path: String) -> some View {
        Button(title, systemImage: symbol) {
            activate()
            panel.go(to: path)
        }
    }

    private static var volumes: [(path: String, name: String)] {
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeLocalizedNameKey], options: .skipHiddenVolumes) ?? []
        return urls.map { url in
            let name = (try? url.resourceValues(forKeys: [.volumeLocalizedNameKey]))?.volumeLocalizedName
            return (url.path(percentEncoded: false).trimmedSlash, name ?? url.lastPathComponent)
        }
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
                let selected = panel.selectedEntries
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
        }
        .padding(16)
        .frame(width: 440)
        .background(Color("Panel").opacity(0.75))
    }
}
