import AppKit
import SwiftUI

/// Volume popup in the style of the macOS 27 one: a Liquid Glass capsule right under the menu
/// bar, centred under the menu bar item it belongs to (ours: MeiSound's speaker icon, which is
/// highlighted while the popup shows), with a symbol, 16 segments and a value label.
///
/// Measured from a recording of the native brightness popup (2560×1440 @2x display):
/// 296×64 pt, corner radius ~30 pt (almost a capsule), 10 pt below the menu bar, centred under
/// its menu bar item, clear glass.
@MainActor
final class VolumeHUD {
    static let shared = VolumeHUD()

    static let size = NSSize(width: 296, height: 64)
    static let cornerRadius: CGFloat = 30
    static let gapBelowMenuBar: CGFloat = 10

    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?
    private let model = HUDModel()
    /// Bumped on every show, so a fade-out that was already running can't hide a popup
    /// that has been shown again since.
    private var generation = 0

    func show(symbol: String, level: Float, muted: Bool) {
        let m = muted || level <= 0.0001
        if model.symbol != symbol { model.symbol = symbol }
        if model.level != level { model.level = level }
        if model.muted != m { model.muted = m }

        generation += 1
        let p = panel ?? makePanel()
        panel = p
        position(p)
        if !p.isVisible {
            p.alphaValue = 0
            p.orderFrontRegardless()
            p.invalidateShadow()
        }
        StatusBarController.shared.setHUDHighlight(true)
        if p.alphaValue < 1 {
            // Fade in (or cancel a running fade-out); already fully visible means just update values.
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.15
                p.animator().alphaValue = 1
            }
        }
        hideWork?.cancel()
        let gen = generation
        let work = DispatchWorkItem { [weak self] in self?.hide(gen) }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    private func hide(_ gen: Int) {
        guard let p = panel, gen == generation else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.35
            p.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, gen == self.generation else { return }
                p.orderOut(nil)
                StatusBarController.shared.setHUDHighlight(false)
            }
        })
    }

    private func makePanel() -> NSPanel {
        let rect = NSRect(origin: .zero, size: Self.size)
        let p = ActiveGlassPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .statusBar
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        let hosting = NSHostingView(rootView: HUDView(model: model))
        hosting.frame = rect
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: rect)
            // Clear glass, like the system's own popup: see-through, light blur, no tint. Regular
            // glass adds a dark fill (the system "tinted" amount), which made it look solid.
            glass.style = .clear
            glass.cornerRadius = Self.cornerRadius
            glass.contentView = hosting
            p.contentView = glass
        } else {
            let fx = NSVisualEffectView(frame: rect)
            fx.material = .hudWindow
            fx.blendingMode = .behindWindow
            fx.state = .active
            fx.wantsLayer = true
            fx.layer?.cornerRadius = Self.cornerRadius
            fx.layer?.cornerCurve = .continuous
            fx.layer?.masksToBounds = true
            hosting.autoresizingMask = [.width, .height]
            fx.addSubview(hosting)
            p.contentView = fx
        }
        return p
    }

    /// Centred under the anchor item, a fixed gap below the menu bar, kept on that screen.
    private func position(_ p: NSPanel) {
        let size = Self.size
        let (anchorX, menuBarBottom, screen) = Self.anchor()
        let sf = screen.frame
        var x = anchorX - size.width / 2
        x = max(sf.minX + 8, min(x, sf.maxX - size.width - 8))
        let frame = NSRect(x: x.rounded(), y: (menuBarBottom - Self.gapBelowMenuBar - size.height).rounded(),
                           width: size.width, height: size.height)
        if p.frame != frame { p.setFrame(frame, display: true) }
    }

    /// Where the popup hangs from: our status item; if it isn't in the menu bar (hidden, or
    /// pushed behind the notch), Control Center's item; else the top right of the main screen.
    private static func anchor() -> (x: CGFloat, menuBarBottom: CGFloat, screen: NSScreen) {
        if let r = StatusBarController.shared.itemScreenRect,
           let s = NSScreen.screens.first(where: { $0.frame.intersects(r) }) {
            return (r.midX, r.minY, s)
        }
        let screen = NSScreen.main ?? NSScreen.screens[0]
        let bottom = screen.visibleFrame.maxY
        if let cc = controlCenterItemMidX(on: screen) { return (cc, bottom, screen) }
        return (screen.frame.maxX - 160, bottom, screen)
    }

    /// Control Center's menu bar item, via Accessibility (only if MeiSound has that permission).
    private static func controlCenterItemMidX(on screen: NSScreen) -> CGFloat? {
        guard AXIsProcessTrusted(),
              let cc = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.controlcenter").first
        else { return nil }
        let app = AXUIElementCreateApplication(cc.processIdentifier)
        var bar: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, "AXExtrasMenuBar" as CFString, &bar) == .success, let bar else { return nil }
        var kids: CFTypeRef?
        guard AXUIElementCopyAttributeValue(bar as! AXUIElement, kAXChildrenAttribute as CFString, &kids) == .success,
              let items = kids as? [AXUIElement] else { return nil }
        for item in items {
            var ident: CFTypeRef?
            AXUIElementCopyAttributeValue(item, kAXIdentifierAttribute as CFString, &ident)
            guard (ident as? String)?.contains("controlcenter") == true else { continue }
            var pos: CFTypeRef?, size: CFTypeRef?
            AXUIElementCopyAttributeValue(item, kAXPositionAttribute as CFString, &pos)
            AXUIElementCopyAttributeValue(item, kAXSizeAttribute as CFString, &size)
            var p = CGPoint.zero, s = CGSize.zero
            if let pos { AXValueGetValue(pos as! AXValue, .cgPoint, &p) }
            if let size { AXValueGetValue(size as! AXValue, .cgSize, &s) }
            guard s.width > 0 else { continue }
            let midX = p.x + s.width / 2   // AX uses top-left origin; x is the same
            if midX >= screen.frame.minX && midX <= screen.frame.maxX { return midX }
        }
        return nil
    }
}

