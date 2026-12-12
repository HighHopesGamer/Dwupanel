import AppKit
import Quartz
import SwiftUI

/// One click to every drive: home, internal, USB, memory cards, network shares.
struct DriveBar: View {
    let panel: PanelModel
    let app: AppModel
    private let model = DriveModel.shared
    private let loc = Localizer.shared

    private var current: String? {
        model.drives.filter { $0.path == "/" || panel.path == $0.path || panel.path.hasPrefix($0.path + "/") }
            .max { $0.path.count < $1.path.count }?.path
    }

    var body: some View {
        let current = current
        HStack(spacing: 4) {
            ScrollView(.horizontal) {
                HStack(spacing: 4) {
                    chip(loc("nav.home"), "house", NSHomeDirectory(), isOn: panel.path == NSHomeDirectory())
                    ForEach(model.drives) { drive in
                        chip(drive.name, drive.symbol, drive.path, isOn: drive.path == current && panel.path != NSHomeDirectory())
                            .contextMenu { if drive.canEject { Button(loc("act.eject"), systemImage: "eject") { app.eject(drive) } } }
                    }
                }
            }
            .scrollIndicators(.never)
            Spacer(minLength: 0)
            if let drive = model.drives.first(where: { $0.path == current }), drive.canEject {
                Button(loc("act.eject"), systemImage: "eject") { app.eject(drive) }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).help(loc("act.eject") + " (⌘E)")
            }
            Button(loc("act.connect"), systemImage: "network") {
                app.focus(panel.side)
                app.perform(.connect)
            }
            .labelStyle(.iconOnly).buttonStyle(.borderless).help(loc("act.connect") + " (⌘K)")
        }
        .font(.system(size: 11.5))
        .padding(.horizontal, 8)
        .frame(height: 30)
    }

    private func chip(_ title: String, _ symbol: String, _ path: String, isOn: Bool) -> some View {
        Button {
            app.focus(panel.side)
            panel.go(to: path)
        } label: {
            Label(title, systemImage: symbol)
                .lineLimit(1)
                .padding(.horizontal, 7)
                .frame(height: 21)
                .background(isOn ? Color("Selection") : Color.primary.opacity(0.04), in: .rect(cornerRadius: 6))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(path)
    }
}

struct TabsBar: View {
    let panel: PanelModel
    let activate: () -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 4) {
                ForEach(panel.tabs) { tab in
                    let isOn = tab.id == panel.activeTab
                    HStack(spacing: 4) {
                        Button(tab.place.folder == "/" ? "/" : tab.place.folder.fileName) { activate(); panel.select(tab: tab.id) }
                            .buttonStyle(.plain)
                        Button(Localizer.shared("act.closeTab"), systemImage: "xmark") { panel.close(tab: tab.id) }
                            .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary).imageScale(.small)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                    .background(isOn ? Color("Selection") : .clear, in: .rect(cornerRadius: 6))
                }
            }
        }
        .scrollIndicators(.never)
        .font(.system(size: 11.5))
        .padding(.horizontal, 8)
        .frame(height: 26)
    }
}

struct FilterBar: View {
    @Bindable var panel: PanelModel
    let done: () -> Void
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack {
            Image(systemName: "line.3.horizontal.decrease").foregroundStyle(.secondary)
            TextField(Localizer.shared("filter.prompt"), text: $panel.filter)
                .textFieldStyle(.plain)
                .focused($isFocused)
                .onSubmit(done)
                .onExitCommand { panel.isFiltering = false; done() }
            Button(Localizer.shared("button.close"), systemImage: "xmark.circle.fill") { panel.isFiltering = false; done() }
                .labelStyle(.iconOnly).buttonStyle(.borderless)
        }
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background(Color("Selection").opacity(0.4))
        .onAppear { isFocused = true }
    }
}

struct JobsBar: View {
    let app: AppModel
    private let loc = Localizer.shared

