import AppKit
import SwiftUI

/// The Settings window: native toolbar-style tabs (NSTabViewController), each pane a SwiftUI view.
/// Created on first use only; not restored at launch.
@MainActor
final class SettingsWindow: NSObject, NSWindowDelegate {
    static let shared = SettingsWindow()
    private var window: NSWindow?
    private var tabs: SettingsTabController?

    func show(state: AppState) {
        StatusBarController.shared.closePanel()
        if window == nil {
            let tabs = SettingsTabController(state: state)
            let w = NSWindow(contentViewController: tabs)
            w.styleMask = [.titled, .closable, .miniaturizable]
            w.toolbarStyle = .preference
            w.isRestorable = false
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.center()
            window = w
            self.tabs = tabs
        }
        tabs?.select(state.settingsTab)   // e.g. About from the right-click menu
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

private final class SettingsTabController: NSTabViewController {
    private let state: AppState

    init(state: AppState) {
        self.state = state
        super.init(nibName: nil, bundle: nil)
        tabStyle = .toolbar
        canPropagateSelectedChildViewControllerTitle = true
        add("devices", "Devices", "hifispeaker.2", DevicesPane())
        add("shortcuts", "Shortcuts", "keyboard", ShortcutsPane())
        add("general", "General", "gearshape", GeneralPane())
        add("about", "About", "info.circle", AboutPane())
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func add<V: View>(_ id: String, _ label: String, _ symbol: String, _ pane: V) {
        let host = NSHostingController(rootView: pane.settingsPaneSize().environmentObject(state))
        host.sizingOptions = [.preferredContentSize]
        host.title = label
        let item = NSTabViewItem(viewController: host)
        item.identifier = id
        item.label = label
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        addTabViewItem(item)
    }

    func select(_ id: String) {
        guard let i = tabViewItems.firstIndex(where: { ($0.identifier as? String) == id }),
              selectedTabViewItemIndex != i else { return }
        selectedTabViewItemIndex = i
    }

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        if let id = tabViewItem?.identifier as? String, state.settingsTab != id { state.settingsTab = id }
    }
}
