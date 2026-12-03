import AppKit
import SwiftUI
import Combine

/// Owns the menu bar item. Left click toggles the MeiSound popup, right click (or Control-click)
/// shows the Settings / About / Quit menu.
///
/// This replaces SwiftUI's `MenuBarExtra(.window)`: that scene gives no access to its window,
/// so a right-click menu needed an event-monitor hack, and on current macOS its window came out
/// with square corners, a gap under the menu bar and a background panel that didn't match the
/// content size. Here the popup is our own panel, so its shape and position are ours.
@MainActor
final class StatusBarController: NSObject {
    static let shared = StatusBarController()

    private var statusItem: NSStatusItem?
    private var panel: PopupPanel?
    private weak var state: AppState?
    private var iconSub: AnyCancellable?
    private var lastIconKey = ""
    private var monitors: [Any] = []

    static let cornerRadius: CGFloat = 12

    func install(state: AppState) {
        guard statusItem == nil else { return }
        self.state = state
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.target = self
        item.button?.action = #selector(clicked(_:))
        item.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        statusItem = item
        updateIcon()
        // Icon follows output 1 (mute / volume / device icon).
        iconSub = state.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateIcon() }
    }

    // MARK: Icon

    private func updateIcon() {
        guard let state, let button = statusItem?.button else { return }
        let sym = state.menuBarSymbol
        let value: Double? = sym == "speaker.wave.3.fill" ? Double(state.output1Volume) : nil
        // Redraw only when something visible changed (volume in 1% steps).
        let key = "\(sym)|\(value.map { Int(($0 * 100).rounded()) } ?? -1)"
        guard key != lastIconKey else { return }
        lastIconKey = key
        // Constant-size image: speaker.slash and speaker.wave.3 have different widths, and a
        // changing width makes the whole status item shift sideways.
        button.image = SymbolImage.fixed(sym, box: NSSize(width: 24, height: 16), pointSize: 14, variableValue: value)
    }

    // MARK: Clicks

    @objc private func clicked(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else { return }
        if event.type == .rightMouseDown || event.modifierFlags.contains(.control) {
            closePanel()
            showContextMenu()
        } else if panel?.isVisible == true {
            closePanel()
        } else if Date().timeIntervalSince(lastOutsideClose) < 0.3 {
            // This same click already closed the popup through the outside-click monitor.
        } else {
            openPanel()
        }
    }

    private func showContextMenu() {
        guard let item = statusItem else { return }
        let menu = NSMenu()
        let settings = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        let about = NSMenuItem(title: "About MeiSound", action: #selector(openAbout), keyEquivalent: "")
        about.target = self
        menu.addItem(about)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit MeiSound", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        menu.addItem(quit)
        // Attaching the menu for one click gives the standard position and highlight.
        item.menu = menu
        item.button?.performClick(nil)
        item.menu = nil
    }

    @objc private func openSettings() { state?.openSettings() }
    @objc private func openAbout() { state?.openSettings(tab: "about") }

    /// Our item's rect in screen coordinates, spanning the menu bar's height; nil when the
    /// item isn't in the menu bar (hidden, or pushed behind the notch).
    var itemScreenRect: NSRect? {
        guard let button = statusItem?.button, let w = button.window, w.frame.height > 0 else { return nil }
        let r = w.convertToScreen(button.convert(button.bounds, to: nil))
        let rect = NSRect(x: r.minX, y: w.frame.minY, width: r.width, height: w.frame.height)
        return NSScreen.screens.contains(where: { $0.frame.intersects(rect) }) ? rect : nil
    }

    /// Highlight the item while the volume popup shows (as macOS does for its own items).
    func setHUDHighlight(_ on: Bool) {
        guard panel?.isVisible != true else { return }
        statusItem?.button?.highlight(on)
    }

    // MARK: Popup

    func openPanel() {
        guard let state, let button = statusItem?.button, let buttonWindow = button.window else { return }
        state.refreshBluetooth()
        let panel = self.panel ?? makePanel()
        self.panel = panel
        // Fresh SwiftUI content each time, like a menu: onAppear runs, drag state resets.
        let hosting = SizingHostingView(rootView: AnyView(MenuView().environmentObject(state)))
        hosting.onSizeChange = { [weak self] in self?.fitPanel() }
        panel.setContent(hosting)
        // x from the button, top from the status bar window, which spans the full menu bar
        // height (the button itself can be shorter and would leave a gap).
        let buttonRect = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        anchor = NSRect(x: buttonRect.minX, y: buttonWindow.frame.minY,
                        width: buttonRect.width, height: buttonWindow.frame.height)
        if anchor.height <= 0 || !NSScreen.screens.contains(where: { $0.frame.intersects(anchor) }),
           let screen = NSScreen.main {
            // Item hidden (e.g. behind the notch): open under the pointer, below the menu bar.
            anchor = NSRect(x: NSEvent.mouseLocation.x, y: screen.visibleFrame.maxY, width: 0, height: 0)
        }
        fitPanel()
        panel.makeKeyAndOrderFront(nil)
        button.highlight(true)
        // The button's own mouse-up handling can clear the highlight; set it again after.
        DispatchQueue.main.async { [weak self] in
            if self?.panel?.isVisible == true { button.highlight(true) }
        }
        startMonitors()
    }

    /// Point (screen coordinates) on our menu bar item.
    private func isOnStatusItem(_ p: NSPoint) -> Bool {
        guard let r = itemScreenRect else { return false }
        return r.insetBy(dx: -2, dy: -2).contains(p)
    }

    /// When a click outside last closed the popup: a click on the icon right after must not
    /// reopen it (backup for when the click wasn't recognised as being on the icon).
    private var lastOutsideClose = Date.distantPast

    func closePanel() {
        guard let panel, panel.isVisible else { return }
        stopMonitors()
        panel.orderOut(nil)
        // Drop the SwiftUI content on the next turn: closePanel can be called from a button
        // action inside it.
        DispatchQueue.main.async { if !panel.isVisible { panel.setContent(nil) } }
        statusItem?.button?.highlight(false)
    }

    /// Status item rect in screen coordinates, captured when the popup opens.
    private var anchor: NSRect = .zero

    /// Size the panel to its content and place it flush under the menu bar item:
    /// left edge on the item, kept on screen.
    private func fitPanel() {
        guard let panel, let hosting = panel.hosting else { return }
        let size = hosting.fittingSize
        guard size.width > 0, size.height > 0 else { return }
        let screen = NSScreen.screens.first(where: { $0.frame.intersects(anchor.insetBy(dx: 0, dy: -1)) }) ?? NSScreen.main
        let screenFrame = screen?.frame ?? .zero
        var x = anchor.minX
        x = min(x, screenFrame.maxX - size.width - 6)
        x = max(x, screenFrame.minX + 6)
        let top = anchor.minY   // bottom of the menu bar
        let frame = NSRect(x: x.rounded(), y: (top - size.height).rounded(), width: size.width, height: size.height)
        if panel.frame != frame {
            panel.setFrame(frame, display: true)
            panel.invalidateShadow()
        }
    }

    private func makePanel() -> PopupPanel {
        let p = PopupPanel()
        p.onCancel = { [weak self] in self?.closePanel() }
        return p
    }

    // MARK: Dismissal

    private func startMonitors() {
        stopMonitors()
        // Clicks in other apps close the popup, like a menu.
        // On current macOS the menu bar item is drawn by another process, so a click on our own
        // icon arrives here too: leave those to the icon's action, which toggles.
        if let g = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isOnStatusItem(NSEvent.mouseLocation) else { return }
                if self.panel?.isVisible == true { self.lastOutsideClose = Date() }
                self.closePanel()
            }
        }) { monitors.append(g) }
        // Clicks in our other windows (Settings) too; not in menus the popup opened, and not on
        // the status item (its own action toggles).
        if let l = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, let w = event.window else { return }
                if w === self.panel || w === self.statusItem?.button?.window { return }
                if self.isOnStatusItem(NSEvent.mouseLocation) { return }
                if w.level.rawValue >= NSWindow.Level.popUpMenu.rawValue { return }  // a menu
                self.closePanel()
            }
            return event
        }) { monitors.append(l) }
    }

    private func stopMonitors() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
    }
}