    var body: some View {
        VStack(spacing: 4) {
            ForEach(app.jobs, id: \.objectID) { job in
                HStack(spacing: 10) {
                    Button(job.title) { app.open(job) }.buttonStyle(.plain).fontWeight(.medium).lineLimit(1).help(loc("job.open"))
                    if job.isRunning {
                        ProgressBar(fraction: job.fraction).frame(maxWidth: 220)
                        Text(job.fraction, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                        Text(job.detail).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        JobControls(job: job).labelStyle(.iconOnly).buttonStyle(.borderless)
                    } else {
                        Image(systemName: job.issues.isEmpty ? "checkmark.circle" : "exclamationmark.triangle")
                        Text(job.outcome).foregroundStyle(.secondary).lineLimit(1)
                        Spacer()
                        Button(loc("button.close"), systemImage: "xmark") { app.dismiss(job) }.labelStyle(.iconOnly).buttonStyle(.borderless)
                    }
                }
            }
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color("Panel"), in: .rect(cornerRadius: 10))
        .padding(.horizontal, 10)
        .padding(.top, 8)
    }
}

extension Job {
    var objectID: ObjectIdentifier { ObjectIdentifier(self) }
}

/// Preview of the file under the cursor, shown instead of the inactive list.
struct QuickView: View {
    let source: PanelModel

    var body: some View {
        if let entry = source.cursorEntry, !entry.isParent, !source.isArchive {
            PreviewView(path: entry.path).padding(6)
        } else {
            ContentUnavailableView(Localizer.shared("act.quickView"), systemImage: "eye")
        }
    }
}

private struct PreviewView: NSViewRepresentable {
    let path: String
    func makeNSView(context: Context) -> QLPreviewView { QLPreviewView(frame: .zero, style: .compact)! }
    func updateNSView(_ view: QLPreviewView, context: Context) {
        if (view.previewItem as? NSURL)?.path != path { view.previewItem = NSURL(fileURLWithPath: path) }
    }
    static func dismantleNSView(_ view: QLPreviewView, coordinator: ()) { view.close() }
}

/// The ⌥F1/⌥F2 drive list and the ⌃D favourites, fully usable with arrow keys.
@MainActor
enum PlacesMenu {
    private final class Target: NSObject {
        let run: (String) -> Void
        init(_ run: @escaping (String) -> Void) { self.run = run }
        @objc func pick(_ item: NSMenuItem) { run(item.representedObject as? String ?? "") }
    }
    private static let addKey = "+", removeKey = "-", connectKey = "connect"

    static func popUp(favoritesOnly: Bool, side: PanelModel.Side, app: AppModel) {
        let loc = Localizer.shared, panel = app.panel(side), menu = NSMenu()
        let target = Target { value in
            app.focus(side)
            switch value {
            case addKey: app.favorites.append(panel.path)
            case removeKey: app.favorites.removeAll { $0 == panel.path }
            // Wait until the menu is gone before a sheet opens.
            case connectKey: DispatchQueue.main.async { app.perform(.connect) }
            default: panel.go(to: value)
            }
        }
        func add(_ title: String, _ symbol: String, _ value: String) {
            let item = NSMenuItem(title: title, action: #selector(Target.pick), keyEquivalent: "")
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            item.representedObject = value
            item.target = target
            menu.addItem(item)
        }
        if favoritesOnly {
            for path in app.favorites { add(path == "/" ? "/" : path.fileName, "star", path) }
            if !app.favorites.isEmpty { menu.addItem(.separator()) }
        } else {
            for drive in DriveModel.shared.drives { add(drive.name, drive.symbol, drive.path) }
            menu.addItem(.separator())
        }
        let home = NSHomeDirectory()
        add(loc("nav.home"), "house", home)
        add(loc("place.desktop"), "menubar.dock.rectangle", home + "/Desktop")
        add(loc("place.documents"), "doc", home + "/Documents")
        add(loc("place.downloads"), "arrow.down.circle", home + "/Downloads")
        add(loc("place.pictures"), "photo", home + "/Pictures")
        add("iCloud Drive", "icloud", home + "/Library/Mobile Documents/com~apple~CloudDocs")
        menu.addItem(.separator())
        if favoritesOnly {
            if app.favorites.contains(panel.path) { add(loc("favorites.remove"), "star.slash", removeKey) }
            else { add(loc("favorites.add"), "plus", addKey) }
        } else { add(loc("act.connect") + "…", "network", connectKey) }
        guard let table = panel.table else { return }
        withExtendedLifetime(target) {
            _ = menu.popUp(positioning: menu.items.first, at: NSPoint(x: 12, y: table.visibleRect.minY + 4), in: table)
        }
    }
}
