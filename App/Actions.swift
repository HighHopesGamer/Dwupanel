import AppKit
import Quartz
import SwiftUI

/// Commands beyond F1–F12. Shortcuts follow Total Commander where macOS allows it.
enum Action: String, CaseIterable, Identifiable {
    // Marking
    case markAll, unmarkAll, invertMarks, markMask, unmarkMask, markSameType, restoreMarks
    // Files
    case pack, unpack, testArchive
    case duplicate, newFile, symlink, multiRename, properties, countSizes
    case compareFiles, sync
    case split, combine, createChecksums, verifyChecksums
    case copyPaths, hexView, terminal
    // View
    case filter, quickView, flatView, thumbnails, newTab, closeTab, nextTab
    // Places
    case favorites, leftDrives, rightDrives, connect, eject

    var id: String { rawValue }
    var titleKey: String { "act.\(rawValue)" }

    struct Shortcut {
        enum Key { case f(Int), char(Character), enter, tab }
        let key: Key
        let modifiers: NSEvent.ModifierFlags
    }

    var shortcut: Shortcut? {
        switch self {
        case .markAll: .init(key: .char("a"), modifiers: .command)
        case .unmarkAll: .init(key: .char("a"), modifiers: [.command, .shift])
        case .invertMarks: .init(key: .char("i"), modifiers: [.command, .shift])
        case .markMask: .init(key: .char("="), modifiers: .command)
        case .unmarkMask: .init(key: .char("-"), modifiers: .command)
        case .markSameType: .init(key: .char("="), modifiers: [.command, .option])
        case .restoreMarks: .init(key: .char("/"), modifiers: .command)
        case .pack: .init(key: .f(5), modifiers: .option)
        case .unpack: .init(key: .f(9), modifiers: .option)
        case .testArchive: .init(key: .f(9), modifiers: [.option, .shift])
        case .duplicate: .init(key: .f(5), modifiers: .shift)
        case .newFile: .init(key: .f(4), modifiers: .shift)
        case .multiRename: .init(key: .char("m"), modifiers: .control)
        case .properties: .init(key: .enter, modifiers: .option)
        case .countSizes: .init(key: .char("l"), modifiers: .control)
        case .sync: .init(key: .char("s"), modifiers: [.command, .option])
        case .copyPaths: .init(key: .char("c"), modifiers: [.command, .option])
        case .hexView: .init(key: .f(3), modifiers: .shift)
        case .terminal: .init(key: .char("t"), modifiers: [.command, .option])
        case .filter: .init(key: .char("f"), modifiers: .command)
        case .quickView: .init(key: .char("q"), modifiers: .control)
        case .flatView: .init(key: .char("b"), modifiers: .control)
        case .newTab: .init(key: .char("t"), modifiers: .command)
        case .closeTab: .init(key: .char("w"), modifiers: .command)
        case .nextTab: .init(key: .tab, modifiers: .control)
        case .favorites: .init(key: .char("d"), modifiers: .control)
        case .leftDrives: .init(key: .f(1), modifiers: .option)
        case .rightDrives: .init(key: .f(2), modifiers: .option)
        case .connect: .init(key: .char("k"), modifiers: .command)
        case .eject: .init(key: .char("e"), modifiers: .command)
        case .symlink, .compareFiles, .split, .combine, .createChecksums, .verifyChecksums, .thumbnails: nil
        }
    }

    static let marking: [Action] = [.markAll, .unmarkAll, .invertMarks, .markMask, .unmarkMask, .markSameType, .restoreMarks]
    static let files: [[Action]] = [[.pack, .unpack, .testArchive], [.duplicate, .newFile, .symlink, .multiRename, .properties, .countSizes],
                                    [.compareFiles, .sync], [.split, .combine, .createChecksums, .verifyChecksums], [.copyPaths, .hexView, .terminal]]
    static let view: [[Action]] = [[.filter, .quickView, .flatView, .thumbnails], [.newTab, .closeTab, .nextTab]]
    static let places: [Action] = [.favorites, .leftDrives, .rightDrives, .connect, .eject]

    /// Text such as "⌥F5" for menus, tooltips and help.
    var shortcutText: String {
        guard let shortcut else { return "" }
        let m = shortcut.modifiers
        var text = (m.contains(.control) ? "⌃" : "") + (m.contains(.option) ? "⌥" : "") + (m.contains(.shift) ? "⇧" : "") + (m.contains(.command) ? "⌘" : "")
        switch shortcut.key {
        case .f(let n): text += "F\(n)"
        case .char(let c): text += c == "=" ? "+" : c.uppercased()
        case .enter: text += "↩"
        case .tab: text += "⇥"
        }
        return text
    }
}

@MainActor
enum Keys {
    private static let functionKeys: [UInt16: Int] = [122: 1, 120: 2, 99: 3, 118: 4, 96: 5, 97: 6, 98: 7, 100: 8, 101: 9, 109: 10, 103: 11, 111: 12]
    private static let digitKeys: [UInt16: Int] = [18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9, 29: 10]

    /// Returns true when the key was used.
    static func handle(_ event: NSEvent, _ app: AppModel) -> Bool {
        // Quick Look is a window of its own; F3 closes it again.
        guard app.sheet == nil, event.window == nil || event.window === app.window || event.window is QLPreviewPanel,
              event.window?.attachedSheet == nil else { return false }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let function = functionKeys[event.keyCode]
        let isTyping = event.window?.firstResponder is NSText
        if isTyping && function == nil { return false }

        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        for action in Action.allCases {
            guard let shortcut = action.shortcut else { continue }
            // "+" needs Shift on most keyboards.
            let isPlus = if case .char("=") = shortcut.key { key == "+" } else { false }
            guard shortcut.modifiers == (isPlus ? flags.subtracting(.shift) : flags) else { continue }
            let hit = switch shortcut.key {
            case .f(let n): function == n
            case .char(let c): key == String(c) || c == "=" && (key == "+" || event.keyCode == 69) || c == "-" && event.keyCode == 78
            case .enter: event.keyCode == 36 || event.keyCode == 76
            case .tab: event.keyCode == 48
            }
            guard hit else { continue }
            if action == .closeTab && app.active.tabs.count < 2 { return false } // closes the window instead
            app.perform(action)
            return true
        }
        if flags == [.control, .shift], event.keyCode == 48 { app.active.nextTab(); return true }
        let number: Int? = if flags.isEmpty || flags == .shift { function }
            else if flags == .command { event.keyCode == 15 ? 12 : digitKeys[event.keyCode] }
            // macOS keeps F11 for showing the desktop, so hidden files also have Finder's shortcut.
            else if flags == [.command, .shift], event.keyCode == 47 { Command.hidden.rawValue }
            else { nil }
        guard let command = number.flatMap(Command.init(rawValue:)) else { return false }
        app.perform(command, shift: flags == .shift)
        return true
    }
}
