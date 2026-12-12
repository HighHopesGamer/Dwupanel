import AppKit
import Quartz
import SwiftUI

/// The file list. AppKit's table gives native keyboard control and stays fast with many thousands of files.
struct FileTable: NSViewRepresentable {
    let panel: PanelModel
    let app: AppModel

    func makeCoordinator() -> Coordinator { Coordinator(panel: panel, app: app) }

    func makeNSView(context: Context) -> NSScrollView {
        let table = FileTableView()
        table.style = .fullWidth
        table.rowHeight = 24
        table.intercellSpacing = NSSize(width: 8, height: 0)
        table.backgroundColor = .clear
        table.allowsMultipleSelection = true
        table.allowsColumnReordering = false
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.focusRingType = .none
        for (key, width) in [(SortKey.name, 260.0), (.size, 78), (.date, 128)] {
            let column = NSTableColumn(identifier: .init(key.rawValue))
            column.width = width
            column.minWidth = key == .name ? 120 : width - 10
            column.sortDescriptorPrototype = NSSortDescriptor(key: key.rawValue, ascending: key == .name)
            if key == .size { column.headerCell.alignment = .right }
            table.addTableColumn(column)
        }
        table.sortDescriptors = [NSSortDescriptor(key: SortKey.name.rawValue, ascending: true)]
        let coordinator = context.coordinator
        table.coordinator = coordinator
        coordinator.table = table
        table.dataSource = coordinator
        table.delegate = coordinator
        table.target = coordinator
        table.doubleAction = #selector(Coordinator.doubleClicked)
        table.registerForDraggedTypes([.fileURL])
        table.setDraggingSourceOperationMask(.copy, forLocal: true)
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        let menu = NSMenu()
        menu.delegate = coordinator
        table.menu = menu
        panel.table = table

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        DispatchQueue.main.async {
            // AppKit clears the selection while the table is being installed in the window.
            if panel.selection.isEmpty, let first = panel.entries.first { panel.selection = [first.path] }
            coordinator.syncSelection()
            if panel.side == .left { table.window?.makeFirstResponder(table) }
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let loc = Localizer.shared
        context.coordinator.refresh(revision: panel.revision, language: loc.code)
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate,
                             @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
        let panel: PanelModel
        let app: AppModel
        weak var table: FileTableView?
        private var revision = -1
        private var language = ""
        private var isSyncing = false

        init(panel: PanelModel, app: AppModel) {
            self.panel = panel
            self.app = app
        }

        func refresh(revision: Int, language: String) {
            guard let table else { return }
            if self.language != language {
                self.language = language
                for column in table.tableColumns { column.title = Localizer.shared("col.\(column.identifier.rawValue)") }
                self.revision = -1
            }
            guard self.revision != revision else { return }
            self.revision = revision
            isSyncing = true
            table.reloadData()
            isSyncing = false
            syncSelection()
        }

        func syncSelection() {
            guard let table else { return }
            isSyncing = true
            let rows = IndexSet(panel.entries.indices.filter { panel.selection.contains(panel.entries[$0].path) })
            table.selectRowIndexes(rows, byExtendingSelection: false)
            if let first = rows.first { table.scrollRowToVisible(first) }
            isSyncing = false
        }

        // MARK: Data

        func numberOfRows(in tableView: NSTableView) -> Int { panel.entries.count }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { SoftRowView() }

        func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
            guard let column, panel.entries.indices.contains(row) else { return nil }
            let entry = panel.entries[row], loc = Localizer.shared
            let cell = tableView.makeView(withIdentifier: column.identifier, owner: nil) as? FileCell
                ?? FileCell(identifier: column.identifier, hasIcon: column.identifier.rawValue == "name")
            cell.label.textColor = .labelColor
            switch SortKey(rawValue: column.identifier.rawValue) {
            case .name:
                cell.label.stringValue = entry.name
                cell.icon?.image = entry.isParent
                    ? NSImage(systemSymbolName: "arrow.turn.left.up", accessibilityDescription: loc("nav.up"))
                    : NSWorkspace.shared.icon(forFile: entry.path)
                cell.icon?.alphaValue = entry.isHidden ? 0.5 : 1
                cell.label.alphaValue = entry.isHidden ? 0.6 : 1
            case .size:
                cell.label.stringValue = entry.isParent ? "" : entry.size < 0 ? "—" : loc.bytes(entry.size)
                cell.label.alignment = .right
                cell.label.textColor = .secondaryLabelColor
            default:
                cell.label.stringValue = entry.isParent ? "" : loc.date(entry.modified)
                cell.label.textColor = .secondaryLabelColor
            }
            return cell
        }

        func tableView(_ tableView: NSTableView, typeSelectStringFor column: NSTableColumn?, row: Int) -> String? {
            column?.identifier.rawValue == "name" ? panel.entries[row].name : nil
        }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange old: [NSSortDescriptor]) {
            guard let d = tableView.sortDescriptors.first, let key = d.key.flatMap(SortKey.init) else { return }
            panel.sortKey = key
            panel.ascending = d.ascending
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isSyncing, let table else { return }
            panel.selection = Set(table.selectedRowIndexes.compactMap { panel.entries.indices.contains($0) ? panel.entries[$0].path : nil })
            if let ql = QLPreviewPanel.sharedPreviewPanelExists() ? QLPreviewPanel.shared() : nil, ql.isVisible, ql.dataSource === self {
                ql.reloadData()
            }
        }

