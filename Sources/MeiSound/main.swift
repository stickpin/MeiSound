import AppKit

// Plain AppKit lifecycle: menu bar item only, nothing opens at launch. (A SwiftUI App needs at
// least one scene, and on current macOS its lone Settings scene opened an empty window at launch.)
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.mainMenu = AppDelegate.makeMainMenu()
    withExtendedLifetime(delegate) { app.run() }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var state: AppState?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Two copies would both tap the same apps and fight over routing.
        guard SingleInstance.acquire() else { NSApp.terminate(nil); return }
        let state = AppState()
        self.state = state
        state.openSettingsAction = { [weak state] in
            guard let state else { return }
            SettingsWindow.shared.show(state: state)
        }
        StatusBarController.shared.install(state: state)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    @objc func showSettings(_ sender: Any?) { state?.openSettings() }

    /// Not visible (agent app), but gives the Settings window ⌘W and copy/paste in text fields.
    static func makeMainMenu() -> NSMenu {
        let main = NSMenu()
        func submenu(_ title: String, _ items: [NSMenuItem]) {
            let m = NSMenu(title: title)
            items.forEach(m.addItem)
            let host = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            host.submenu = m
            main.addItem(host)
        }
        func item(_ t: String, _ a: Selector, _ k: String, _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let i = NSMenuItem(title: t, action: a, keyEquivalent: k)
            i.keyEquivalentModifierMask = mods
            return i
        }
        submenu("MeiSound", [
            item("Settings…", #selector(showSettings(_:)), ","),
            .separator(),
            item("Quit MeiSound", #selector(NSApplication.terminate(_:)), "q"),
        ])
        submenu("Edit", [
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
        ])
        submenu("Window", [
            item("Close", #selector(NSWindow.performClose(_:)), "w"),
        ])
        return main
    }
}

/// Makes sure only one MeiSound runs, whichever copy of the app it is.
@MainActor
enum SingleInstance {
    private static var lockFD: Int32 = -1

    /// True when this copy may run. Otherwise asks the user, and may quit the other copy.
    static func acquire() -> Bool {
        if tryLock() && others().isEmpty { return true }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "MeiSound is already running"
        alert.informativeText = "Another copy of MeiSound is open. Use the speaker icon in the menu bar."
        alert.addButton(withTitle: "OK")
        let other = others()
        if !other.isEmpty { alert.addButton(withTitle: "Quit the Other Copy and Use This One") }
        guard alert.runModal() == .alertSecondButtonReturn else { return false }
        other.forEach { $0.terminate() }
        // Wait for it to exit (it saves settings on the way out), then take the lock.
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if others().isEmpty && tryLock() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        other.forEach { $0.forceTerminate() }
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        return tryLock()
    }

    /// Other running MeiSound processes, matched by bundle ID.
    private static func others() -> [NSRunningApplication] {
        let me = ProcessInfo.processInfo.processIdentifier
        let id = Bundle.main.bundleIdentifier ?? "com.meisound.app"
        return NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .filter { $0.processIdentifier != me && !$0.isTerminated }
    }

    /// Exclusive lock file, held until exit. Also catches copies with another bundle ID.
    private static func tryLock() -> Bool {
        if lockFD >= 0 { return true }
        let url = SettingsStore.url.deletingLastPathComponent().appendingPathComponent(".lock")
        let fd = open(url.path, O_RDWR | O_CREAT, 0o644)
        guard fd >= 0 else { return true }   // can't create the file: don't block launching
        if flock(fd, LOCK_EX | LOCK_NB) == 0 { lockFD = fd; return true }
        close(fd)
        return false
    }
}
