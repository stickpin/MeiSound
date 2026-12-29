import AppKit
import SwiftUI
import CoreAudio
import Combine
import ServiceManagement

/// A row in the Favorites or Also playing list.
struct AppRow: Identifiable, Equatable {
    var id: String { bundleID }
    let bundleID: String
    let name: String
    let isPlaying: Bool
    let isRunning: Bool
    let setting: AppSetting
}

@MainActor
final class AppState: ObservableObject {
    // Devices
    @Published private(set) var outputs: [AudioDevice] = []
    @Published private(set) var inputs: [AudioDevice] = []
    @Published private(set) var output1: AudioDevice?
    @Published private(set) var output2: AudioDevice?
    @Published private(set) var input: AudioDevice?

    // Levels (0...1)
    @Published private(set) var output1Volume: Float = 0.5
    @Published private(set) var output1Muted = false
    @Published private(set) var output2Volume: Float = 0.5
    @Published private(set) var output2Muted = false
    @Published private(set) var inputVolume: Float = 1
    @Published private(set) var inputMuted = false
    @Published private(set) var alertVolume: Float = 1

    // Apps
    @Published private(set) var favoriteRows: [AppRow] = []
    @Published private(set) var otherRows: [AppRow] = []

    @Published var settings: Settings { didSet { if settings != oldValue { SettingsStore.save(settings) } } }
    /// Selected tab in the Settings window ("devices", "shortcuts", "general", "about").
    @Published var settingsTab = "devices"
    /// SwiftUI's open-Settings action, captured from the menu bar label so AppKit code
    /// (the right-click menu) can open the Settings window too.
    var openSettingsAction: (() -> Void)?   // set by AppDelegate: shows SettingsWindow
    // Bluetooth
    @Published private(set) var bluetoothDevices: [BluetoothAudioDevice] = []
    /// Every paired Bluetooth audio device (for Settings).
    @Published private(set) var pairedBluetooth: [BluetoothAudioDevice] = []
    @Published private(set) var connectingAddress: String?
    @Published var bluetoothError: String?
    /// Other apps that also catch the Mac volume keys while MeiSound does (shown in Settings).
    @Published var keyConflicts: [KeyTapApp] = []
    /// False while MeiSound should catch the volume keys but has no Accessibility permission.
    @Published var volumeKeysPermitted = true
    private var warnedKeyConflicts: Set<String> = []
    private let bluetooth = BluetoothAudio()
    @Published var launchAtLogin: Bool = SMAppService.mainApp.status == .enabled

    private var liveApps: [String: AudioApp] = [:]
    private var lastPlayed: [String: Date] = [:]
    private var firstSeen: [String: Date] = [:]
    private let engine = TapEngine()
    private let mediaKeys = MediaKeyTap()
    private var timer: Timer?
    private var systemListeners: [ListenerToken] = []
    private var volumeListeners: [ListenerToken] = []
    private var suppressHUDUntil = Date.distantPast
    /// After MeiSound itself changes an output's volume/mute, listener reads are ignored for a
    /// moment: some devices (Bluetooth especially) report the old state briefly, which made the
    /// icons flicker between muted and unmuted.
    private var ownChangeUntil: [Int: Date] = [:]
    private var resyncWork: DispatchWorkItem?
    /// Whether each output has hardware volume, cached per device list so a volume step
    /// does not query Core Audio over and over.
    private var hwVolume: [AudioObjectID: Bool] = [:]
    /// Output 2's own device mute (output2Muted also covers "output 2 turned off").
    private var output2DeviceMuted = false
    /// Volume/mute writes can block for a while on some devices (Bluetooth), so they run here,
    /// in order, instead of on the main thread.
    private let deviceQueue = DispatchQueue(label: "MeiSound.DeviceWrites", qos: .userInitiated)
    private lazy var usbWake = USBWake(queue: deviceQueue)

    private func hasHW(_ d: AudioDevice) -> Bool {
        if let v = hwVolume[d.id] { return v }
        let v = Devices.hasHardwareVolume(d.id, .output)
        hwVolume[d.id] = v
        return v
    }
    private let grace: TimeInterval = 10

