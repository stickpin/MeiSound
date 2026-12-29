import SwiftUI
import UniformTypeIdentifiers
import AppKit

/// Settings panes share one size; the window (SettingsWindow) puts them in toolbar tabs.
extension View {
    func settingsPaneSize() -> some View { frame(width: 640, height: 520) }
}

// MARK: Devices

private let iconChoices = [
    // Headphones & earbuds
    "headphones", "headset", "airpods", "airpods.gen3", "airpodspro", "airpodsmax",
    "beats.headphones", "beats.earphones", "beats.studiobuds", "earbuds", "earpods",
    // Speakers
    "speaker.wave.2", "speaker.wave.3", "hifispeaker", "hifispeaker.2", "hifispeaker.and.homepod",
    "homepod", "homepod.mini", "homepod.2", "tv.and.hifispeaker.fill",
    // Mixers, interfaces, receivers
    "slider.vertical.3", "slider.horizontal.3", "dial.medium", "dial.low", "hifireceiver", "radio",
    "pianokeys", "guitars",
    // Screens & computers
    "display", "display.2", "tv", "appletv", "laptopcomputer", "desktopcomputer", "macmini", "macstudio",
    "iphone", "ipad", "phone",
    // Other
    "airplayaudio", "car", "music.note", "music.quarternote.3", "music.note.list", "waveform",
    "waveform.circle", "mic", "music.mic", "bell", "gamecontroller"
]

struct DevicesPane: View {
    @EnvironmentObject var state: AppState
    @State private var selection: String?
    @State private var dragging: String?

    /// Selection keys carry the section ("out:"/"in:") so a device that is both is highlighted only where clicked.
    private var selectedUID: String? {
        guard let s = selection, let i = s.firstIndex(of: ":") else { return nil }
        return String(s[s.index(after: i)...])
    }

