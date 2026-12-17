import CoreAudio
import Foundation
import IOKit

/// Stable settings keys for devices whose Core Audio UID depends on the port they are plugged into.
///
/// - Monitors: both the UID of a DisplayPort/HDMI device and its suffix come from the model and the
///   port, so two identical monitors can even trade UIDs. The key uses the monitor's serial number.
/// - USB devices without a serial number: the UID contains the USB port. The key uses vendor and
///   product instead (plus the stream number, which keeps a device's input and output apart).
/// - Everything else keeps its UID.
enum DeviceIdentity {
    struct Identity: Equatable {
        var key: String
        var serial: String?     // monitors only
    }

    static func isDisplay(_ transport: UInt32) -> Bool {
        transport == kAudioDeviceTransportTypeDisplayPort || transport == kAudioDeviceTransportTypeHDMI
    }

    /// `displaySerials` maps a monitor's audio UID to its serial (see `displaySerialsByUID`).
    static func identity(uid: String, transport: UInt32, modelUID: String?, usbSerial: String?,
                         displaySerials: [String: String]) -> Identity {
        if isDisplay(transport) {
            guard let s = displaySerials[uid] else { return Identity(key: uid) }
            return Identity(key: "display:\(modelPart(ofDisplayUID: uid)):\(s)", serial: s)
        }
        if transport == kAudioDeviceTransportTypeUSB, (usbSerial ?? "").isEmpty, let p = usbParts(uid) {
            // Model UID ends in ":08BB:2902" (vendor:product).
            let m = (modelUID ?? "").split(separator: ":").suffix(2).map { $0.trimmingCharacters(in: .whitespaces) }
            if m.count == 2, m.allSatisfy({ $0.count == 4 && UInt32($0, radix: 16) != nil }) {
                return Identity(key: "usb:\(m[0]):\(m[1]):\(p.stream)")
            }
            return Identity(key: "usb:\(p.prefix):\(p.stream)")
        }
        return Identity(key: uid)
    }

    /// Two connected devices can't share a key: the first (by UID) keeps it, the others use their UID.
    static func unique(_ list: [(uid: String, identity: Identity)]) -> [String: Identity] {
        var used = Set<String>(), result: [String: Identity] = [:]
        for (uid, i) in list.sorted(by: { $0.uid < $1.uid }) {
            let key = used.contains(i.key) ? uid : i.key
            used.insert(key)
            result[uid] = Identity(key: key, serial: i.serial)
        }
        return result
    }

    /// "AppleUSBAudioEngine:<maker>:<product>:<port, hex>:<stream>", or nil for another format.
    static func usbParts(_ uid: String) -> (prefix: String, stream: String)? {
        let c = uid.components(separatedBy: ":")
        guard c.count >= 4, c[0] == "AppleUSBAudioEngine", UInt32(c[c.count - 2], radix: 16) != nil else { return nil }
        return (c.dropLast(2).joined(separator: ":"), c[c.count - 1])
    }

    /// The part of a monitor's audio UID shared by all monitors of that model ("…_0C80D010" is the port).
    static func modelPart(ofDisplayUID uid: String) -> String {
        uid.components(separatedBy: "_")[0]
    }

    /// Whether `saved` is an older, port-dependent UID of the device now connected as `uid`.
    static func isOldUID(_ saved: String, of uid: String, transport: UInt32) -> Bool {
        if isDisplay(transport) {
            return !saved.hasPrefix("display:") && modelPart(ofDisplayUID: saved) == modelPart(ofDisplayUID: uid)
        }
        guard let a = usbParts(saved), let b = usbParts(uid) else { return false }
        return a == b
    }

    // MARK: Monitor serials

