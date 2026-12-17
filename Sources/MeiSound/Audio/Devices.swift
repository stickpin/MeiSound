import CoreAudio
import AudioToolbox
import Foundation

struct AudioDevice: Identifiable, Hashable {
    let id: AudioObjectID
    /// Core Audio's ID; for some devices it changes with the port (see DeviceIdentity).
    let uid: String
    /// What settings are saved under; stays the same on any port.
    let key: String
    /// Monitors only.
    let serial: String?
    let name: String
    let hasOutput: Bool
    let hasInput: Bool
    let transport: UInt32

    /// SF Symbol guessed from the connection type and name; the user can override it.
    var defaultSymbol: String {
        let n = name.lowercased()
        if n.contains("airpods") || n.contains("buds") { return "airpods" }
        if n.contains("headphone") || n.contains("headset") { return "headphones" }
        switch transport {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return "headphones"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: return "display"
        case kAudioDeviceTransportTypeAirPlay: return "airplayaudio"
        case kAudioDeviceTransportTypeBuiltIn: return hasOutput ? "laptopcomputer" : "mic"
        case kAudioDeviceTransportTypeUSB: return hasOutput ? "hifispeaker" : "mic"
        default: return hasOutput ? "speaker.wave.2" : "mic"
        }
    }
}

enum Scope {
    case output, input
    var value: AudioObjectPropertyScope {
        self == .output ? kAudioDevicePropertyScopeOutput : kAudioDevicePropertyScopeInput
    }
}

/// Device enumeration, default devices and device volume.
enum Devices {
    static func all() -> [AudioDevice] {
        let ids = AO.getArray(AO.system, AO.address(kAudioHardwarePropertyDevices), of: AudioObjectID.self)
        let found: [AudioDevice] = ids.compactMap { id in
            guard let uid = AO.getString(id, AO.address(kAudioDevicePropertyDeviceUID)) else { return nil }
            // Skip our own private aggregates and other hidden devices.
            if uid.hasPrefix("MeiSound-") { return nil }
            let name = AO.getString(id, AO.address(kAudioObjectPropertyName)) ?? uid
            let transport: UInt32 = AO.get(id, AO.address(kAudioDevicePropertyTransportType), default: 0)
            if transport == kAudioDeviceTransportTypeAggregate && name.hasPrefix("CADefaultDeviceAggregate") { return nil }
            return AudioDevice(id: id, uid: uid, key: uid, serial: nil, name: name,
                               hasOutput: channelCount(id, .output) > 0,
                               hasInput: channelCount(id, .input) > 0,
                               transport: transport)
        }
        let serials = found.contains { DeviceIdentity.isDisplay($0.transport) } ? DeviceIdentity.displaySerialsByUID() : [:]
        let identities = DeviceIdentity.unique(found.map { d in
            (d.uid, DeviceIdentity.identity(uid: d.uid, transport: d.transport,
                                            modelUID: AO.getString(d.id, AO.address(kAudioDevicePropertyModelUID)),
                                            usbSerial: AO.getString(d.id, AO.address(kAudioObjectPropertySerialNumber)),
                                            displaySerials: serials))
        })
        return found.map { d in
            let i = identities[d.uid] ?? .init(key: d.uid)
            return AudioDevice(id: d.id, uid: d.uid, key: i.key, serial: i.serial, name: d.name,
                               hasOutput: d.hasOutput, hasInput: d.hasInput, transport: d.transport)
        }
    }