    private func header(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.top, 10)
            .padding(.bottom, 4)
            .background(.bar)
    }

    private func row(_ d: AudioDevice, hidden: Bool, key: String) -> some View {
        let on = selection == key || (selection == nil && all.first?.key == d.key && key.hasPrefix("out:"))
        // A tap gesture rather than a Button: a button takes the mouse-down, so the row couldn't
        // be dragged to reorder.
        return HStack(spacing: 6) {
            Image(systemName: "line.3.horizontal").font(.system(size: 10))
                .foregroundStyle(on ? Color.white.opacity(0.7) : Color.secondary.opacity(0.6))
                .help("Drag to reorder")
            DeviceListRow(device: d, hidden: hidden)
        }
            .foregroundStyle(on ? Color.white : Color.primary)
            .padding(.horizontal, 8)
            .frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 6).fill(on ? Color.accentColor : .clear))
            .contentShape(Rectangle())
            .onTapGesture { selection = key }
    }

    private func btRow(_ bt: BluetoothAudioDevice) -> some View {
        let key = "bt:" + bt.address
        let on = selection == key
        let hidden = state.isBluetoothHidden(bt)
        return Button { selection = key } label: {
            HStack {
                AlignedLabel(title: bt.name, symbol: bt.symbol).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 4)
                if hidden { Image(systemName: "eye.slash").foregroundStyle(.secondary).help("Hidden from the menu") }
            }
            .opacity(hidden ? 0.5 : 1)
            .foregroundStyle(on ? Color.white : Color.primary)
            .padding(.horizontal, 8)
            .frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 6).fill(on ? Color.accentColor : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var all: [AudioDevice] {
        var seen = Set<String>()
        return (state.orderedOutputs + state.orderedInputs).filter { seen.insert($0.key).inserted }
    }

    var body: some View {
        HStack(spacing: 0) {
            // A plain scroll view instead of a sidebar List: the List's first section header grew
            // into a tall blank band on recent macOS. Headers stay pinned while scrolling.
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2, pinnedViews: [.sectionHeaders]) {
                    Section {
                        ForEach(state.orderedOutputs, id: \.outputRowID) { d in
                            row(d, hidden: state.isHidden(d, output: true), key: "out:" + d.key)
                                .modifier(DeviceReorder(uid: d.key, output: true, dragging: $dragging))
                        }
                    } header: { header("Outputs") }
                    Section {
                        ForEach(state.orderedInputs, id: \.inputRowID) { d in
                            row(d, hidden: state.isHidden(d, output: false), key: "in:" + d.key)
                                .modifier(DeviceReorder(uid: d.key, output: false, dragging: $dragging))
                        }
                    } header: { header("Inputs") }
                    Text("Drag to set the order MeiSound uses when a device is hidden or unavailable.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 8).padding(.top, 8)
                    if !state.pairedBluetooth.isEmpty {
                        Section {
                            ForEach(state.pairedBluetooth) { bt in
                                btRow(bt)
                            }
                        } header: { header("Bluetooth") }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
            .frame(width: 220)
            .background(Color.primary.opacity(0.03))
            .onAppear { state.refreshBluetooth() }
            Divider()

            if let s = selection, s.hasPrefix("bt:"), let bt = state.pairedBluetooth.first(where: { "bt:" + $0.address == s }) {
                BluetoothDetail(device: bt).id(bt.address)
            } else if let uid = selectedUID ?? all.first?.key, let d = all.first(where: { $0.key == uid }) {
                DeviceDetail(device: d).id(d.key)
            } else {
                Text("No devices").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

/// Drag to reorder devices within their own list (outputs or inputs).
private struct DeviceReorder: ViewModifier {
    @EnvironmentObject var state: AppState
    let uid: String
    let output: Bool
    @Binding var dragging: String?

    func body(content: Content) -> some View {
        content
            .opacity(dragging == key ? 0.4 : 1)
            .onDrag {
                dragging = key
                return NSItemProvider(object: key as NSString)
            }
            .onDrop(of: [.text], delegate: Drop(target: uid, output: output, key: key, state: state, dragging: $dragging))
    }

    private var key: String { (output ? "out:" : "in:") + uid }

    struct Drop: DropDelegate {
        let target: String
        let output: Bool
        let key: String
        let state: AppState
        @Binding var dragging: String?

        func dropEntered(info: DropInfo) {
            let prefix = output ? "out:" : "in:"
            guard let d = dragging, d != key, d.hasPrefix(prefix) else { return }
            withAnimation(.easeInOut(duration: 0.15)) {
                state.moveDevice(String(d.dropFirst(prefix.count)), before: target, output: output)
            }
        }
        func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
        func performDrop(info: DropInfo) -> Bool { dragging = nil; return true }
    }
}

/// A device that is both output and input (Microsoft Teams Audio) is in both lists. They share one
/// lazy stack, where two rows with the same ID left one of them blank.
private extension AudioDevice {
    var outputRowID: String { "out:" + key }
    var inputRowID: String { "in:" + key }
}

private struct DeviceListRow: View {
    @EnvironmentObject var state: AppState
    let device: AudioDevice
    let hidden: Bool

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 0) {
                AlignedLabel(title: state.displayName(for: device), symbol: state.symbol(for: device))
                    .lineLimit(1)
                    .truncationMode(.tail)
                // Identical monitors are told apart by their serial number.
                if let s = device.serial {
                    Text(s).font(.system(size: 9)).opacity(0.65).padding(.leading, 30)
                }
            }
            Spacer(minLength: 4)
            if hidden { Image(systemName: "eye.slash").foregroundStyle(.secondary).help("Hidden from the menu") }
        }
        .opacity(hidden ? 0.5 : 1)
    }
}

private struct BluetoothDetail: View {
    @EnvironmentObject var state: AppState
    let device: BluetoothAudioDevice

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(systemName: device.symbol)
                    .font(.system(size: 30))
                    .frame(width: 60, height: 60)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Color.primary.opacity(0.08)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(device.name).font(.headline)
                    Text("Bluetooth · \(device.isConnected ? "Connected" : "Not connected")")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(device.address.uppercased()).font(.caption.monospaced()).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Toggle("Show in the menu’s Bluetooth list", isOn: Binding(
                    get: { !state.isBluetoothHidden(device) },
                    set: { state.setBluetoothHidden(!$0, device) }))
                Text("The Bluetooth list in the output pickers offers paired devices that aren’t connected, so you can connect them from MeiSound.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
        .padding(20)
    }
}

private struct DeviceDetail: View {
    @EnvironmentObject var state: AppState
    let device: AudioDevice
    @State private var alias = ""

    var body: some View {
        ScrollView {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(systemName: state.symbol(for: device))
                    .font(.system(size: 30))
                    .frame(width: 60, height: 60)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Color.primary.opacity(0.08)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(device.name).font(.headline)
                    Text([device.hasOutput ? "Output" : nil, device.hasInput ? "Input" : nil].compactMap { $0 }.joined(separator: " and ")
                         + (device.serial.map { " · Serial \($0)" } ?? ""))
                        .font(.caption).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Short name in the menu").font(.caption).foregroundStyle(.secondary)
                TextField(device.name, text: $alias)
                    .textFieldStyle(.roundedBorder)
                    // Only real edits: filling the field when the device is selected must not save.
                    .onChange(of: alias) { _, v in
                        if v != state.settings.devices[device.key]?.alias ?? "" { state.setAlias(v, for: device) }
                    }
            }
            VStack(alignment: .leading, spacing: 6) {
                if device.hasOutput {
                    Toggle("Show in the menu’s output list", isOn: Binding(
                        get: { !state.isHidden(device, output: true) },
                        set: { state.setHidden(!$0, device, output: true) }))
                    if state.canSwapLR(device) {
                        Toggle("Swap left and right channels", isOn: Binding(
                            get: { state.isSwapLR(device) },
                            set: { state.setSwapLR($0, for: device) }))
                    }
                    if state.canUSBWake(device) {
                        Toggle("Wake speakers after a long mute", isOn: Binding(
                            get: { state.isUSBWake(device) },
                            set: { state.setUSBWake($0, for: device) }))
                    }
                }
                if device.hasInput {
                    Toggle("Show in the menu’s microphone list", isOn: Binding(
                        get: { !state.isHidden(device, output: false) },
                        set: { state.setHidden(!$0, device, output: false) }))
                }
                Text("Hiding the device in use switches to the next visible one in your order. With no visible device left, output 1 and the microphone stay as they are and output 2 is None.").font(.caption).foregroundStyle(.secondary)
                if state.canUSBWake(device) {
                    Text("Turn on “Wake speakers” if these speakers stay silent after being muted for a while. You may hear a short gap when you unmute them.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if device.hasOutput && state.canSwapLR(device) {
                    Text("Swapping left and right applies to every app on this device, like “Configure Speakers” in Audio MIDI Setup.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Icon").font(.caption).foregroundStyle(.secondary)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 6), spacing: 8) {
                    ForEach(iconChoices.filter { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil }, id: \.self) { sym in
                        let on = state.symbol(for: device) == sym
                        Button { state.setSymbol(sym, for: device) } label: {
                            Image(systemName: sym).font(.system(size: 18)).frame(maxWidth: .infinity, minHeight: 40)
                                .background(RoundedRectangle(cornerRadius: 8).fill(on ? Color.accentColor.opacity(0.25) : Color.primary.opacity(0.06)))
                                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(on ? Color.accentColor : .clear))
                        }
                        .buttonStyle(.plain)
                        .help(sym)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        }
        .onAppear { alias = state.settings.devices[device.key]?.alias ?? "" }
    }
}

// MARK: Shortcuts

struct ShortcutsPane: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) { VolumeKeyWarnings() }
                .padding(.horizontal, 16).padding(.top, 12)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(ShortcutTarget.allCases) { t in TargetCard(target: t) }
            }
            .padding(16)
            HStack {
                Text("Swap outputs:").frame(width: 110, alignment: .trailing)
                ShortcutField(shortcut: state.settings.swapShortcut) { s in
                    state.settings.swapShortcut = s
                    state.configureShortcuts()
                }
            }
            .padding(.horizontal, 16)
        }
    }
}

