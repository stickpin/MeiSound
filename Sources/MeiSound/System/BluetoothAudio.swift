import Foundation
import IOBluetooth

/// A paired Bluetooth audio device that is not connected right now (e.g. AirPods in use on the iPhone).
struct BluetoothAudioDevice: Identifiable, Hashable {
    var id: String { address }
    let address: String   // "ac-12-34-56-78-9a"
    let name: String
    var isConnected = false
    var symbol: String {
        let n = name.lowercased()
        if n.contains("airpods max") { return "airpodsmax" }
        if n.contains("airpods pro") { return "airpodspro" }
        if n.contains("airpods") || n.contains("buds") { return "airpods" }
        if n.contains("beats") { return "beats.headphones" }
        if n.contains("speaker") || n.contains("boom") || n.contains("soundlink") { return "hifispeaker" }
        return "headphones"
    }

    /// Core Audio UIDs of Bluetooth devices contain the address ("AC-12-...:output").
    func matches(_ d: AudioDevice) -> Bool {
        d.uid.lowercased().contains(address.lowercased()) || d.name == name
    }
}

/// Lists and connects paired Bluetooth audio devices using IOBluetooth.
final class BluetoothAudio: NSObject {
    /// Called on the main thread whenever a Bluetooth device connects or disconnects.
    var onChange: (() -> Void)?
    private var connectNote: IOBluetoothUserNotification?
    private var disconnectNotes: [String: IOBluetoothUserNotification] = [:]

    func startWatching() {
        guard connectNote == nil else { return }
        connectNote = IOBluetoothDevice.register(forConnectNotifications: self, selector: #selector(connected(_:device:)))
    }

    @objc private func connected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        if let a = device.addressString, disconnectNotes[a] == nil {
            disconnectNotes[a] = device.register(forDisconnectNotification: self, selector: #selector(disconnected(_:device:)))
        }
        DispatchQueue.main.async { self.onChange?() }
    }

    @objc private func disconnected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        if let a = device.addressString { disconnectNotes[a]?.unregister(); disconnectNotes[a] = nil }
        DispatchQueue.main.async { self.onChange?() }
    }

    /// Paired audio devices that are not connected.
    static func disconnectedAudioDevices() -> [BluetoothAudioDevice] {
        pairedAudioDevices().filter { !$0.isConnected }
    }

    /// All paired audio devices, connected or not.
    static func pairedAudioDevices() -> [BluetoothAudioDevice] {
        let paired = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
        return paired.compactMap { d in
            guard let addr = d.addressString else { return nil }
            let name = d.name ?? addr
            let n = name.lowercased()
            let isAudio = d.deviceClassMajor == BluetoothDeviceClassMajor(kBluetoothDeviceClassMajorAudio)
                || (d.classOfDevice & (1 << 21)) != 0   // service class: audio
                || n.contains("airpods") || n.contains("beats") || n.contains("headphone")
            return isAudio ? BluetoothAudioDevice(address: addr, name: name, isConnected: d.isConnected()) : nil
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Opens the connection (this blocks for a few seconds, so it runs off the main thread).
    static func connect(_ dev: BluetoothAudioDevice, completion: @escaping @Sendable (Bool) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            guard let d = IOBluetoothDevice(addressString: dev.address) else { completion(false); return }
            let r = d.openConnection()
            completion(r == kIOReturnSuccess)
        }
    }

    /// Disconnects a connected Bluetooth output (matched by its Core Audio UID).
    static func disconnect(_ audio: AudioDevice) {
        let paired = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
        guard let d = paired.first(where: { ($0.addressString).map { audio.uid.lowercased().contains($0.lowercased()) } ?? false }) else { return }
        DispatchQueue.global(qos: .userInitiated).async { _ = d.closeConnection() }
    }

    static func isBluetooth(_ audio: AudioDevice) -> Bool {
        audio.transport == kAudioDeviceTransportTypeBluetooth || audio.transport == kAudioDeviceTransportTypeBluetoothLE
    }
}
