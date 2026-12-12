import AppKit
import SwiftUI

@main
struct DwupanelApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    private let app = AppModel.shared
    private let loc = Localizer.shared

    var body: some Scene {
        Window("Dwupanel", id: "main") {
            MainView(app: app)
                .frame(minWidth: 860, minHeight: 460)
        }
        .defaultSize(width: 1180, height: 720)
        .windowToolbarStyle(.unifiedCompact(showsTitle: false))
        .commands {
            CommandGroup(replacing: .newItem) { ActionItems(actions: [.newTab, .closeTab, .nextTab], app: app) }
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
            CommandMenu(loc("menu.marking")) { ActionItems(actions: Action.marking, app: app) }
            CommandMenu(loc("menu.tools")) {
                ForEach(Action.files.indices, id: \.self) { group in
                    if group > 0 { Divider() }
                    ActionItems(actions: Action.files[group], app: app)
                }
            }
            CommandGroup(before: .toolbar) {
                ActionItems(actions: Action.view[0], app: app)
                Divider()
            }
            CommandMenu(loc("menu.go")) {
                ActionItems(actions: Action.places, app: app)
                Divider()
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
                    Button(loc("nav.sameFolder")) { app.other.go(to: app.active.path) }.keyboardShortcut("o", modifiers: [.command, .shift])
                    Button(loc("nav.swap")) {
                        let (l, r) = (app.left.place, app.right.place)
                        app.left.show(r)
                        app.right.show(l)
                    }.keyboardShortcut("u")
                }
                .disabled(app.sheet != nil)
            }
        }
    }
}

/// Menu entries show their shortcut; pressing it is handled by `Keys`, also where a menu cannot (F keys with fn).
private struct ActionItems: View {
    let actions: [Action]
    let app: AppModel
    var body: some View {
        ForEach(actions) { action in
            Button(Localizer.shared(action.titleKey)) { app.perform(action) }
                .keyboardShortcut(action.shortcut?.swiftUI)
                .disabled(app.sheet != nil || !app.isEnabled(action))
        }
    }
}

private extension Action.Shortcut {
    var swiftUI: KeyboardShortcut {
        let key: KeyEquivalent = switch key {
        case .f(let n): KeyEquivalent(Character(UnicodeScalar(UInt32(NSF1FunctionKey + n - 1))!))
        case .char(let c): KeyEquivalent(c)
        case .enter: .return
        case .tab: .tab
        }
        var m: EventModifiers = []
        if modifiers.contains(.command) { m.insert(.command) }
        if modifiers.contains(.option) { m.insert(.option) }
        if modifiers.contains(.shift) { m.insert(.shift) }
        if modifiers.contains(.control) { m.insert(.control) }
        return KeyboardShortcut(key, modifiers: m)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var monitor: Any?
    func applicationDidFinishLaunching(_ notification: Notification) {
        let app = AppModel.shared
        NSApp.appearance = app.appearance.nsAppearance
        NSWindow.allowsAutomaticWindowTabbing = false
        // F1–F12, and ⌘1–⌘0 for keyboards where the top row controls brightness and sound.
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            nonisolated(unsafe) let event = event
            let isHandled = MainActor.assumeIsolated { Keys.handle(event, app) }
            return isHandled ? nil : event
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let jobs = AppModel.shared.runningJobs
        guard !jobs.isEmpty else { return .terminateNow }
        let loc = Localizer.shared
        let alert = NSAlert()
        alert.messageText = loc("quit.title")
        alert.informativeText = loc("quit.text")
        alert.addButton(withTitle: loc("quit.stay"))
        alert.addButton(withTitle: loc("quit.leave"))
        guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        // Let the engine clean up its unfinished file first.
        jobs.forEach { $0.cancel() }
        Task {
            while !AppModel.shared.runningJobs.isEmpty { try? await Task.sleep(for: .milliseconds(50)) }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
