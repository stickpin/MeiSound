import AppKit
import ApplicationServices
import os

private let log = Logger(subsystem: "MeiSound", category: "MediaKeys")

/// Intercepts the hardware volume keys (F10/F11/F12) so MeiSound can send them to an
/// output other than the macOS default. Needs Accessibility permission, so it only runs
/// when the user picks "Mac volume keys" for output 2 (or for an output 1 device
/// without hardware volume).
final class MediaKeyTap {
    enum Key { case up, down, mute }

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    var onKey: ((Key, _ fine: Bool) -> Void)?
    /// Called when a volume key press was taken by another app before reaching our tap, with the
    /// apps that could have taken it; called with [] once keys reach us again.
    var onConflicts: (([KeyTapApp]) -> Void)?
    /// Listen-only tap at the hardware level, ahead of every app's tap: sees each key press, so a
    /// press that never reaches our tap shows that another app took it.
    private var watchTap: CFMachPort?
    private var watchSource: CFRunLoopSource?
    private var lastSeenAtHID: Date?
    private var lastSeenByUs: Date?
    private var conflictShown = false
    /// Reported on every check: false when Accessibility permission is missing.
    var onPermission: ((Bool) -> Void)?
    /// True while the tap should be running (between start() and stop()).
    private var wanted = false
    private var watchdog: Timer?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    var isRunning: Bool { tap != nil }

    static func hasPermission(prompt: Bool) -> Bool {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(opts)
    }

    func start() {
        wanted = true
        startObserving()
        createTap(prompt: true)
    }

    func stop() {
        wanted = false
        stopObserving()
        destroyTap()
    }