    init() {
        settings = SettingsStore.load()
        reloadDevices()
        listenToSystem()
        refreshApps()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshApps() }
        }
        alertVolume = AlertVolume.get()
        mediaKeys.onKey = { [weak self] key, fine in self?.handleMediaKey(key, fine: fine) }
        mediaKeys.onConflicts = { [weak self] apps in
            MainActor.assumeIsolated { self?.updateKeyConflicts(apps) }
        }
        mediaKeys.onPermission = { [weak self] ok in
            MainActor.assumeIsolated { if self?.volumeKeysPermitted != ok { self?.volumeKeysPermitted = ok } }
        }
        configureShortcuts()
        bluetooth.onChange = { [weak self] in self?.refreshBluetooth() }
        bluetooth.startWatching()
        refreshBluetooth()
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.usbWake.finish()
                self.engine.stopAll()
                SettingsStore.saveNow(self.settings)
            }
        }
    }

    // MARK: Devices

    private func listenToSystem() {
        let sels = [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice,
                    kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDefaultSystemOutputDevice]
        systemListeners = sels.map { sel in
            AO.listen(AO.system, AO.address(sel)) { [weak self] in
                Task { @MainActor in self?.reloadDevices() }
            }
        }
    }

    func reloadDevices() {
        let all = Devices.all()
        hwVolume.removeAll()
        outputs = all.filter(\.hasOutput)
        inputs = all.filter(\.hasInput)
        let d1 = Devices.defaultOutput()
        output1 = outputs.first { $0.id == d1 }
        let di = Devices.defaultInput()
        input = inputs.first { $0.id == di }

        // Settings saved under a port-dependent UID move to the device's stable key.
        var adopted = settings
        all.forEach { adopted.adoptOldUIDs(for: $0) }
        if adopted != settings { settings = adopted }
        retryMissingSerials(all)

        // Keep every known device in the preferred order (new ones go to the end; disconnected
        // ones keep their place).
        let newOut = outputs.map(\.key).filter { !settings.outputOrder.contains($0) }
        if !newOut.isEmpty { settings.outputOrder += newOut }
        let newIn = inputs.map(\.key).filter { !settings.inputOrder.contains($0) }
        if !newIn.isEmpty { settings.inputOrder += newIn }

        if settings.output2UID == nil {
            settings.output2UID = orderedOutputs.first { $0.id != d1 && !settings.hiddenOutputs.contains($0.key) }?.key
        }
        output2 = outputs.first { $0.key == settings.output2UID && $0.id != d1 }

        scheduleAvoidHidden()
        updateUSBWakeDevices()
        // Outputs already muted when MeiSound sees them count as muted for a long time (USBWake).
        for d in [output1, output2].compactMap({ $0 }) where Devices.isMuted(d.id, .output) {
            usbWake.noteChange(d.id, muted: true)
        }
        applySystemSoundsRoute()
        applyChannelSwaps()
        readLevels()
        listenToVolumes()
        applyRouting()
        updateMediaKeyTap()
    }

    private var serialRetries = 0
    private var serialRetryUIDs: Set<String> = []

    /// A monitor's audio device can show up a moment before its serial does. Look again a few
    /// times, then accept that this monitor (or adapter) doesn't report one.
    private func retryMissingSerials(_ all: [AudioDevice]) {
        let missing = Set(all.filter { DeviceIdentity.isDisplay($0.transport) && $0.serial == nil }.map(\.uid))
        if missing != serialRetryUIDs { serialRetryUIDs = missing; serialRetries = 0 }
        guard !missing.isEmpty, serialRetries < 3 else { return }
        serialRetries += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            MainActor.assumeIsolated { self?.reloadDevices() }
        }
    }

    // MARK: Left/right swap

    /// Can this output's left and right be swapped (stereo, with a settable channel order)?
    func canSwapLR(_ d: AudioDevice) -> Bool {
        d.hasOutput && Devices.channelCount(d.id, .output) >= 2 && Devices.stereoChannels(d.id) != nil
    }

    func isSwapLR(_ d: AudioDevice) -> Bool { settings.devices[d.key]?.swapLR == true }

    // MARK: USB speaker wake (optional, per device)

    func canUSBWake(_ d: AudioDevice) -> Bool { d.hasOutput && d.transport == kAudioDeviceTransportTypeUSB }
    func isUSBWake(_ d: AudioDevice) -> Bool { settings.devices[d.key]?.usbWake == true }
    func setUSBWake(_ on: Bool, for d: AudioDevice) {
        settings.devices[d.key, default: DeviceLook()].usbWake = on ? true : nil
        updateUSBWakeDevices()
    }
    private func updateUSBWakeDevices() {
        usbWake.setEnabled(Set(outputs.filter { canUSBWake($0) && isUSBWake($0) }.map(\.id)))
    }

    func setSwapLR(_ on: Bool, for d: AudioDevice) {
        var look = settings.devices[d.key] ?? DeviceLook()
        if on {
            if look.originalStereo == nil, let cur = Devices.stereoChannels(d.id), cur != [2, 1] { look.originalStereo = cur }
            look.swapLR = true
        } else {
            Devices.setStereoChannels(d.id, look.originalStereo ?? [1, 2])
            look.swapLR = nil
            look.originalStereo = nil
        }
        settings.devices[d.key] = look
        applyChannelSwaps()
        applyRouting()   // routed audio follows the new channel order
    }

    /// Sets the swapped order on every connected output that should have it (again after a
    /// reconnect or restart, as devices can reset it). Same setting as Audio MIDI Setup's
    /// "Configure Speakers", so it applies to every app, routed by MeiSound or not.
    private func applyChannelSwaps() {
        for d in outputs where isSwapLR(d) {
            guard let cur = Devices.stereoChannels(d.id), cur.count == 2 else { continue }
            let swapped = cur[0] < cur[1] ? [cur[1], cur[0]] : cur
            if cur != swapped { Devices.setStereoChannels(d.id, swapped) }
        }
    }

    private func listenToVolumes() {
        volumeListeners.forEach { $0.remove() }
        volumeListeners.removeAll()
        let targets: [(AudioDevice?, Scope, Int)] = [(output1, .output, 1), (output2, .output, 2), (input, .input, 0)]
        for (dev, scope, which) in targets {
            guard let d = dev else { continue }
            for addr in Devices.volumeAddresses(scope) {
                volumeListeners.append(AO.listen(d.id, addr) { [weak self] in
                    Task { @MainActor in self?.externalVolumeChange(which) }
                })
            }
        }
    }

    private func readLevels() {
        // Assign only on change: every @Published write re-renders the menu.
        func put<T: Equatable>(_ kp: ReferenceWritableKeyPath<AppState, T>, _ v: T) {
            if self[keyPath: kp] != v { self[keyPath: kp] = v }
        }
        if let d = output1 {
            put(\.output1Volume, level(of: d))
            put(\.output1Muted, Devices.isMuted(d.id, .output))
        }
        if let d = output2 {
            output2DeviceMuted = Devices.isMuted(d.id, .output)
            put(\.output2Volume, level(of: d))
            put(\.output2Muted, !settings.output2Enabled || output2DeviceMuted)
        }
        if let d = input {
            put(\.inputVolume, Devices.volume(d.id, .input))
            put(\.inputMuted, Devices.isMuted(d.id, .input))
        }
    }

    private func level(of d: AudioDevice) -> Float {
        hasHW(d) ? Devices.volume(d.id, .output) : (settings.softVolume[d.key] ?? 1)
    }

    private func externalVolumeChange(_ which: Int) {
        if let until = ownChangeUntil[which], Date() < until { return }
        let before2 = output2Volume, beforeMute2 = output2Muted
        readLevels()
        // Mute or unmute from outside MeiSound (System Settings, the macOS volume keys): same wake.
        if which == 1 || which == 2, let d = which == 1 ? output1 : output2 {
            let id = d.id, transport = d.transport, name = d.name, wake = usbWake, quiet = ownWriteMarker(which)
            deviceQueue.async {
                let muted = Devices.isMuted(id, .output) || Devices.volume(id, .output) <= 0.0001
                if !muted { wake.willUnmute(id, transport: transport, name: name, onWrite: quiet) }
                wake.noteChange(id, muted: muted)
            }
        }
        if which == 2, before2 != output2Volume || beforeMute2 != output2Muted { applyRouting() }
        // Output 2 changes from anywhere get our popup. Output 1 changes from the Mac
        // volume keys already get the macOS popup, so we stay quiet to avoid two.
        if which == 2, Date() > suppressHUDUntil, before2 != output2Volume || beforeMute2 != output2Muted {
            showHUD(for: 2)
        }
    }

    // MARK: Output and input controls

    func setOutput1(_ d: AudioDevice) {
        if d.key == settings.output2UID { settings.output2UID = output1?.key }
        Devices.setDefaultOutput(d.id)
    }

    func setOutput2(_ d: AudioDevice) {
        if d.id == output1?.id, let old2 = output2 {
            Devices.setDefaultOutput(old2.id)
        }
        settings.output2UID = d.key
        reloadDevices()
    }

    func setInput(_ d: AudioDevice) { Devices.setDefaultInput(d.id) }

    // MARK: Bluetooth

    /// Paired Bluetooth audio devices that aren't connected, minus ones the user hid.
    func refreshBluetooth() {
        let paired = BluetoothAudio.pairedAudioDevices()
        if paired != pairedBluetooth { pairedBluetooth = paired }
        let list = paired.filter { bt in
            !bt.isConnected && !isBluetoothHidden(bt)
                && !settings.hiddenOutputs.contains { $0.lowercased().contains(bt.address.lowercased()) }
        }
        if list != bluetoothDevices { bluetoothDevices = list }
    }

    func isBluetoothHidden(_ bt: BluetoothAudioDevice) -> Bool { settings.hiddenBluetooth.contains(bt.address.lowercased()) }

    func setBluetoothHidden(_ hidden: Bool, _ bt: BluetoothAudioDevice) {
        if hidden { settings.hiddenBluetooth.insert(bt.address.lowercased()) } else { settings.hiddenBluetooth.remove(bt.address.lowercased()) }
        refreshBluetooth()
    }

    /// Connects a paired device, waits for its Core Audio output to appear, then makes it output 1 or 2.
    func connectBluetooth(_ bt: BluetoothAudioDevice, asOutput which: Int) {
        guard connectingAddress == nil else { return }
        connectingAddress = bt.address
        bluetoothError = nil
        BluetoothAudio.connect(bt) { [weak self] ok in
            DispatchQueue.main.async {
                guard let self else { return }
                if ok { self.waitForOutput(bt, which: which, deadline: Date().addingTimeInterval(15)) }
                else { self.bluetoothFailed(bt) }
            }
        }
    }

    private func waitForOutput(_ bt: BluetoothAudioDevice, which: Int, deadline: Date) {
        reloadDevices()
        if let d = outputs.first(where: { bt.matches($0) }) {
            connectingAddress = nil
            which == 1 ? setOutput1(d) : setOutput2(d)
            refreshBluetooth()
            return
        }
        guard Date() < deadline else { bluetoothFailed(bt); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.waitForOutput(bt, which: which, deadline: deadline)
        }
    }

    private func bluetoothFailed(_ bt: BluetoothAudioDevice) {
        connectingAddress = nil
        bluetoothError = "Couldn’t connect to \(bt.name)"
        refreshBluetooth()
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            if self?.bluetoothError?.contains(bt.name) == true { self?.bluetoothError = nil }
        }
    }

    func disconnectBluetooth(_ d: AudioDevice) { BluetoothAudio.disconnect(d) }

    // MARK: Hidden devices

    /// Devices offered in the menu's pickers. A hidden device that is currently selected still shows.
    /// Devices in the user's preferred order.
    var orderedOutputs: [AudioDevice] { ordered(outputs, by: settings.outputOrder) }
    var orderedInputs: [AudioDevice] { ordered(inputs, by: settings.inputOrder) }

    private func ordered(_ list: [AudioDevice], by order: [String]) -> [AudioDevice] {
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return list.enumerated().sorted {
            (rank[$0.element.key] ?? Int.max, $0.offset) < (rank[$1.element.key] ?? Int.max, $1.offset)
        }.map(\.element)
    }

    /// Moves a device in the preferred order (drag in Settings › Devices).
    func moveDevice(_ uid: String, before target: String, output: Bool) {
        var order = output ? settings.outputOrder : settings.inputOrder
        guard uid != target, let from = order.firstIndex(of: uid) else { return }
        order.remove(at: from)
        order.insert(uid, at: order.firstIndex(of: target) ?? order.count)
        if output { settings.outputOrder = order } else { settings.inputOrder = order }
    }

    var visibleOutputs: [AudioDevice] {
        orderedOutputs.filter { !settings.hiddenOutputs.contains($0.key) || $0.id == output1?.id || $0.id == output2?.id }
    }
    var visibleInputs: [AudioDevice] {
        orderedInputs.filter { !settings.hiddenInputs.contains($0.key) || $0.id == input?.id }
    }

    // MARK: Hidden devices in use

    private var avoidHiddenWork: DispatchWorkItem?

    /// Debounced: device changes come in bursts (and our own switches cause reloads too).
    private func scheduleAvoidHidden() {
        avoidHiddenWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.avoidHiddenDevices() }
        }
        avoidHiddenWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    /// If a hidden device is in use (hidden by the user, or macOS switched to it), switch to the
    /// first visible one in the preferred order. Never switches to a hidden device, so it can't
    /// loop; with nothing visible it leaves things as they are (output 2 becomes None).
    private func avoidHiddenDevices() {
        let hiddenOut = settings.hiddenOutputs
        func visibleOutput(excluding ids: [AudioObjectID?]) -> AudioDevice? {
            orderedOutputs.first { !hiddenOut.contains($0.key) && !ids.contains($0.id) }
        }
        var changed = false
        if let o1 = output1, hiddenOut.contains(o1.key) {
            if let next = visibleOutput(excluding: [o1.id, output2?.id]) {
                Devices.setDefaultOutput(next.id)
                changed = true
            } else if let o2 = output2, !hiddenOut.contains(o2.key) {
                // Only output 2's device is visible: it becomes output 1, output 2 becomes None.
                settings.output2UID = nil
                Devices.setDefaultOutput(o2.id)
                changed = true
            }
        }
        if let o2 = output2, hiddenOut.contains(o2.key) {
            settings.output2UID = visibleOutput(excluding: [o2.id, output1?.id])?.key
            changed = true
        }
        if let i = input, settings.hiddenInputs.contains(i.key),
           let next = orderedInputs.first(where: { !settings.hiddenInputs.contains($0.key) && $0.id != i.id }) {
            Devices.setDefaultInput(next.id)
            changed = true
        }
        if changed { reloadDevices() }
    }
    func isHidden(_ d: AudioDevice, output: Bool) -> Bool {
        output ? settings.hiddenOutputs.contains(d.key) : settings.hiddenInputs.contains(d.key)
    }
    func setHidden(_ hidden: Bool, _ d: AudioDevice, output: Bool) {
        if output {
            if hidden { settings.hiddenOutputs.insert(d.key) } else { settings.hiddenOutputs.remove(d.key) }
        } else {
            if hidden { settings.hiddenInputs.insert(d.key) } else { settings.hiddenInputs.remove(d.key) }
        }
        if hidden { avoidHiddenDevices() }
    }

    func swapOutputs() {
        guard let o1 = output1, let o2 = output2 else { return }
        settings.output2UID = o1.key
        Devices.setDefaultOutput(o2.id)
    }

    func setVolume(output which: Int, _ v: Float, fromShortcut: Bool = false) {
        guard let d = which == 1 ? output1 : output2 else { return }
        let v = max(0, min(1, v))
        suppressHUDUntil = Date().addingTimeInterval(0.3)
        markOwnChange(which)
        let shouldMute = v <= 0.0001
        let hw = hasHW(d)
        if hw {
            // A device's lowest hardware step is often not silent, so 0% also mutes (like macOS).
            // Unmute before raising and mute after lowering, so the device never briefly plays
            // the new level muted (or the old level unmuted).
            let id = d.id, transport = d.transport, name = d.name, wake = usbWake
            let quiet = ownWriteMarker(which)
            deviceQueue.async {
                let isMuted = Devices.isMuted(id, .output)
                if isMuted { wake.noteChange(id, muted: true) }   // remembers since when, if new
                if !shouldMute && isMuted {
                    wake.willUnmute(id, transport: transport, name: name, onWrite: quiet)
                    Devices.setMuted(id, .output, false)
                }
                Devices.setVolume(id, .output, v)
                if shouldMute && !isMuted { Devices.setMuted(id, .output, true) }
                wake.noteChange(id, muted: shouldMute)
            }
        } else {
            settings.softVolume[d.key] = v
        }
        if which == 2, !settings.output2Enabled, v > 0 { settings.output2Enabled = true }
        // Show what was asked for right away (the device catches up on deviceQueue);
        // only publish values that actually changed, so the menu re-renders less.
        if which == 1 {
            if output1Volume != v { output1Volume = v }
            if hw, output1Muted != shouldMute { output1Muted = shouldMute }
        } else {
            if hw { output2DeviceMuted = shouldMute }
            let m = !settings.output2Enabled || (hw && shouldMute)
            if output2Volume != v { output2Volume = v }
            if output2Muted != m { output2Muted = m }
        }
        if which == 2 || !hw { applyRouting() }
        if fromShortcut {
            showHUD(for: which)
            playFeedback(output: which)
        }
    }

    /// The volume feedback click when an output changes (sliders call this when the drag ends).
    /// Like macOS, it plays on the device chosen for system sounds, whichever output changed.
    func playFeedback(output which: Int) {
        guard settings.playFeedback, let target = systemSoundsDevice else { return }
        let vol = which == 1 ? output1Volume : output2Volume
        let muted = which == 1 ? output1Muted : output2Muted
        guard !muted, vol > 0.0001 else { return }
        // The click's loudness reflects the changed output's new level. If it plays on that same
        // device, the device volume already does that; software-volume targets scale by their level.
        let changed = which == 1 ? output1 : output2
        let targetLevel: Float = hasHW(target) ? 1 : (settings.softVolume[target.key] ?? 1)
        let gain: Float = target.id == changed?.id ? (hasHW(target) ? 1 : vol) : vol * targetLevel
        VolumeFeedback.shared.play(onDeviceUID: target.uid, volume: gain)
    }

    /// For writes made later on deviceQueue (USBWake): mark them as MeiSound's own, so they don't
    /// show the volume popup or make the icons flicker.
    private func ownWriteMarker(_ which: Int) -> () -> Void {
        { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.ownChangeUntil[which] = Date().addingTimeInterval(1.2) }
            }
        }
    }

    private func markOwnChange(_ which: Int) {
        ownChangeUntil[which] = Date().addingTimeInterval(0.4)
        // Once things settle, read the real state once in case the device did something else.
        resyncWork?.cancel()
        // Queued behind the pending device writes, so it reads their result.
        let work = DispatchWorkItem { [weak self, deviceQueue] in
            deviceQueue.async {
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.readLevels()
                    self.applyRouting()
                }
            }
        }
        resyncWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    func toggleMute(output which: Int, fromShortcut: Bool = false) {
        if which == 2 {
            settings.output2Enabled.toggle()
            output2Muted = !settings.output2Enabled || output2DeviceMuted
            applyRouting()
        } else if let d = output1 {
            markOwnChange(1)
            let newMuted = !output1Muted
            let id = d.id, transport = d.transport, name = d.name, wake = usbWake
            let quiet = ownWriteMarker(1)
            deviceQueue.async {
                if Devices.isMuted(id, .output) { wake.noteChange(id, muted: true) }
                if !newMuted { wake.willUnmute(id, transport: transport, name: name, onWrite: quiet) }
                Devices.setMuted(id, .output, newMuted)
                wake.noteChange(id, muted: newMuted)
            }
            output1Muted = newMuted
        }
        if fromShortcut { showHUD(for: which) }
    }

    func setInputVolume(_ v: Float) {
        guard let d = input else { return }
        Devices.setVolume(d.id, .input, v)
        readLevels()
    }

    func toggleInputMute() {
        guard let d = input else { return }
        Devices.setMuted(d.id, .input, !Devices.isMuted(d.id, .input))
        readLevels()
    }

    func setAlertVolume(_ v: Float) {
        alertVolume = max(0, min(1, v))
        AlertVolume.set(alertVolume)
    }

    func setSystemSoundsRoute(_ r: Route) {
        settings.systemSoundsRoute = r == .both ? .one : r
        settings.systemSoundsUID = nil
        applySystemSoundsRoute()
    }

    /// Pins system sounds to one device; nil goes back to following the route (output 1 or 2).
    func setSystemSoundsDevice(_ d: AudioDevice?) {
        settings.systemSoundsUID = d?.key
        applySystemSoundsRoute()
    }

    /// The device system sounds actually play on. A pinned device that is disconnected falls back to output 1.
    var systemSoundsDevice: AudioDevice? {
        if let uid = settings.systemSoundsUID {
            return outputs.first { $0.key == uid } ?? output1
        }
        return settings.systemSoundsRoute == .two ? (output2 ?? output1) : output1
    }

    /// True while system sounds are pinned to a connected device of their own.
    var systemSoundsPinned: Bool {
        guard let uid = settings.systemSoundsUID else { return false }
        return outputs.contains { $0.key == uid }
    }

    private func applySystemSoundsRoute() {
        if let t = systemSoundsDevice, Devices.defaultSystemOutput() != t.id { Devices.setDefaultSystemOutput(t.id) }
    }

    private func showHUD(for which: Int) {
        guard settings.showHUD, let d = which == 1 ? output1 : output2 else { return }
        let vol = which == 1 ? output1Volume : output2Volume
        let muted = which == 1 ? output1Muted : output2Muted
        VolumeHUD.shared.show(symbol: symbol(for: d), level: vol, muted: muted)
    }

    // MARK: Device looks

    func symbol(for d: AudioDevice) -> String { settings.devices[d.key]?.symbol ?? d.defaultSymbol }
    func displayName(for d: AudioDevice) -> String {
        let a = settings.devices[d.key]?.alias ?? ""
        return a.isEmpty ? d.name : a
    }
    func setSymbol(_ s: String, for d: AudioDevice) { settings.devices[d.key, default: DeviceLook()].symbol = s }
    func setAlias(_ a: String, for d: AudioDevice) { settings.devices[d.key, default: DeviceLook()].alias = a }

    var menuBarSymbol: String {
        if output1Muted || output1Volume <= 0.001 { return "speaker.slash.fill" }
        if settings.menuBarShowsDeviceIcon, let d = output1 { return symbol(for: d) }
        return "speaker.wave.3.fill"
    }

    // MARK: Apps

    func refreshApps() {
        let snap = Processes.snapshot()
        let now = Date()
        var map: [String: AudioApp] = [:]
        for a in snap {
            map[a.bundleID] = a
            if firstSeen[a.bundleID] == nil { firstSeen[a.bundleID] = now }
            if a.isPlaying { lastPlayed[a.bundleID] = now }
        }
        let changed = map != liveApps
        liveApps = map
        rebuildRows()
        if changed { applyRouting() }
    }

    private func isRecentlyPlaying(_ id: String) -> Bool {
        guard let t = lastPlayed[id] else { return false }
        return Date().timeIntervalSince(t) < grace
    }

    private func rebuildRows() {
        favoriteRows = settings.favorites.map { id in
            AppRow(bundleID: id,
                   name: liveApps[id]?.name ?? Processes.name(forBundleID: id),
                   isPlaying: liveApps[id] != nil && isRecentlyPlaying(id),
                   isRunning: liveApps[id] != nil || !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty,
                   setting: settings.apps[id] ?? AppSetting())
        }
        otherRows = liveApps.values
            .filter { !settings.favorites.contains($0.bundleID) && isRecentlyPlaying($0.bundleID) }
            .sorted { (firstSeen[$0.bundleID] ?? .distantPast) > (firstSeen[$1.bundleID] ?? .distantPast) }
            .map { AppRow(bundleID: $0.bundleID, name: $0.name, isPlaying: true, isRunning: true,
                          setting: settings.apps[$0.bundleID] ?? AppSetting()) }
    }

    func updateApp(_ id: String, _ change: (inout AppSetting) -> Void) {
        var s = settings.apps[id] ?? AppSetting()
        change(&s)
        settings.apps[id] = s.isDefault ? nil : s
        rebuildRows()
        applyRouting()
    }

    func toggleFavorite(_ id: String) {
        if let i = settings.favorites.firstIndex(of: id) {
            settings.favorites.remove(at: i)
        } else {
            settings.favorites.append(id)
        }
        rebuildRows()
    }

    func moveFavorite(_ id: String, before target: String) {
        guard id != target, let from = settings.favorites.firstIndex(of: id) else { return }
        var f = settings.favorites
        f.remove(at: from)
        let to = f.firstIndex(of: target) ?? f.count
        f.insert(id, at: to)
        settings.favorites = f
        rebuildRows()
    }

    func addFavorite(bundleID: String) {
        guard !settings.favorites.contains(bundleID) else { return }
        settings.favorites.append(bundleID)
        rebuildRows()
    }

    // MARK: Routing

    /// Builds the per-output tap plan. Apps left at 100% on output 1 get no tap at all.
    func applyRouting() {
        guard let o1 = output1 else { engine.stopAll(); return }
        let o2 = output2
        let o2On = settings.output2Enabled
        let soft1: Float = hasHW(o1) ? 1 : (settings.softVolume[o1.key] ?? 1)
        // Everything on output 2 comes through our taps, so 0% (or a muted device) also
        // zeroes the tap gain. That keeps it silent even on devices without a working mute.
        let soft2: Float = o2.map { d in
            if hasHW(d) {
                // Uses the levels we already track (kept current by listeners and setVolume)
                // instead of reading the device on every step.
                return (output2Volume <= 0.0001 || output2DeviceMuted) ? 0 : 1
            }
            return settings.softVolume[d.key] ?? 1
        } ?? 1

        var plan: [String: [TapRequest]] = [o1.uid: []]
        if let o2 { plan[o2.uid] = [] }

        for (id, app) in liveApps.sorted(by: { $0.key < $1.key }) {
            let s = settings.apps[id] ?? AppSetting()
            var route = s.route
            if o2 == nil && route != .one { route = .one }
            let needsTap = !s.isDefault || soft1 < 0.999
            guard needsTap || (route != .one) else { continue }
            let g: Float = s.muted ? 0 : s.volume
            if route == .one || route == .both {
                plan[o1.uid]?.append(TapRequest(key: id, processObjects: app.processObjects, gain: g * soft1))
            }
            if let o2, route == .two || route == .both {
                plan[o2.uid]?.append(TapRequest(key: id, processObjects: app.processObjects, gain: o2On ? g * soft2 : 0))
            }
        }
        engine.apply(plan)
    }

    // MARK: Shortcuts

    func configureShortcuts() {
        let hk = HotkeyManager.shared
        hk.removeAll()
        for t in ShortcutTarget.allCases {
            let sc = settings.shortcuts(for: t)
            if sc.mode == .macKeys { continue }
            if let s = sc.down { hk.register(s) { [weak self] in self?.step(t, -1) } }
            if let s = sc.up { hk.register(s) { [weak self] in self?.step(t, 1) } }
            if let s = sc.mute { hk.register(s) { [weak self] in self?.mute(t) } }
        }
        if let s = settings.swapShortcut { hk.register(s) { [weak self] in self?.swapOutputs() } }
        updateMediaKeyTap()
    }

    func setShortcut(_ t: ShortcutTarget, _ change: (inout TargetShortcuts) -> Void) {
        var sc = settings.shortcuts(for: t)
        change(&sc)
        // Only one output can own the Mac volume keys.
        if sc.mode == .macKeys {
            for other in [ShortcutTarget.output1, .output2] where other != t {
                settings.shortcuts[other, default: TargetShortcuts()].mode = .custom
            }
        }
        settings.shortcuts[t] = sc
        configureShortcuts()
    }

    private func step(_ t: ShortcutTarget, _ dir: Float, fine: Bool = false) {
        let d = settings.stepFraction / (fine ? 4 : 1) * dir
        switch t {
        case .output1: setVolume(output: 1, output1Volume + d, fromShortcut: true)
        case .output2: setVolume(output: 2, output2Volume + d, fromShortcut: true)
        case .input: setInputVolume(inputVolume + d)
        case .system: setAlertVolume(alertVolume + d)
        }
    }

    private func mute(_ t: ShortcutTarget) {
        switch t {
        case .output1: toggleMute(output: 1, fromShortcut: true)
        case .output2: toggleMute(output: 2, fromShortcut: true)
        case .input: toggleInputMute()
        case .system: setAlertVolume(alertVolume > 0 ? 0 : 0.5)
        }
    }

    /// The key tap runs only when MeiSound must own the volume keys: output 2 uses them,
    /// or output 1 uses them and either its device has no hardware volume or the user wants
    /// MeiSound's popup to replace the macOS one.
    /// Whether MeiSound is set to catch the Mac volume keys (output 1 popup replacement or output 2).
    var catchesVolumeKeys: Bool { volumeKeyOwner != nil }

    private var volumeKeyOwner: ShortcutTarget? {
        if settings.shortcuts(for: .output2).mode == .macKeys { return .output2 }
        if settings.shortcuts(for: .output1).mode == .macKeys, let o1 = output1 {
            if !hasHW(o1) { return .output1 }
            if settings.replaceSystemHUD && settings.showHUD { return .output1 }
        }
        return nil
    }

    func setReplaceSystemHUD(_ on: Bool) {
        settings.replaceSystemHUD = on
        updateMediaKeyTap()
    }

    func setShowHUD(_ on: Bool) {
        settings.showHUD = on
        updateMediaKeyTap()
    }

    private func updateMediaKeyTap() {
        if volumeKeyOwner != nil {
            mediaKeys.start()
            volumeKeysPermitted = MediaKeyTap.hasPermission(prompt: false)
        } else {
            mediaKeys.stop()
            updateKeyConflicts([])
            volumeKeysPermitted = true
        }
    }

    /// Keeps the list current and warns once per app per launch (unless the user said not to).
    private func updateKeyConflicts(_ apps: [KeyTapApp]) {
        if keyConflicts != apps { keyConflicts = apps }
        guard let app = apps.first(where: { !warnedKeyConflicts.contains($0.id) && !settings.ignoredKeyConflicts.contains($0.id) })
        else { return }
        warnedKeyConflicts.insert(app.id)   // one alert at a time; the next check shows the next app
        DispatchQueue.main.async { [weak self] in self?.showKeyConflictAlert(app) }
    }

    private func showKeyConflictAlert(_ app: KeyTapApp) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        if let icon = app.icon { alert.icon = icon }
        alert.messageText = "Volume keys conflict with \(app.name)"
        var info = "\(app.name) is also catching the Mac volume keys. MeiSound's volume popup may then not appear, and macOS shows its own instead."
        if app.name.localizedCaseInsensitiveContains("BetterDisplay") {
            info += "\n\nIn BetterDisplay's settings, turn off “Listen to native audio keys”."
        } else {
            info += "\n\nTurn off the volume or media key option in \(app.name)."
        }
        alert.informativeText = info
        alert.addButton(withTitle: "OK")
        if app.bundleURL != nil { alert.addButton(withTitle: "Open \(app.name)") }
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Don’t warn me about this app again"
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        if alert.suppressionButton?.state == .on { settings.ignoredKeyConflicts.insert(app.id) }
        if response == .alertSecondButtonReturn { app.open() }
    }

    private func handleMediaKey(_ key: MediaKeyTap.Key, fine: Bool) {
        guard let owner = volumeKeyOwner else { return }
        switch key {
        case .up: step(owner, 1, fine: fine)
        case .down: step(owner, -1, fine: fine)
        case .mute: mute(owner)
        }
    }

    // MARK: Login item

    func openSettings(tab: String? = nil) {
        if let tab { settingsTab = tab }
        openSettingsAction?()
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("MeiSound login item: \(error)")
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}
