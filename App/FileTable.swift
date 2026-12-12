import AppKit
import Quartz
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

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
        table.allowsMultipleSelection = false
        table.allowsColumnReordering = false
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.focusRingType = .none
        for (key, width) in [(SortKey.name, 250.0), (.ext, 44), (.size, 76), (.date, 126)] {
            let column = NSTableColumn(identifier: .init(key.rawValue))
            column.width = width
            column.minWidth = key == .name ? 120 : width - 10
            column.sortDescriptorPrototype = NSSortDescriptor(key: key.rawValue, ascending: key == .name || key == .ext)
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
            if panel.cursor == nil { panel.cursor = panel.entries.first?.path }
            coordinator.syncCursor()
            if panel.side == .left {
                app.window = table.window
                table.window?.makeFirstResponder(table)
            }
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let loc = Localizer.shared
        context.coordinator.refresh(revision: panel.revision, marks: panel.markRevision, thumbnails: app.showsThumbnails, language: loc.code)
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate,
                             @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
        let panel: PanelModel
        let app: AppModel
        weak var table: FileTableView?
        private var revision = -1
        private var marks = -1
        private var thumbnails = false
        private var language = ""
        private var isSyncing = false
        private var shownCursor: String?
        /// Set while Quick Look shows a file taken out of an archive.
        var previewFile: String?

        init(panel: PanelModel, app: AppModel) {
            self.panel = panel
            self.app = app
        }

        func refresh(revision: Int, marks: Int, thumbnails: Bool, language: String) {
            guard let table else { return }
            if self.language != language {
                self.language = language
                for column in table.tableColumns { column.title = Localizer.shared("col.\(column.identifier.rawValue)") }
                self.revision = -1
            }
            if self.thumbnails != thumbnails {
                self.thumbnails = thumbnails
                table.rowHeight = thumbnails ? 54 : 24
                self.revision = -1
            }
            if self.revision != revision {
                self.revision = revision
                isSyncing = true
                table.reloadData()
                isSyncing = false
                syncCursor()
            } else if self.marks != marks {
                table.enumerateAvailableRowViews { view, row in self.showMark(view, row) }
            }
            self.marks = marks
        }

        private func showMark(_ view: NSTableRowView, _ row: Int) {
            guard panel.entries.indices.contains(row) else { return }
            let isMarked = panel.marks.contains(panel.entries[row].path)
            (view as? SoftRowView)?.isMarked = isMarked
            for column in 0..<view.numberOfColumns { (view.view(atColumn: column) as? FileCell)?.isMarked = isMarked }
        }

        func syncCursor() {
            guard let table else { return }
            isSyncing = true
            if let row = panel.entries.firstIndex(where: { $0.path == panel.cursor }) {
                table.selectRowIndexes([row], byExtendingSelection: false)
                // A refresh in the background must not scroll the list away from what the user is looking at.
                if shownCursor != panel.cursor { table.scrollRowToVisible(row) }
            } else { table.deselectAll(nil) }
            shownCursor = panel.cursor
            isSyncing = false
        }

        // MARK: Data

        func numberOfRows(in tableView: NSTableView) -> Int { panel.entries.count }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            let view = SoftRowView()
            view.isMarked = panel.entries.indices.contains(row) && panel.marks.contains(panel.entries[row].path)
            return view
        }

        func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
            guard let column, panel.entries.indices.contains(row) else { return nil }
            let entry = panel.entries[row], loc = Localizer.shared
            let cell = tableView.makeView(withIdentifier: column.identifier, owner: nil) as? FileCell
                ?? FileCell(identifier: column.identifier, hasIcon: column.identifier.rawValue == "name")
            cell.baseColor = column.identifier.rawValue == "name" ? .labelColor : .secondaryLabelColor
            switch SortKey(rawValue: column.identifier.rawValue) {
            case .name:
                cell.label.stringValue = entry.name
                cell.toolTip = entry.name
                cell.icon?.image = entry.isParent
                    ? NSImage(systemSymbolName: "arrow.turn.left.up", accessibilityDescription: loc("nav.up"))
                    : icon(for: entry)
                cell.showIcon(size: thumbnails ? 48 : 16)
                cell.icon?.imageScaling = entry.isParent ? .scaleNone : .scaleProportionallyUpOrDown
                cell.loadToken = entry.path
                if thumbnails, !entry.isFolder, !panel.isArchive { loadThumbnail(entry, into: cell) }
                cell.icon?.alphaValue = entry.isHidden ? 0.5 : 1
                cell.label.alphaValue = entry.isHidden ? 0.6 : 1
            case .ext:
                cell.label.stringValue = entry.fileExtension
            case .size:
                cell.label.stringValue = entry.isParent ? "" : entry.size < 0 ? "—" : loc.bytes(entry.size)
                cell.label.alignment = .right
            default:
                cell.label.stringValue = entry.isParent ? "" : loc.date(entry.modified)
            }
            cell.isMarked = panel.marks.contains(entry.path)
            return cell
        }

        private func icon(for entry: FileEntry) -> NSImage {
            // Asking a network drive about every file would make scrolling slow, so there the type decides.
            guard panel.isArchive || entry.path.hasPrefix("/Volumes/") else { return NSWorkspace.shared.icon(forFile: entry.path) }
            return NSWorkspace.shared.icon(for: entry.isFolder ? .folder : UTType(filenameExtension: entry.fileExtension) ?? .data)
        }

        private static let thumbnailCache = NSCache<NSString, NSImage>()

        private func loadThumbnail(_ entry: FileEntry, into cell: FileCell) {
            let key = "\(entry.path)|\(entry.modified.timeIntervalSince1970)" as NSString
            if let image = Self.thumbnailCache.object(forKey: key) { cell.icon?.image = image; return }
            let request = QLThumbnailGenerator.Request(fileAt: URL(fileURLWithPath: entry.path), size: CGSize(width: 48, height: 48), scale: 2, representationTypes: .thumbnail)
            Task { [weak cell] in
                guard let image = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage else { return }
                Self.thumbnailCache.setObject(image, forKey: key)
                if cell?.loadToken == entry.path { cell?.icon?.image = image }
            }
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
            let row = table.selectedRow
            panel.cursor = panel.entries.indices.contains(row) ? panel.entries[row].path : nil
            shownCursor = panel.cursor
            previewFile = nil
            if let ql = QLPreviewPanel.sharedPreviewPanelExists() ? QLPreviewPanel.shared() : nil, ql.isVisible, ql.dataSource === self {
                ql.reloadData()
            }
        }

        @objc func doubleClicked() {
            guard let table, panel.entries.indices.contains(table.clickedRow) else { return }
            app.open(panel.entries[table.clickedRow], in: panel)
        }

        func openCursor() {
            guard let table, panel.entries.indices.contains(table.selectedRow) else { return }
            app.open(panel.entries[table.selectedRow], in: panel)
        }

        // MARK: Drag and drop

        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
            let entry = panel.entries[row]
            return entry.isParent || panel.isArchive ? nil : NSURL(fileURLWithPath: entry.path)
        }

        /// Dragging a marked row takes all marked ones along.
        func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt point: NSPoint, forRowIndexes rows: IndexSet) {
            guard let row = rows.first, panel.entries.indices.contains(row), panel.marks.count > 1, panel.marks.contains(panel.entries[row].path) else { return }
            session.draggingPasteboard.clearContents()
            session.draggingPasteboard.writeObjects(panel.selectedEntries.map { NSURL(fileURLWithPath: $0.path) })
        }

        private func dropFolder(_ row: Int, _ operation: NSTableView.DropOperation) -> String {
            guard operation == .on, panel.entries.indices.contains(row), panel.entries[row].isFolder else { return panel.path }
            return panel.entries[row].isParent ? panel.path.parentPath : panel.entries[row].path
        }

        func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                       proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
            guard app.sheet == nil, panel.isPlainFolder else { return [] }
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
            if table.clickedRow >= 0 {
                table.selectRowIndexes([table.clickedRow], byExtendingSelection: false)
                // The menu acts on the clicked row; marks count only when it is one of them.
                if !panel.marks.isEmpty, !panel.marks.contains(panel.entries[table.clickedRow].path) { panel.unmarkAll() }
            }
            for command in [Command.view, .edit, .rename, .copy, .move, .delete, .newFolder] where app.isEnabled(command) {
                if command == .copy || command == .newFolder { menu.addItem(.separator()) }
                let item = NSMenuItem(title: "\(Localizer.shared(command.titleKey))  (F\(command.rawValue))", action: #selector(runCommand), keyEquivalent: "")
                item.tag = command.rawValue
                item.target = self
                menu.addItem(item)
            }
            let actions: [Action] = [.pack, .unpack, .testArchive, .multiRename, .duplicate, .properties, .compareFiles, .copyPaths].filter(app.isEnabled)
            if !actions.isEmpty { menu.addItem(.separator()) }
            for action in actions {
                let item = NSMenuItem(title: Localizer.shared(action.titleKey) + (action.shortcutText.isEmpty ? "" : "  (\(action.shortcutText))"), action: #selector(runAction), keyEquivalent: "")
                item.representedObject = action.rawValue
                item.target = self
                menu.addItem(item)
            }
            if !panel.selectedEntries.isEmpty, !panel.isArchive {
                menu.addItem(.separator())
                let item = NSMenuItem(title: Localizer.shared("menu.finder"), action: #selector(showInFinder), keyEquivalent: "")
                item.target = self
                menu.addItem(item)
            }
        }

        @objc private func runCommand(_ item: NSMenuItem) {
            if let command = Command(rawValue: item.tag) { app.perform(command) }
        }

        @objc private func runAction(_ item: NSMenuItem) {
            if let action = (item.representedObject as? String).flatMap(Action.init) { app.perform(action) }
        }

        @objc private func showInFinder() {
            NSWorkspace.shared.activateFileViewerSelecting(panel.selectedEntries.map { URL(fileURLWithPath: $0.path) })
        }

        // MARK: Quick Look

        private var previewed: String? {
            if let previewFile { return previewFile }
            guard !panel.isArchive, let entry = panel.cursorEntry, !entry.isParent else { return nil }
            return entry.path
        }

        func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { previewed == nil ? 0 : 1 }

        func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
            previewed.map { NSURL(fileURLWithPath: $0) }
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

    override func becomeFirstResponder() -> Bool {
        if let coordinator { coordinator.app.activeSide = coordinator.panel.side }
        return super.becomeFirstResponder()
    }

    override func keyDown(with event: NSEvent) {
        guard let coordinator else { return super.keyDown(with: event) }
        let panel = coordinator.panel, app = coordinator.app
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        switch (event.keyCode, flags) {
        case (48, []), (48, .shift): app.focus(panel.side == .left ? .right : .left)          // Tab
        case (36, []), (76, []), (125, .command): coordinator.openCursor()                     // Return, Enter, ⌘↓
        case (51, []), (126, .command): panel.goUp()                                           // Backspace, ⌘↑
        case (51, .command): app.perform(.delete)                                              // ⌘⌫
        case (49, []): markCursor(moveDown: app.spaceMovesDown)                                // Space
        case (114, []), (49, .shift): markCursor(moveDown: true)                               // Insert
        case (125, .shift): markCursor(moveDown: true, countsFolders: false)                   // ⇧↓
        case (126, .shift):                                                                    // ⇧↑
            markCursor(moveDown: false, countsFolders: false)
            moveCursor(to: max(0, selectedRow - 1))
        case (69, []): app.perform(.markMask)                                                  // + on the number pad
        case (78, []): app.perform(.unmarkMask)                                                // -
        case (67, []): app.perform(.invertMarks)                                               // *
        case (115, _): moveCursor(to: 0)                                                       // Home
        case (119, _): moveCursor(to: numberOfRows - 1)                                        // End
        case (53, []) where panel.isFiltering: panel.isFiltering = false                       // Esc
        default: super.keyDown(with: event)
        }
    }

    private func markCursor(moveDown: Bool, countsFolders: Bool = true) {
        guard let panel = coordinator?.panel, panel.entries.indices.contains(selectedRow) else { return }
        let entry = panel.entries[selectedRow]
        panel.toggleMark(entry.path)
        // As in Total Commander, the space bar also counts the size of a folder.
        if countsFolders, entry.isFolder, !entry.isParent, panel.marks.contains(entry.path) { panel.countSizes([entry.path]) }
        if moveDown { moveCursor(to: min(numberOfRows - 1, selectedRow + 1)) }
    }

    override func mouseDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .shift])
        let row = row(at: convert(event.locationInWindow, from: nil))
        guard !flags.isEmpty, row >= 0, let panel = coordinator?.panel else { return super.mouseDown(with: event) }
        window?.makeFirstResponder(self)
        if flags.contains(.shift) {
            let range = min(row, max(selectedRow, 0))...max(row, selectedRow)
            panel.marks.formUnion(range.compactMap { panel.entries[$0].isParent ? nil : panel.entries[$0].path })
        } else {
            panel.toggleMark(panel.entries[row].path)
        }
        selectRowIndexes([row], byExtendingSelection: false)
    }

    private func moveCursor(to row: Int) {
        guard row >= 0 else { return }
        selectRowIndexes([row], byExtendingSelection: false)
        scrollRowToVisible(row)
    }

    @objc func copy(_ sender: Any?) {
        guard let panel = coordinator?.panel, !panel.isArchive, case let items = panel.selectedEntries, !items.isEmpty else { return NSSound.beep() }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(items.map { NSURL(fileURLWithPath: $0.path) })
    }

    @objc func paste(_ sender: Any?) {
        let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard let coordinator, coordinator.panel.isPlainFolder, !urls.isEmpty else { return NSSound.beep() }
        coordinator.app.transfer(urls.map { $0.path(percentEncoded: false).trimmedSlash }, to: coordinator.panel.path, kind: .copy)
    }

    func togglePreview() {
        guard let ql = QLPreviewPanel.shared() else { return }
        if ql.isVisible { return ql.orderOut(nil) }
        guard let coordinator, let entry = coordinator.panel.cursorEntry, !entry.isParent else { return NSSound.beep() }
        if coordinator.panel.isArchive, coordinator.previewFile == nil {
            guard !entry.isFolder else { return NSSound.beep() }
            coordinator.app.materialize(entry) { [weak self] in
                coordinator.previewFile = $0
                self?.togglePreview()
            }
            return
        }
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

/// Marked rows are filled with a pastel colour, the cursor is an outline, so both can be seen at once.
final class SoftRowView: NSTableRowView {
    var isMarked = false { didSet { if isMarked != oldValue { needsDisplay = true } } }
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
    override func drawBackground(in dirtyRect: NSRect) {
        guard isMarked else { return }
        (NSColor(named: "Selection") ?? .selectedContentBackgroundColor).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 5, dy: 1), xRadius: 6, yRadius: 6).fill()
    }
    override func drawSelection(in dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 6, dy: 2), xRadius: 6, yRadius: 6)
        let accent = NSColor(named: "AccentColor") ?? .controlAccentColor
        if !isMarked, isEmphasized {
            accent.withAlphaComponent(0.1).setFill()
            path.fill()
        }
        (isEmphasized ? accent : NSColor.tertiaryLabelColor).setStroke()
        path.lineWidth = isEmphasized ? 1.5 : 1
        path.stroke()
    }
}