    static func channelCount(_ id: AudioObjectID, _ scope: Scope) -> Int {
        var addr = AO.address(kAudioDevicePropertyStreamConfiguration, scope.value)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    /// Output channels (1-based) macOS uses for stereo left/right, as set in Audio MIDI Setup's
    /// "Configure Speakers". nil if the device doesn't have the property.
    static func stereoChannels(_ id: AudioObjectID) -> [UInt32]? {
        let addr = AO.address(kAudioDevicePropertyPreferredChannelsForStereo, kAudioObjectPropertyScopeOutput)
        guard AO.has(id, addr) else { return nil }
        let ch = AO.getArray(id, addr, of: UInt32.self)
        return ch.count == 2 ? ch : nil
    }

    @discardableResult
    static func setStereoChannels(_ id: AudioObjectID, _ ch: [UInt32]) -> Bool {
        var addr = AO.address(kAudioDevicePropertyPreferredChannelsForStereo, kAudioObjectPropertyScopeOutput)
        guard AO.settable(id, addr), ch.count == 2 else { return false }
        var v = ch
        return AudioObjectSetPropertyData(id, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size * 2), &v) == noErr
    }

    static func streamCount(_ id: AudioObjectID, _ scope: Scope) -> Int {
        AO.getArray(id, AO.address(kAudioDevicePropertyStreams, scope.value), of: AudioStreamID.self).count
    }

    static func id(forUID uid: String) -> AudioObjectID? {
        AO.getArray(AO.system, AO.address(kAudioHardwarePropertyDevices), of: AudioObjectID.self)
            .first { AO.getString($0, AO.address(kAudioDevicePropertyDeviceUID)) == uid }
    }

    // MARK: Defaults

    static func defaultOutput() -> AudioObjectID {
        AO.get(AO.system, AO.address(kAudioHardwarePropertyDefaultOutputDevice), default: AudioObjectID(kAudioObjectUnknown))
    }
    static func defaultInput() -> AudioObjectID {
        AO.get(AO.system, AO.address(kAudioHardwarePropertyDefaultInputDevice), default: AudioObjectID(kAudioObjectUnknown))
    }
    static func defaultSystemOutput() -> AudioObjectID {
        AO.get(AO.system, AO.address(kAudioHardwarePropertyDefaultSystemOutputDevice), default: AudioObjectID(kAudioObjectUnknown))
    }
    static func setDefaultOutput(_ id: AudioObjectID) { AO.set(AO.system, AO.address(kAudioHardwarePropertyDefaultOutputDevice), id) }
    static func setDefaultInput(_ id: AudioObjectID) { AO.set(AO.system, AO.address(kAudioHardwarePropertyDefaultInputDevice), id) }
    static func setDefaultSystemOutput(_ id: AudioObjectID) { AO.set(AO.system, AO.address(kAudioHardwarePropertyDefaultSystemOutputDevice), id) }

    // MARK: Volume

    private static func volumeAddress(_ scope: Scope) -> AudioObjectPropertyAddress {
        AO.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope.value)
    }

    static func hasHardwareVolume(_ id: AudioObjectID, _ scope: Scope) -> Bool {
        AO.settable(id, volumeAddress(scope))
    }

    static func volume(_ id: AudioObjectID, _ scope: Scope) -> Float {
        var addr = volumeAddress(scope)
        var value: Float32 = 1
        var size = UInt32(MemoryLayout<Float32>.size)
        let status = AudioHardwareServiceGetPropertyData(id, &addr, 0, nil, &size, &value)
        return status == noErr ? value : 1
    }

    static func setVolume(_ id: AudioObjectID, _ scope: Scope, _ value: Float) {
        var addr = volumeAddress(scope)
        var v = Float32(max(0, min(1, value)))
        AudioHardwareServiceSetPropertyData(id, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &v)
    }

    static func isMuted(_ id: AudioObjectID, _ scope: Scope) -> Bool {
        let v: UInt32 = AO.get(id, AO.address(kAudioDevicePropertyMute, scope.value), default: 0)
        return v != 0
    }

    static func setMuted(_ id: AudioObjectID, _ scope: Scope, _ muted: Bool) {
        AO.set(id, AO.address(kAudioDevicePropertyMute, scope.value), UInt32(muted ? 1 : 0))
    }

    static func volumeAddresses(_ scope: Scope) -> [AudioObjectPropertyAddress] {
        [volumeAddress(scope), AO.address(kAudioDevicePropertyMute, scope.value)]
    }
}