        @objc func doubleClicked() {
            guard let table, panel.entries.indices.contains(table.clickedRow) else { return }
            panel.open(panel.entries[table.clickedRow])
        }

        func openCursor() {
            guard let table, panel.entries.indices.contains(table.selectedRow) else { return }
            panel.open(panel.entries[table.selectedRow])
        }

        // MARK: Drag and drop

        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
            let entry = panel.entries[row]
            return entry.isParent ? nil : NSURL(fileURLWithPath: entry.path)
        }

        private func dropFolder(_ row: Int, _ operation: NSTableView.DropOperation) -> String {
            guard operation == .on, panel.entries.indices.contains(row), panel.entries[row].isFolder else { return panel.path }
            return panel.entries[row].isParent ? panel.path.parentPath : panel.entries[row].path
        }

        func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                       proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
            guard app.sheet == nil else { return [] }
            let target = dropFolder(row, operation)
            if target == panel.path {
                if (info.draggingSource as? NSTableView) === tableView { return [] }
                tableView.setDropRow(-1, dropOperation: .on)
            }
            return .copy
        }

        func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                       dropOperation: NSTableView.DropOperation) -> Bool {
            let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
            let target = dropFolder(row, dropOperation)
            DispatchQueue.main.async { self.app.transfer(urls.map { $0.path(percentEncoded: false).trimmedSlash }, to: target, kind: .copy) }
            return !urls.isEmpty
        }

        // MARK: Context menu

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard let table else { return }
            table.window?.makeFirstResponder(table)
            if table.clickedRow >= 0, !table.selectedRowIndexes.contains(table.clickedRow) {
                table.selectRowIndexes([table.clickedRow], byExtendingSelection: false)
            }
            for command in [Command.view, .edit, .rename, .copy, .move, .delete, .newFolder] where app.isEnabled(command) {
                if command == .copy || command == .newFolder { menu.addItem(.separator()) }
                let item = NSMenuItem(title: "\(Localizer.shared(command.titleKey))  (F\(command.rawValue))", action: #selector(runCommand), keyEquivalent: "")
                item.tag = command.rawValue
                item.target = self
                menu.addItem(item)
            }
            if !panel.selectedEntries.isEmpty {
                menu.addItem(.separator())
                let item = NSMenuItem(title: Localizer.shared("menu.finder"), action: #selector(showInFinder), keyEquivalent: "")
                item.target = self
                menu.addItem(item)
            }
        }

        @objc private func runCommand(_ item: NSMenuItem) {
            if let command = Command(rawValue: item.tag) { app.perform(command) }
        }

        @objc private func showInFinder() {
            NSWorkspace.shared.activateFileViewerSelecting(panel.selectedEntries.map { URL(fileURLWithPath: $0.path) })
        }

        // MARK: Quick Look

        func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { self.panel.selectedEntries.count }

        func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
            let items = self.panel.selectedEntries
            return items.indices.contains(index) ? NSURL(fileURLWithPath: items[index].path) : nil
        }

        func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
            guard event.type == .keyDown, [125, 126].contains(event.keyCode), let table else { return false }
            table.keyDown(with: event)
            return true
        }
    }
}

