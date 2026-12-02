import AppKit
import ApplicationServices

/// Intercepts the hardware volume keys (F10/F11/F12) so MeiSound can send them to an
/// output other than the macOS default. Needs Accessibility permission, so it only runs
/// when the user picks "Mac volume keys" for output 2 (or for an output 1 device
/// without hardware volume).
final class MediaKeyTap {
    enum Key { case up, down, mute }

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    var onKey: ((Key, _ fine: Bool) -> Void)?

    var isRunning: Bool { tap != nil }

    static func hasPermission(prompt: Bool) -> Bool {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(opts)
    }

    func start() {
        guard tap == nil, MediaKeyTap.hasPermission(prompt: true) else { return }
        let mask = CGEventMask(1 << 14) // NX_SYSDEFINED
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: mask, callback: { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let me = Unmanaged<MediaKeyTap>.fromOpaque(refcon).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let t = me.tap { CGEvent.tapEnable(tap: t, enable: true) }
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
                let fine = ns.modifierFlags.contains([.option, .shift])
                DispatchQueue.main.async { me.onKey?(k, fine) }
            }
            return nil // swallow so macOS doesn't also change the default output
        }, userInfo: refcon) else { return }
        tap = t
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
    }

    func stop() {
        if let s = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes) }
        if let t = tap { CGEvent.tapEnable(tap: t, enable: false) }
        tap = nil
        source = nil
    }
}
