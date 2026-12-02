import CoreAudio
import AudioToolbox
import Foundation

/// Thin helpers around the Core Audio property API.
enum AO {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(_ selector: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                        _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    static func has(_ id: AudioObjectID, _ addr: AudioObjectPropertyAddress) -> Bool {
        var a = addr
        return AudioObjectHasProperty(id, &a)
    }

    static func settable(_ id: AudioObjectID, _ addr: AudioObjectPropertyAddress) -> Bool {
        var a = addr
        var s: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(id, &a, &s) == noErr else { return false }
        return s.boolValue
    }

    static func get<T>(_ id: AudioObjectID, _ addr: AudioObjectPropertyAddress, default def: T) -> T {
        var a = addr
        var value = def
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &value) { ptr in
            AudioObjectGetPropertyData(id, &a, 0, nil, &size, ptr)
        }
        return status == noErr ? value : def
    }

    @discardableResult
    static func set<T>(_ id: AudioObjectID, _ addr: AudioObjectPropertyAddress, _ value: T) -> OSStatus {
        var a = addr
        var v = value
        let size = UInt32(MemoryLayout<T>.size)
        return withUnsafeMutablePointer(to: &v) { ptr in
            AudioObjectSetPropertyData(id, &a, 0, nil, size, ptr)
        }
    }

    static func getArray<T>(_ id: AudioObjectID, _ addr: AudioObjectPropertyAddress, of: T.Type) -> [T] {
        var a = addr
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<T>.stride
        return [T](unsafeUninitializedCapacity: count) { buffer, initialized in
            let status = AudioObjectGetPropertyData(id, &a, 0, nil, &size, buffer.baseAddress!)
            initialized = status == noErr ? Int(size) / MemoryLayout<T>.stride : 0
        }
    }

    static func getString(_ id: AudioObjectID, _ addr: AudioObjectPropertyAddress) -> String? {
        var a = addr
        var size = UInt32(MemoryLayout<CFString?>.size)
        var value: Unmanaged<CFString>?
        let status = AudioObjectGetPropertyData(id, &a, 0, nil, &size, &value)
        guard status == noErr, let v = value else { return nil }
        return v.takeRetainedValue() as String
    }

    /// Adds a listener block on the main queue. Returns a token used to remove it.
    @discardableResult
    static func listen(_ id: AudioObjectID, _ addr: AudioObjectPropertyAddress, _ block: @escaping () -> Void) -> ListenerToken {
        var a = addr
        let b: AudioObjectPropertyListenerBlock = { _, _ in block() }
        AudioObjectAddPropertyListenerBlock(id, &a, DispatchQueue.main, b)
        return ListenerToken(id: id, address: addr, block: b)
    }
}

final class ListenerToken {
    let id: AudioObjectID
    let address: AudioObjectPropertyAddress
    let block: AudioObjectPropertyListenerBlock
    init(id: AudioObjectID, address: AudioObjectPropertyAddress, block: @escaping AudioObjectPropertyListenerBlock) {
        self.id = id; self.address = address; self.block = block
    }
    func remove() {
        var a = address
        AudioObjectRemovePropertyListenerBlock(id, &a, DispatchQueue.main, block)
    }
}