    /// macOS can switch the tap off (screen lock, sleep, secure input, a slow moment) without
    /// telling us; the volume keys then go back to macOS and its popup. So: rebuild the tap
    /// after unlock/wake, and check it every few seconds while it should be on.
    private func startObserving() {
        guard observers.isEmpty else { return }
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.sessionDidBecomeActiveNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.didWakeNotification] {
            observers.append((ws, ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.rebuildSoon()
            }))
        }
        let dnc = DistributedNotificationCenter.default()
        observers.append((dnc, dnc.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            self?.rebuildSoon()
        }))
        watchdog = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.check() }
    }

    private func stopObserving() {
        for (center, o) in observers { center.removeObserver(o) }
        observers.removeAll()
        watchdog?.invalidate()
        watchdog = nil
    }

    private func rebuildSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self, self.wanted else { return }
            log.notice("Rebuilding volume key tap after wake/unlock")
            self.destroyTap()
            self.createTap(prompt: false)
        }
    }

    private func check() {
        guard wanted else { return }
        onPermission?(MediaKeyTap.hasPermission(prompt: false))
        if let t = tap, CFMachPortIsValid(t) {
            if !CGEvent.tapIsEnabled(tap: t) {
                log.notice("Volume key tap found disabled; re-enabling")
                CGEvent.tapEnable(tap: t, enable: true)
            }
            if let other = Self.tapAheadOfOurs() {
                // Another app's tap now sees the media keys before ours and can eat them (e.g.
                // BetterDisplay re-creates its tap after unlock). Re-insert ours at the head.
                log.notice("Another media key tap (\(other, privacy: .public)) is ahead of ours; re-inserting at the head")
                destroyTap()
                createTap(prompt: false)
            }
        } else {
            log.notice("Volume key tap missing or invalid; recreating")
            destroyTap()
            createTap(prompt: false)
        }
    }

    /// Name of another process's media key tap (one that can swallow events) that comes before
    /// ours in the session's tap chain, if any. The tap list is in chain order.
    private static func tapAheadOfOurs() -> String? {
        var n: UInt32 = 0
        guard CGGetEventTapList(0, nil, &n) == .success, n > 0 else { return nil }
        var list = [CGEventTapInformation](repeating: CGEventTapInformation(), count: Int(n))
        guard CGGetEventTapList(n, &list, &n) == .success else { return nil }
        let me = getpid()
        let sysDefined: CGEventMask = 1 << 14
        for t in list.prefix(Int(n)) where t.eventsOfInterest & sysDefined != 0 && t.tapPoint == .cgSessionEventTap {
            if t.tappingProcess == me { return nil }                 // ours comes first
            guard t.enabled, t.options == .defaultTap else { continue } // listen-only taps can't eat keys
            return NSRunningApplication(processIdentifier: t.tappingProcess)?.localizedName ?? "pid \(t.tappingProcess)"
        }
        return nil
    }

    /// Other apps with an enabled media key tap that can swallow events.
    static func otherKeyTaps(onlyAheadOfOurs: Bool = false) -> [KeyTapApp] {
        var n: UInt32 = 0
        guard CGGetEventTapList(0, nil, &n) == .success, n > 0 else { return [] }
        var list = [CGEventTapInformation](repeating: CGEventTapInformation(), count: Int(n))
        guard CGGetEventTapList(n, &list, &n) == .success else { return [] }
        let me = getpid()
        var apps: [KeyTapApp] = []
        for t in list.prefix(Int(n)) where t.eventsOfInterest & (1 << 14) != 0 && t.tapPoint == .cgSessionEventTap {
            if t.tappingProcess == me { if onlyAheadOfOurs { break } else { continue } }
            guard t.enabled, t.options == .defaultTap else { continue }
            let app = KeyTapApp(pid: t.tappingProcess)
            if !apps.contains(where: { $0.id == app.id }) { apps.append(app) }
        }
        return apps
    }

    private func createTap(prompt: Bool) {
        guard tap == nil else { return }
        guard MediaKeyTap.hasPermission(prompt: prompt) else {
            log.error("Can't catch the volume keys: MeiSound has no Accessibility permission")
            return
        }
        let mask = CGEventMask(1 << 14) // NX_SYSDEFINED
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: mask, callback: { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let me = Unmanaged<MediaKeyTap>.fromOpaque(refcon).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let t = me.tap { CGEvent.tapEnable(tap: t, enable: true) }
                log.notice("Volume key tap disabled by the system (\(type == .tapDisabledByTimeout ? "timeout" : "user input", privacy: .public)); re-enabled")
                return Unmanaged.passUnretained(event)
            }
            guard let ns = NSEvent(cgEvent: event), ns.type == .systemDefined, ns.subtype.rawValue == 8 else {
                return Unmanaged.passUnretained(event)
            }
            let code = Int((ns.data1 & 0xFFFF0000) >> 16)
            let flags = ns.data1 & 0x0000FFFF
            let isDown = ((flags & 0xFF00) >> 8) == 0xA
            let key: Key?
            switch code {
            case 0: key = .up       // NX_KEYTYPE_SOUND_UP
            case 1: key = .down     // NX_KEYTYPE_SOUND_DOWN
            case 7: key = .mute     // NX_KEYTYPE_MUTE
            default: key = nil
            }
            guard let k = key else { return Unmanaged.passUnretained(event) }
            if isDown {
                DispatchQueue.main.async { me.lastSeenByUs = Date() }
                let fine = ns.modifierFlags.contains([.option, .shift])
                DispatchQueue.main.async { me.onKey?(k, fine) }
            }
            return nil // swallow so macOS doesn't also change the default output
        }, userInfo: refcon) else {
            log.error("Volume key tap could not be created")
            return
        }
        tap = t
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        log.notice("Volume key tap started")
        createWatchTap()
    }

    private func createWatchTap() {
        guard watchTap == nil else { return }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let t = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .listenOnly,
                                        eventsOfInterest: CGEventMask(1 << 14), callback: { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let me = Unmanaged<MediaKeyTap>.fromOpaque(refcon).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let t = me.watchTap { CGEvent.tapEnable(tap: t, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            guard let ns = NSEvent(cgEvent: event), ns.type == .systemDefined, ns.subtype.rawValue == 8 else {
                return Unmanaged.passUnretained(event)
            }
            let code = Int((ns.data1 & 0xFFFF0000) >> 16)
            let isDown = ((ns.data1 & 0xFF00) >> 8) == 0xA
            if isDown && (code == 0 || code == 1 || code == 7) {
                DispatchQueue.main.async { me.volumeKeySeenAtHID() }
            }
            return Unmanaged.passUnretained(event)
        }, userInfo: refcon) else { return }
        watchTap = t
        watchSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), watchSource, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
    }

    /// A volume key went down at the hardware level; it should reach our tap right after.
    private func volumeKeySeenAtHID() {
        let at = Date()
        lastSeenAtHID = at
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, self.wanted, self.tap != nil else { return }
            if let us = self.lastSeenByUs, us >= at.addingTimeInterval(-0.05) {
                if self.conflictShown { self.conflictShown = false; self.onConflicts?([]) }
                return
            }
            // Taken before it reached us: blame the other apps' taps that come before ours.
            let culprits = Self.otherKeyTaps(onlyAheadOfOurs: true)
            let apps = culprits.isEmpty ? Self.otherKeyTaps(onlyAheadOfOurs: false) : culprits
            log.notice("A volume key press didn't reach MeiSound; other key taps: \(apps.map(\.name).joined(separator: ", "), privacy: .public)")
            self.conflictShown = true
            self.onConflicts?(apps)
            // Get back in front so the next press reaches us.
            self.destroyTap()
            self.createTap(prompt: false)
        }
    }

    private func destroyTap() {
        if let s = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes) }
        if let t = tap {
            CGEvent.tapEnable(tap: t, enable: false)
            CFMachPortInvalidate(t)
        }
        tap = nil
        source = nil
        if let s = watchSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes) }
        if let t = watchTap { CGEvent.tapEnable(tap: t, enable: false); CFMachPortInvalidate(t) }
        watchTap = nil
        watchSource = nil
    }
}

/// Another app that catches the media keys.
struct KeyTapApp: Equatable, Identifiable {
    let id: String          // bundle ID, or the process name
    let name: String
    let bundleURL: URL?

    init(pid: pid_t) {
        let app = NSRunningApplication(processIdentifier: pid)
        var procName = "pid \(pid)"
        if app == nil {
            var buf = [CChar](repeating: 0, count: 1024)
            if proc_name(pid, &buf, UInt32(buf.count)) > 0 { procName = String(cString: buf) }
        }
        name = app?.localizedName ?? procName
        id = app?.bundleIdentifier ?? name
        bundleURL = app?.bundleURL
    }

    var icon: NSImage? { bundleURL.map { NSWorkspace.shared.icon(forFile: $0.path) } }

    func open() {
        if let id = Optional(id), let running = NSRunningApplication.runningApplications(withBundleIdentifier: id).first {
            running.activate()
            if let url = bundleURL { NSWorkspace.shared.openApplication(at: url, configuration: .init()) }
        } else if let url = bundleURL {
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        }
    }
}
