import AppKit
import Carbon.HIToolbox

/// Global shortcuts via Carbon RegisterEventHotKey (no Accessibility permission needed).
final class HotkeyManager {
    static let shared = HotkeyManager()

    private var refs: [EventHotKeyRef] = []
    private var actions: [UInt32: () -> Void] = [:]
    private var nextID: UInt32 = 1
    private var handler: EventHandlerRef?
    var paused = false

    private init() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            let mgr = HotkeyManager.shared
            if !mgr.paused, let action = mgr.actions[hk.id] {
                DispatchQueue.main.async { action() }
            }
            return noErr
        }, 1, &spec, nil, &handler)
    }

    func removeAll() {
        refs.forEach { UnregisterEventHotKey($0) }
        refs.removeAll()
        actions.removeAll()
    }

    func register(_ s: Shortcut, action: @escaping () -> Void) {
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: OSType(0x4D454953), id: nextID) // 'MEIS'
        let status = RegisterEventHotKey(s.keyCode, s.carbonModifiers, id, GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let r = ref else { return }
        refs.append(r)
        actions[nextID] = action
        nextID += 1
    }

    // MARK: Converting key events

    static func carbonModifiers(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var m: UInt32 = 0
        if flags.contains(.command) { m |= UInt32(cmdKey) }
        if flags.contains(.option) { m |= UInt32(optionKey) }
        if flags.contains(.control) { m |= UInt32(controlKey) }
        if flags.contains(.shift) { m |= UInt32(shiftKey) }
        return m
    }

    static func display(keyCode: UInt16, flags: NSEvent.ModifierFlags, characters: String?) -> String {
        var s = ""
        if flags.contains(.control) { s += "⌃" }
        if flags.contains(.option) { s += "⌥" }
        if flags.contains(.shift) { s += "⇧" }
        if flags.contains(.command) { s += "⌘" }
        let special: [Int: String] = [
            kVK_PageUp: "⇞", kVK_PageDown: "⇟", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
            kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_Space: "Space", kVK_Return: "↩",
            kVK_Home: "↖", kVK_End: "↘", kVK_Tab: "⇥", kVK_ForwardDelete: "⌦",
            kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
            kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
            kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17",
            kVK_F18: "F18", kVK_F19: "F19"
        ]
        if let sp = special[Int(keyCode)] { return s + sp }
        return s + (characters?.uppercased() ?? "?")
    }
}