/// Borderless panel with the system's rounded menu bar window look.
final class PopupPanel: NSPanel {
    var onCancel: (() -> Void)?
    private(set) var hosting: NSView?
    private let background: NSView
    private let contentContainer: NSView

    init() {
        let rect = NSRect(x: 0, y: 0, width: 380, height: 200)
        // The material menu bar windows use (as in Little Snitch, iStat Menus), not a glass view:
        // the glass view's edge and its own shadow showed as a dark rim. The rounded shape comes
        // from a mask image, so the window's standard shadow follows the rounded corners.
        let fx = NSVisualEffectView(frame: rect)
        fx.material = .menu
        fx.blendingMode = .behindWindow
        fx.state = .active
        // Hidden switch for comparing looks: `defaults write com.meisound.app PopupStyle titled`
        // gives a titled panel (window server corners, hairline and shadow); default is a
        // borderless panel with a rounded mask.
        let titled = UserDefaults.standard.string(forKey: "PopupStyle") == "titled"
        if !titled { fx.maskImage = PopupPanel.roundedMask(radius: StatusBarController.cornerRadius) }
        background = fx
        contentContainer = fx
        super.init(contentRect: rect,
                   styleMask: titled ? [.titled, .fullSizeContentView, .nonactivatingPanel] : [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        if titled {
            titleVisibility = .hidden
            titlebarAppearsTransparent = true
            titlebarSeparatorStyle = .none
            for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { standardWindowButton(b)?.isHidden = true }
        }
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .statusBar
        isMovable = false
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        isReleasedWhenClosed = false
        animationBehavior = .utilityWindow
        background.autoresizingMask = [.width, .height]
        contentView = background
    }

    func setContent(_ view: NSView?) {
        hosting?.removeFromSuperview()
        hosting = view
        guard let view else { return }
        view.frame = contentContainer.bounds
        view.autoresizingMask = [.width, .height]
        contentContainer.addSubview(view)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Stretchable rounded-rectangle mask for the visual effect view.
    static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

/// Hosting view that reports when its SwiftUI content wants a different size.
final class SizingHostingView: NSHostingView<AnyView> {
    var onSizeChange: (() -> Void)?

    required init(rootView: AnyView) {
        super.init(rootView: rootView)
        sizingOptions = [.intrinsicContentSize]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        DispatchQueue.main.async { [weak self] in self?.onSizeChange?() }
    }
}