private struct TargetCard: View {
    @EnvironmentObject var state: AppState
    let target: ShortcutTarget

    var body: some View {
        let sc = state.settings.shortcuts(for: target)
        let keys = sc.mode == .macKeys
        VStack(alignment: .leading, spacing: 10) {
            Text(target.title).font(.headline)
            if target.canUseMacKeys {
                Picker("", selection: Binding(get: { sc.mode }, set: { m in state.setShortcut(target) { $0.mode = m } })) {
                    Text("Mac volume keys").tag(KeyMode.macKeys)
                    Text("Custom").tag(KeyMode.custom)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            row("Volume Down", keys ? "F11" : nil, sc.down) { s in state.setShortcut(target) { $0.down = s } }
            row("Volume Up", keys ? "F12" : nil, sc.up) { s in state.setShortcut(target) { $0.up = s } }
            row("Mute", keys ? "F10" : nil, sc.mute) { s in state.setShortcut(target) { $0.mute = s } }
            Text(note(keys)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.06)))
    }

    private func note(_ keys: Bool) -> String {
        if !target.canUseMacKeys { return "Optional. Leave empty if you don’t need shortcuts here." }
        if keys {
            return target == .output1
                ? "Uses your keyboard’s volume keys. No permission needed while output 1 is the Mac default."
                : "MeiSound takes over the volume keys for output 2. Needs Accessibility permission."
        }
        return "Click a field and press a combo. Delete clears it, Esc cancels."
    }

    @ViewBuilder
    private func row(_ label: String, _ fixed: String?, _ s: Shortcut?, set: @escaping (Shortcut?) -> Void) -> some View {
        HStack {
            Text(label + ":").font(.callout).frame(width: 92, alignment: .trailing)
            if let f = fixed {
                Text(f).frame(maxWidth: .infinity, minHeight: 28)
                    .background(Capsule().fill(Color.primary.opacity(0.08)))
                    .foregroundStyle(.secondary)
            } else {
                ShortcutField(shortcut: s, onChange: set)
            }
        }
    }
}

/// Click to record a key combo; Delete clears, Esc cancels.
struct ShortcutField: View {
    let shortcut: Shortcut?
    let onChange: (Shortcut?) -> Void
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        Button {
            recording ? stop() : start()
        } label: {
            Text(recording ? "Press keys…" : (shortcut?.display ?? "Click to record"))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(shortcut == nil && !recording ? .secondary : .primary)
                .frame(maxWidth: .infinity, minHeight: 28)
                .background(Capsule().fill(Color.primary.opacity(0.1)))
                .overlay(Capsule().strokeBorder(recording ? Color.accentColor : .clear, lineWidth: 1.5))
        }
        .buttonStyle(.plain)
        .onDisappear { stop() }
    }