final class FileTableView: NSTableView {
    weak var coordinator: FileTable.Coordinator?

    func syncSelection() { coordinator?.syncSelection() }

    override func becomeFirstResponder() -> Bool {
        if let coordinator { coordinator.app.activeSide = coordinator.panel.side }
        return super.becomeFirstResponder()
    }

    override func keyDown(with event: NSEvent) {
        guard let coordinator else { return super.keyDown(with: event) }
        let command = event.modifierFlags.contains(.command)
        switch (event.keyCode, command) {
        case (48, false): coordinator.app.focus(coordinator.panel.side == .left ? .right : .left) // Tab
        case (36, false), (76, false), (125, true): coordinator.openCursor()                      // Return, Enter, ⌘↓
        case (51, false), (126, true): coordinator.panel.goUp()                                   // Backspace, ⌘↑
        case (51, true): coordinator.app.perform(.delete)                                         // ⌘⌫
        case (49, false): togglePreview()                                                         // Space
        case (115, _): moveCursor(to: 0)                                                          // Home
        case (119, _): moveCursor(to: numberOfRows - 1)                                           // End
        default: super.keyDown(with: event)
        }
    }

    private func moveCursor(to row: Int) {
        guard row >= 0 else { return }
        selectRowIndexes([row], byExtendingSelection: false)
        scrollRowToVisible(row)
    }

    @objc func copy(_ sender: Any?) {
        guard let items = coordinator?.panel.selectedEntries, !items.isEmpty else { return NSSound.beep() }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(items.map { NSURL(fileURLWithPath: $0.path) })
    }

    @objc func paste(_ sender: Any?) {
        let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard let coordinator, !urls.isEmpty else { return NSSound.beep() }
        coordinator.app.transfer(urls.map { $0.path(percentEncoded: false).trimmedSlash }, to: coordinator.panel.path, kind: .copy)
    }

    func togglePreview() {
        guard let ql = QLPreviewPanel.shared() else { return }
        if ql.isVisible { return ql.orderOut(nil) }
        guard coordinator?.panel.selectedEntries.isEmpty == false else { return NSSound.beep() }
        window?.makeFirstResponder(self)
        ql.updateController()
        ql.makeKeyAndOrderFront(nil)
        // Quick Look finds its source through the key window; if that was not ours yet, connect it here.
        if ql.dataSource == nil { beginPreviewPanelControl(ql) }
        ql.reloadData()
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = coordinator
        panel.delegate = coordinator
    }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
    }
}

/// Pastel selection instead of the saturated system one, so text keeps its normal colour.
final class SoftRowView: NSTableRowView {
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
    override func drawSelection(in dirtyRect: NSRect) {
        let color = isEmphasized ? NSColor(named: "Selection") : NSColor(named: "SelectionInactive")
        (color ?? .selectedContentBackgroundColor).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 5, dy: 1), xRadius: 6, yRadius: 6).fill()
    }
}

final class FileCell: NSTableCellView {
    let label = NSTextField(labelWithString: "")
    let icon: NSImageView?

    init(identifier: NSUserInterfaceItemIdentifier, hasIcon: Bool) {
        icon = hasIcon ? NSImageView() : nil
        super.init(frame: .zero)
        self.identifier = identifier
        label.lineBreakMode = .byTruncatingMiddle
        label.font = hasIcon ? .systemFont(ofSize: 13) : .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(label)
        textField = label
        var leading = leadingAnchor
        if let icon {
            icon.translatesAutoresizingMaskIntoConstraints = false
            icon.contentTintColor = .secondaryLabelColor
            addSubview(icon)
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
                icon.centerYAnchor.constraint(equalTo: centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant: 17), icon.heightAnchor.constraint(equalToConstant: 17),
            ])
            leading = icon.trailingAnchor
        }
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leading, constant: hasIcon ? 7 : 0),
            label.trailingAnchor.constraint(equalTo: trailingAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }
}

extension String {
    var trimmedSlash: String { count > 1 && hasSuffix("/") ? String(dropLast()) : self }
}