    /// Audio UID → monitor serial. Core Audio doesn't give the serial, but in the IORegistry the
    /// audio driver hangs under a node named after its display pipe ("dispext0:…"), and the display
    /// of that pipe carries the serial. Undocumented: returns nothing where the layout differs.
    static func displaySerialsByUID() -> [String: String] {
        var serialByPipe: [String: String] = [:]
        for e in services("AppleCLCD2") + services("IOMobileFramebufferShim") {
            defer { IOObjectRelease(e) }
            guard let attrs = property(e, "DisplayAttributes") as? [String: Any],
                  let product = attrs["ProductAttributes"] as? [String: Any],
                  let pipe = ancestorNames(e).first(where: { $0.hasPrefix("disp") }) else { continue }
            let text = (product["AlphanumericSerialNumber"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let number = (product["SerialNumber"] as? NSNumber)?.uint32Value ?? 0
            if !text.isEmpty { serialByPipe[pipe] = text } else if number != 0 { serialByPipe[pipe] = String(number) }
        }
        guard !serialByPipe.isEmpty else { return [:] }
        var result: [String: String] = [:]
        for e in services("DCPAVAudioDriver") {
            defer { IOObjectRelease(e) }
            guard let uid = property(e, "device UID") as? String else { continue }
            for name in ancestorNames(e) where name.hasPrefix("disp") {
                if let s = serialByPipe[name.components(separatedBy: ":")[0]] { result[uid] = s; break }
            }
        }
        return result
    }

    private static func services(_ cls: String) -> [io_registry_entry_t] {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(cls), &it) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(it) }
        var list: [io_registry_entry_t] = []
        while case let e = IOIteratorNext(it), e != 0 { list.append(e) }
        return list
    }

    private static func property(_ e: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(e, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    private static func ancestorNames(_ entry: io_registry_entry_t) -> [String] {
        var names: [String] = []
        var e = entry
        IOObjectRetain(e)
        while true {
            var parent: io_registry_entry_t = 0
            let r = IORegistryEntryGetParentEntry(e, kIOServicePlane, &parent)
            IOObjectRelease(e)
            guard r == KERN_SUCCESS else { return names }
            var buf = [CChar](repeating: 0, count: 128)
            if IORegistryEntryGetName(parent, &buf) == KERN_SUCCESS { names.append(String(cString: buf)) }
            e = parent
        }
    }
}

extension Settings {
    /// Moves what was saved under a device's old, port-dependent UIDs to its stable key. Runs when a
    /// stable key is first seen. The UID in use now wins; other old entries only fill in blanks.
    mutating func adoptOldUIDs(for d: AudioDevice) {
        guard d.key != d.uid, devices[d.key] == nil, !outputOrder.contains(d.key), !inputOrder.contains(d.key) else { return }
        let known = Set(devices.keys).union(outputOrder).union(inputOrder).union(hiddenOutputs).union(hiddenInputs).union(softVolume.keys)
        // The port in use now first, then the model's plain UID, then the rest.
        let old = known.filter { $0 == d.uid || DeviceIdentity.isOldUID($0, of: d.uid, transport: d.transport) }
            .sorted { ($0 != d.uid ? 1 : 0, $0) < ($1 != d.uid ? 1 : 0, $1) }
        guard !old.isEmpty else { return }

        var look = DeviceLook()
        for o in old {
            guard let l = devices[o] else { continue }
            if (look.alias ?? "").isEmpty { look.alias = l.alias }
            if look.symbol == nil { look.symbol = l.symbol }
            if look.swapLR == nil, l.swapLR == true { look.swapLR = true; look.originalStereo = l.originalStereo }
        }
        if look != DeviceLook() { devices[d.key] = look }
        if let v = old.compactMap({ softVolume[$0] }).first { softVolume[d.key] = v }

        // Keep the port entries of monitors: another monitor of the same model may still need them.
        let drop = DeviceIdentity.isDisplay(d.transport) ? [] : Set(old)
        func hide(_ set: inout Set<String>, _ order: [String]) {
            let exactKnown = order.contains(d.uid) || set.contains(d.uid)
            if exactKnown ? set.contains(d.uid) : old.contains(where: set.contains) { set.insert(d.key) }
            set.subtract(drop)
        }
        hide(&hiddenOutputs, outputOrder)
        hide(&hiddenInputs, inputOrder)
        func place(_ order: inout [String]) {
            // New UIDs were added at the end, so a USB device's first entry is where the user put it.
            let exact = DeviceIdentity.isDisplay(d.transport) ? order.firstIndex(of: d.uid) : nil
            if let at = exact ?? order.firstIndex(where: old.contains) { order.insert(d.key, at: at) }
            order.removeAll(where: drop.contains)
        }
        place(&outputOrder)
        place(&inputOrder)
        if let u = output2UID, u == d.uid || drop.contains(u) { output2UID = d.key }
        if let u = systemSoundsUID, u == d.uid || drop.contains(u) { systemSoundsUID = d.key }
        drop.forEach { devices[$0] = nil; softVolume[$0] = nil }
    }
}