/// Panel whose glass always renders in its active look.
///
/// Liquid Glass draws a flatter, more opaque "inactive" variant (no refraction, heavier blur)
/// in windows that don't have the active appearance, i.e. any window that isn't key. The
/// volume popup never becomes key (it must not take keyboard focus), so without this it looked
/// like a flat grey slab. AppKit asks the window `_hasActiveAppearance`; answering yes gives the
/// same glass as the system's own popups, which still follows the system Liquid Glass and
/// Reduce Transparency settings. If a future macOS stops asking, this just has no effect.
final class ActiveGlassPanel: NSPanel {
    @objc func _hasActiveAppearance() -> Bool { true }
    @objc func _hasActiveAppearanceIgnoringKeyFocus() -> Bool { true }
}

final class HUDModel: ObservableObject {
    @Published var symbol = "speaker.wave.2.fill"
    @Published var level: Float = 0.5
    @Published var muted = false
}

private struct HUDView: View {
    @ObservedObject var model: HUDModel
    @Environment(\.colorScheme) private var scheme
    /// Plain white/black like Apple's popup (`.primary` on glass gets vibrancy and turns grey).
    private var ink: Color { scheme == .dark ? .white : .black }
    private let segments = 16
    // Layout measured from the native popup (see VolumeHUD).
    private let barLeading: CGFloat = 52
    private let barTrailing: CGFloat = 32
    private let segmentGap: CGFloat = 2
    private let segmentHeight: CGFloat = 3

    var body: some View {
        let level = CGFloat(model.muted ? 0 : max(0, min(1, model.level)))
        let barWidth = VolumeHUD.size.width - barLeading - barTrailing
        ZStack(alignment: .topLeading) {
            Image(systemName: model.muted ? "speaker.slash.fill" : model.symbol)
                .font(.system(size: 22, weight: .regular))
                .frame(width: 30, height: 30)
                .position(x: 18 + 15, y: VolumeHUD.size.height / 2)
            // 16 segments; the one at the edge fills partially, so quarter steps show.
            HStack(spacing: segmentGap) {
                ForEach(0..<segments, id: \.self) { i in
                    let fill = max(0, min(1, level * CGFloat(segments) - CGFloat(i)))
                    Capsule().fill(ink.opacity(0.2))
                        .overlay(alignment: .leading) {
                            GeometryReader { g in
                                Capsule().fill(ink).frame(width: g.size.width * fill)
                            }
                        }
                        .frame(height: segmentHeight)
                }
            }
            .frame(width: barWidth)
            .position(x: barLeading + barWidth / 2, y: VolumeHUD.size.height / 2)
            // Value label: a small pill with a pointer, above the end of the fill.
            ValuePill(text: model.muted ? "Muted" : "\(Int((level * 100).rounded()))%", dark: scheme == .dark)
                .position(x: barLeading + max(20, min(barWidth - 20, barWidth * level)),
                          y: VolumeHUD.size.height / 2 - 15)
        }
        .foregroundStyle(ink)
        .frame(width: VolumeHUD.size.width, height: VolumeHUD.size.height)
        .transaction { $0.animation = nil } // values snap; no implicit animations fighting each other
    }
}

/// "56%" pill with a little pointer underneath, light and quiet like the native one.
private struct ValuePill: View {
    let text: String
    let dark: Bool
    var body: some View {
        let fill = dark ? Color.white.opacity(0.72) : Color.black.opacity(0.55)
        VStack(spacing: 0) {
            Text(text)
                .font(.system(size: 10.5, weight: .regular).monospacedDigit())
                .foregroundStyle(dark ? Color.black.opacity(0.7) : Color.white)
                .padding(.horizontal, 6).frame(height: 14)
                .background(Capsule().fill(fill))
            Triangle().fill(fill).frame(width: 6, height: 3)
        }
        .fixedSize()
    }
}

private struct Triangle: Shape {
    func path(in r: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: r.minX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
            p.addLine(to: CGPoint(x: r.midX, y: r.maxY))
            p.closeSubpath()
        }
    }
}
