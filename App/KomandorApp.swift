import AppKit
import SwiftUI

@main
struct KomandorApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    private let app = AppModel.shared
    private let loc = Localizer.shared

    var body: some Scene {
        Window("Komandor", id: "main") {
            MainView(app: app)
                .frame(minWidth: 860, minHeight: 460)
        }
        .defaultSize(width: 1180, height: 720)
        .windowToolbarStyle(.unifiedCompact(showsTitle: false))
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .help) {
                Button(loc("cmd.help")) { app.perform(.help) }
            }
            CommandMenu(loc("menu.operations")) {
                ForEach(Command.allCases) { command in
                    Button(loc(command.titleKey)) { app.perform(command) }
                        .keyboardShortcut(KeyEquivalent(Character(UnicodeScalar(UInt32(NSF1FunctionKey + command.rawValue - 1))!)), modifiers: [])
                        .disabled(app.sheet != nil)
                }
            }
            CommandMenu(loc("menu.go")) {
                Group {
                    Button(loc("nav.back")) { app.active.goBack() }.keyboardShortcut("[")
                    Button(loc("nav.forward")) { app.active.goForward() }.keyboardShortcut("]")
                    Button(loc("nav.up")) { app.active.goUp() }
                    Divider()
                    Button(loc("nav.home")) { app.active.go(to: NSHomeDirectory()) }.keyboardShortcut("h", modifiers: [.command, .shift])
                    Button(loc("nav.goto")) {
                        app.sheet = .prompt(Prompt(purpose: .goTo, initial: app.active.path))
                    }.keyboardShortcut("l")
                    Divider()
                    Button(loc("nav.sameFolder")) { app.other.go(to: app.active.path) }.keyboardShortcut("=")
                    Button(loc("nav.swap")) {
                        let (l, r) = (app.left.path, app.right.path)
                        app.left.go(to: r)
                        app.right.go(to: l)
                    }.keyboardShortcut("u")
                }
                .disabled(app.sheet != nil)
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var monitor: Any?
    private static let functionKeys: [UInt16: Int] = [122: 1, 120: 2, 99: 3, 118: 4, 96: 5, 97: 6, 98: 7, 100: 8, 101: 9, 109: 10, 103: 11, 111: 12]
    private static let digitKeys: [UInt16: Int] = [18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9, 29: 10, 15: 12]

    func applicationDidFinishLaunching(_ notification: Notification) {
        let app = AppModel.shared
        NSApp.appearance = app.appearance.nsAppearance
        NSWindow.allowsAutomaticWindowTabbing = false
        // F1–F12, and ⌘1–⌘0 for keyboards where the top row controls brightness and sound.
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            nonisolated(unsafe) let event = event
            let isHandled = MainActor.assumeIsolated {
                guard app.sheet == nil, event.window?.attachedSheet == nil else { return false }
                let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
                let number: Int? = if flags.isEmpty || flags == .shift { Self.functionKeys[event.keyCode] }
                    else if flags == .command { Self.digitKeys[event.keyCode] }
                    // macOS keeps F11 for showing the desktop, so the last two have Finder-style shortcuts.
                    else if flags == [.command, .shift], event.keyCode == 47 { Command.hidden.rawValue }
                    else { nil }
                guard let command = number.flatMap(Command.init(rawValue:)) else { return false }
                app.perform(command, shift: flags == .shift)
                return true
            }
            return isHandled ? nil : event
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard case .transfer(let model) = AppModel.shared.sheet, model.phase == .running else { return .terminateNow }
        let loc = Localizer.shared
        let alert = NSAlert()
        alert.messageText = loc("quit.title")
        alert.informativeText = loc("quit.text")
        alert.addButton(withTitle: loc("quit.stay"))
        alert.addButton(withTitle: loc("quit.leave"))
        guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        // Let the engine clean up its unfinished file first.
        model.cancel()
        Task {
            while model.phase == .running { try? await Task.sleep(for: .milliseconds(50)) }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