    private func start() {
        recording = true
        HotkeyManager.shared.paused = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            switch Int(e.keyCode) {
            case 53: stop()                         // Esc
            case 51, 117: onChange(nil); stop()     // Delete, Forward delete
            default:
                let flags = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
                let s = Shortcut(keyCode: UInt32(e.keyCode),
                                 carbonModifiers: HotkeyManager.carbonModifiers(flags),
                                 display: HotkeyManager.display(keyCode: e.keyCode, flags: flags, characters: e.charactersIgnoringModifiers))
                onChange(s)
                stop()
            }
            return nil
        }
    }

    private func stop() {
        recording = false
        HotkeyManager.shared.paused = false
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
    }
}

// MARK: General

struct GeneralPane: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        Form {
            Toggle("Launch at login", isOn: Binding(get: { state.launchAtLogin }, set: { state.setLaunchAtLogin($0) }))
            Toggle("Show percentages", isOn: $state.settings.showPercentages)
            Toggle("Show volume popup", isOn: Binding(get: { state.settings.showHUD }, set: { state.setShowHUD($0) }))
            Toggle("Replace the macOS volume popup", isOn: Binding(get: { state.settings.replaceSystemHUD }, set: { state.setReplaceSystemHUD($0) }))
                .disabled(!state.settings.showHUD || state.settings.shortcuts(for: .output1).mode != .macKeys)
            Text("MeiSound handles the Mac volume keys for output 1 and shows its own popup instead of the macOS one. Needs Accessibility permission, and output 1 must use the Mac volume keys (Shortcuts tab).")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            VolumeKeyWarnings()
            Toggle("Menu bar shows output 1 device icon", isOn: $state.settings.menuBarShowsDeviceIcon)
            Toggle("Play feedback when volume changes", isOn: $state.settings.playFeedback)
            Picker("Volume step", selection: $state.settings.stepFraction) {
                Text("2%").tag(Float(0.02))
                Text("5%").tag(Float(0.05))
                Text("1/16 (like macOS)").tag(Float(1.0 / 16.0))
                Text("10%").tag(Float(0.1))
            }
            Text("Hold ⌥⇧ with the volume keys for quarter steps.").font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .padding()
    }
}

/// Warnings shown while MeiSound catches the Mac volume keys: another app also catching them,
/// or Accessibility permission missing.
struct VolumeKeyWarnings: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        if state.catchesVolumeKeys {
            if !state.volumeKeysPermitted {
                warning("MeiSound needs Accessibility permission to catch the volume keys.", button: "Open Settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                }
            }
            ForEach(state.keyConflicts) { app in
                warning("\(app.name) is also using the volume keys.", button: app.bundleURL != nil ? "Open" : nil) { app.open() }
            }
        }
    }

    private func warning(_ text: String, button: String?, action: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(text).font(.caption).fixedSize(horizontal: false, vertical: true)
            Spacer()
            if let button { Button(button, action: action).controlSize(.small) }
        }
    }
}

// MARK: About

/// Same content and layout as the standard macOS About panel MeiRadio uses: icon, name,
/// "Version x.y.z" (no build number), and the copyright line from Info.plist.
struct AboutPane: View {
    private var info: [String: Any] { Bundle.main.infoDictionary ?? [:] }
    private var name: String { info["CFBundleName"] as? String ?? "MeiSound" }
    private var version: String { info["CFBundleShortVersionString"] as? String ?? "" }
    private var copyright: String { info["NSHumanReadableCopyright"] as? String ?? "" }

    var body: some View {
        VStack(spacing: 8) {
            Spacer()
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 128, height: 128)
            Text(name).font(.system(size: 20, weight: .bold))
            if !version.isEmpty {
                Text("Version \(version)").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if !copyright.isEmpty {
                Text(copyright)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.top, 6)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .textSelection(.enabled)
    }
}