final class FileCell: NSTableCellView {
    let label = NSTextField(labelWithString: "")
    let icon: NSImageView?
    var loadToken = ""
    var baseColor = NSColor.labelColor { didSet { updateLook() } }
    var isMarked = false { didSet { updateLook() } }
    private let check = NSImageView(image: NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)!)
    private var iconSize: [NSLayoutConstraint] = []

    private func updateLook() {
        label.textColor = isMarked ? NSColor(named: "AccentColor") : baseColor
        check.isHidden = !isMarked
        setAccessibilityValue(isMarked ? Localizer.shared("a11y.marked") : nil)
        if icon != nil { label.font = .systemFont(ofSize: 13, weight: isMarked ? .semibold : .regular) }
    }

    func showIcon(size: CGFloat) { iconSize.forEach { $0.constant = size } }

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
            ])
            icon.imageScaling = .scaleProportionallyUpOrDown
            iconSize = [icon.widthAnchor.constraint(equalToConstant: 17), icon.heightAnchor.constraint(equalToConstant: 17)]
            NSLayoutConstraint.activate(iconSize)
            leading = icon.trailingAnchor
            check.translatesAutoresizingMaskIntoConstraints = false
            check.contentTintColor = NSColor(named: "AccentColor")
            check.isHidden = true
            addSubview(check)
            NSLayoutConstraint.activate([
                check.trailingAnchor.constraint(equalTo: trailingAnchor), check.centerYAnchor.constraint(equalTo: centerYAnchor),
                check.widthAnchor.constraint(equalToConstant: 14),
            ])
        }
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leading, constant: hasIcon ? 7 : 0),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: hasIcon ? -18 : 0),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }
}

extension String {
    var trimmedSlash: String { count > 1 && hasSuffix("/") ? String(dropLast()) : self }
}
