import SwiftUI
import UniformTypeIdentifiers

struct MenuView: View {
    @EnvironmentObject var state: AppState
    @State private var dragging: String?

    var body: some View {
        VStack(spacing: 10) {
            if let err = state.bluetoothError {
                Text(err).font(.caption).foregroundStyle(.red)
            }
            Card(title: "System", trailing: AnyView(swapButton)) {
                OutputRow(which: 1)
                OutputRow(which: 2)
                InputRow()
                SystemSoundsRow()
            }
            Card(title: "Favorites", trailing: AnyView(Text(state.favoriteRows.isEmpty ? "" : "Drag to reorder").font(.caption).foregroundStyle(.secondary))) {
                if state.favoriteRows.isEmpty {
                    Text("Star an app below, or use Add favorite.")
                        .font(.callout).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12).padding(.vertical, 10)
                }
                ForEach(state.favoriteRows) { row in
                    AppRowView(row: row, isFavorite: true)
                        .opacity(dragging == row.bundleID ? 0.4 : 1)
                        .onDrag {
                            dragging = row.bundleID
                            return NSItemProvider(object: row.bundleID as NSString)
                        }
                        .onDrop(of: [.text], delegate: FavoriteDrop(target: row.bundleID, state: state, dragging: $dragging))
                }
            }
            if !state.otherRows.isEmpty {
                Card(title: "Also playing", trailing: nil) {
                    ForEach(state.otherRows) { row in AppRowView(row: row, isFavorite: false) }
                }
            }
            footer
        }
        .padding(10)
        .frame(width: 380)
        // Natural height: the popup panel is sized to exactly this.
        .fixedSize(horizontal: false, vertical: true)
    }

    private var swapButton: some View {
        Button { state.swapOutputs() } label: {
            Label("Swap", systemImage: "arrow.up.arrow.down").font(.caption)
        }
        .buttonStyle(.borderless)
        .disabled(state.output2 == nil)
        .help("Swap output 1 and output 2")
    }

    private var footer: some View {
        HStack {
            AddFavoriteMenu()
            Spacer()
            Button {
                state.openSettings()
            } label: {
                Image(systemName: "gearshape").font(.system(size: 14))
            }
            .buttonStyle(.borderless)
            .help("Settings")
        }
        .padding(.horizontal, 4)
    }
}

private struct FavoriteDrop: DropDelegate {
    let target: String
    let state: AppState
    @Binding var dragging: String?

    func dropEntered(info: DropInfo) {
        guard let d = dragging, d != target else { return }
        withAnimation(.easeInOut(duration: 0.15)) { state.moveFavorite(d, before: target) }
    }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool { dragging = nil; return true }
}

struct Card<Content: View>: View {
    let title: String
    let trailing: AnyView?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                trailing
            }
            .frame(height: 28)
            .padding(.horizontal, 12)
            content
        }
        .padding(.bottom, 4)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.06)))
    }
}

// MARK: Rows

/// Column widths shared by every row, so sliders start at one x and percentages and
/// trailing controls each line up in one column.
enum RowGrid {
    static let lead: CGFloat = 146      // everything before the slider (icon + name column)
    static let percent: CGFloat = 40
    static let trailing: CGFloat = 64   // output picker / mute button
}

/// SoundSource-style output picker: a capsule with the target device's icon (both icons for
/// Both) and an up/down chevron; click for a menu.
struct OutputPickerButton<Items: View>: View {
    let symbols: [String]
    let help: String
    @ViewBuilder let items: Items

    var body: some View {
        Menu { items } label: {
            HStack(spacing: 3) {
                HStack(spacing: symbols.count > 1 ? 2 : 0) {
                    ForEach(Array(symbols.enumerated()), id: \.offset) { _, s in
                        Image(systemName: s)
                            .font(.system(size: symbols.count > 1 ? 11 : 13))
                            .frame(width: symbols.count > 1 ? 17 : 22, height: 18)
                    }
                }
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(.secondary)
            }
            .frame(width: RowGrid.trailing - 4, height: 24)
            .background(Capsule().fill(Color.primary.opacity(0.10)))
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .frame(width: RowGrid.trailing)
        .help(help)
    }
}

/// Menu item with a device icon and an optional checkmark.
struct CheckItem: View {
    let title: String
    let symbol: String?
    let checked: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            if checked {
                Label(title, systemImage: "checkmark")
            } else if let symbol {
                Label { Text(title) } icon: { SymbolImage.menuItem(symbol) }
            } else {
                Text(title)
            }
        }
    }
}

/// Output picker for an app: Output 1, Output 2 or both.
struct AppRoutePicker: View {
    @EnvironmentObject var state: AppState
    let route: Route
    let set: (Route) -> Void

    var body: some View {
        let s1 = state.output1.map { state.symbol(for: $0) } ?? "speaker.slash"
        let s2 = state.output2.map { state.symbol(for: $0) } ?? "speaker.slash"
        let n1 = state.output1.map { state.displayName(for: $0) } ?? "None"
        let n2 = state.output2.map { state.displayName(for: $0) }
        let effective: Route = state.output2 == nil ? .one : route
        let symbols: [String] = switch effective {
        case .one: [s1]
        case .two: [s2]
        case .both: [s1, s2]
        }
        let help = switch effective {
        case .one: "Plays on output 1 (\(n1))"
        case .two: "Plays on output 2 (\(n2 ?? ""))"
        case .both: "Plays on both outputs"
        }
        OutputPickerButton(symbols: symbols, help: help) {
            CheckItem(title: "Output 1 — \(n1)", symbol: s1, checked: effective == .one) { set(.one) }
            CheckItem(title: "Output 2 — \(n2 ?? "none")", symbol: s2, checked: effective == .two) { set(.two) }
                .disabled(n2 == nil)
            CheckItem(title: "Both outputs", symbol: "rectangle.on.rectangle", checked: effective == .both) { set(.both) }
                .disabled(n2 == nil)
        }
    }
}

struct Percent: View {
    @EnvironmentObject var state: AppState
    let text: String
    var body: some View {
        if state.settings.showPercentages {
            Text(text).font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                .frame(width: RowGrid.percent, alignment: .trailing)
        }
    }
}

private func pct(_ v: Float) -> String { "\(Int((v * 100).rounded()))%" }

struct DeviceIcon: View {
    let symbol: String
    var body: some View {
        Image(systemName: symbol).font(.system(size: 15)).frame(width: 26, height: 24)
    }
}

/// Two-line device picker label: caption, then the selected device's (custom) name, with a chevron.
/// Drawn by us: `.menuStyle(.borderlessButton)` renders the label as a pop-up button title,
/// which keeps only the first line (the caption) on current macOS.
struct PickerLabel<Name: View>: View {
    let caption: String
    @ViewBuilder let content: Name

    var body: some View {
        HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 0) {
                Text(caption).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                content
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
    }
}

/// Second line of a PickerLabel: the device name, ellipsized.
func pickerName(_ text: String) -> some View {
    Text(text).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.tail)
}

extension View {
    /// Menu that shows its label exactly as built, in the picker column width.
    func pickerMenuStyle() -> some View {
        menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .frame(width: RowGrid.lead - 26 - 8, alignment: .leading)   // after the 26 pt device icon
    }
}

struct OutputRow: View {
    @EnvironmentObject var state: AppState
    let which: Int

    var body: some View {
        let dev = which == 1 ? state.output1 : state.output2
        let vol = which == 1 ? state.output1Volume : state.output2Volume
        let muted = which == 1 ? state.output1Muted : state.output2Muted
        HStack(spacing: 8) {
            DeviceIcon(symbol: dev.map { state.symbol(for: $0) } ?? "speaker.slash")
            Menu {
                ForEach(state.visibleOutputs) { d in
                    Button {
                        which == 1 ? state.setOutput1(d) : state.setOutput2(d)
                    } label: {
                        Label { Text(state.displayName(for: d)) } icon: { SymbolImage.menuItem(state.symbol(for: d)) }
                    }
                }
                if !state.bluetoothDevices.isEmpty {
                    Section("Bluetooth – not connected") {
                        ForEach(state.bluetoothDevices) { bt in
                            Button {
                                state.connectBluetooth(bt, asOutput: which)
                            } label: {
                                Label { Text("Connect \(bt.name)") } icon: { SymbolImage.menuItem(bt.symbol) }
                            }
                            .disabled(state.connectingAddress != nil)
                        }
                    }
                }
                if let d = dev, BluetoothAudio.isBluetooth(d) {
                    Divider()
                    Button("Disconnect \(state.displayName(for: d))") { state.disconnectBluetooth(d) }
                }
            } label: {
                PickerLabel(caption: "Output \(which)" + (dev.map { state.isSwapLR($0) } == true ? "  L⇄R" : "")
                                     + (dev.map { state.isHidden($0, output: true) } == true ? "  · hidden" : "")) {
                    if let addr = state.connectingAddress, let bt = state.bluetoothDevices.first(where: { $0.address == addr }) {
                        HStack(spacing: 4) {
                            ProgressView().controlSize(.mini)
                            pickerName("Connecting \(bt.name)…")
                        }
                    } else {
                        pickerName(dev.map { state.displayName(for: $0) } ?? "None")
                    }
                }
            }
            .pickerMenuStyle()
            Slider(value: Binding(get: { Double(vol) }, set: { state.setVolume(output: which, Float($0)) }), in: 0...1,
                   onEditingChanged: { editing in if !editing { state.playFeedback(output: which) } })
                .controlSize(.small)
                .disabled(dev == nil)
            Percent(text: muted ? (which == 2 ? "Off" : "Muted") : pct(vol))
            Button { state.toggleMute(output: which) } label: {
                Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.1.fill").frame(width: RowGrid.trailing, height: 24)
            }
            .buttonStyle(.borderless)
            .help(which == 2 ? (muted ? "Turn output 2 on" : "Turn output 2 off") : "Mute output 1")
            .disabled(dev == nil)
        }
        .frame(height: 40)
        .padding(.horizontal, 12)
    }
}

struct InputRow: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        HStack(spacing: 8) {
            DeviceIcon(symbol: state.input.map { state.symbol(for: $0) } ?? "mic.slash")
            Menu {
                ForEach(state.visibleInputs) { d in
                    Button { state.setInput(d) } label: { Label { Text(state.displayName(for: d)) } icon: { SymbolImage.menuItem(state.symbol(for: d)) } }
                }
            } label: {
                PickerLabel(caption: "Microphone" + (state.input.map { state.isHidden($0, output: false) } == true ? "  · hidden" : "")) {
                    pickerName(state.input.map { state.displayName(for: $0) } ?? "None")
                }
            }
            .pickerMenuStyle()
            Slider(value: Binding(get: { Double(state.inputVolume) }, set: { state.setInputVolume(Float($0)) }), in: 0...1)
                .controlSize(.small)
            Percent(text: state.inputMuted ? "Muted" : pct(state.inputVolume))
            Button { state.toggleInputMute() } label: {
                Image(systemName: state.inputMuted ? "mic.slash.fill" : "mic.fill").frame(width: RowGrid.trailing, height: 24)
            }
            .buttonStyle(.borderless)
            .help("Mute microphone")
        }
        .frame(height: 40)
        .padding(.horizontal, 12)
    }
}

struct SystemSoundsRow: View {
    @EnvironmentObject var state: AppState

    @ViewBuilder private var systemSoundsItems: some View {
        let route = state.settings.systemSoundsRoute
        let pinned = state.systemSoundsPinned
        let n1 = state.output1.map { state.displayName(for: $0) } ?? "None"
        let n2 = state.output2.map { state.displayName(for: $0) }
        CheckItem(title: "Follow output 1 — \(n1)", symbol: state.output1.map { state.symbol(for: $0) },
                  checked: !pinned && (route == .one || state.output2 == nil)) { state.setSystemSoundsRoute(.one) }
        CheckItem(title: "Follow output 2 — \(n2 ?? "none")", symbol: state.output2.map { state.symbol(for: $0) },
                  checked: !pinned && route == .two && state.output2 != nil) { state.setSystemSoundsRoute(.two) }
            .disabled(n2 == nil)
        Divider()
        ForEach(state.visibleOutputs) { d in
            CheckItem(title: state.displayName(for: d), symbol: state.symbol(for: d),
                      checked: pinned && state.settings.systemSoundsUID == d.key) { state.setSystemSoundsDevice(d) }
        }
    }

    var body: some View {
        let route = state.settings.systemSoundsRoute
        let dev = state.systemSoundsDevice
        let pinned = state.systemSoundsPinned
        HStack(spacing: 8) {
            DeviceIcon(symbol: "bell.fill")
            Menu {
                systemSoundsItems
            } label: {
                PickerLabel(caption: "System sounds") {
                    pickerName(dev.map { state.displayName(for: $0) } ?? "None")
                }
            }
            .pickerMenuStyle()
            Slider(value: Binding(get: { Double(state.alertVolume) }, set: { state.setAlertVolume(Float($0)) }), in: 0...1)
                .controlSize(.small)
            Percent(text: pct(state.alertVolume))
            OutputPickerButton(symbols: [dev.map { state.symbol(for: $0) } ?? "speaker.slash"],
                               help: pinned ? "Pinned to \(dev.map { state.displayName(for: $0) } ?? "a device")"
                                            : "Follows output \(route == .two && state.output2 != nil ? 2 : 1)") {
                systemSoundsItems
            }
        }
        .frame(height: 40)
        .padding(.horizontal, 12)
    }
}

struct AppRowView: View {
    @EnvironmentObject var state: AppState
    let row: AppRow
    let isFavorite: Bool

    var body: some View {
        HStack(spacing: 8) {
            if isFavorite {
                Image(systemName: "line.3.horizontal").font(.system(size: 10)).foregroundStyle(.tertiary).frame(width: 10)
            } else {
                Spacer().frame(width: 10)
            }
            Button { state.toggleFavorite(row.bundleID) } label: {
                Image(systemName: isFavorite ? "star.fill" : "star")
                    .font(.system(size: 11))
                    .foregroundStyle(isFavorite ? Color.yellow : Color.secondary)
                    .frame(width: 16)
            }
            .buttonStyle(.borderless)
            .help(isFavorite ? "Remove from favorites" : "Add to favorites")
            Image(nsImage: Processes.icon(forBundleID: row.bundleID))
                .resizable().frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 0) {
                Text(row.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    .foregroundStyle(row.isPlaying ? .primary : .secondary)
                HStack(spacing: 3) {
                    if row.isPlaying { PlayingBars() }
                    Text(row.isPlaying ? "Playing" : (row.isRunning ? "Idle" : "Not running"))
                        .font(.system(size: 9)).foregroundStyle(.secondary)
                }
            }
            .frame(width: RowGrid.lead - (10 + 8 + 16 + 8 + 28 + 8), alignment: .leading)
            Slider(value: Binding(get: { Double(row.setting.volume) },
                                  set: { v in state.updateApp(row.bundleID) { $0.volume = Float(v); $0.muted = false } }),
                   in: 0...1)
                .controlSize(.small)
            Percent(text: row.setting.muted ? "Muted" : pct(row.setting.volume))
            AppRoutePicker(route: row.setting.route) { r in state.updateApp(row.bundleID) { $0.route = r } }
        }
        .frame(height: 40)
        .padding(.horizontal, 12)
        .contentShape(Rectangle())
        .contextMenu {
            Button(row.setting.muted ? "Unmute" : "Mute") { state.updateApp(row.bundleID) { $0.muted.toggle() } }
            Button("Reset to 100% on output 1") { state.updateApp(row.bundleID) { $0 = AppSetting() } }
        }
    }
}

struct PlayingBars: View {
    @State private var on = false
    var body: some View {
        HStack(alignment: .bottom, spacing: 1) {
            ForEach(0..<3, id: \.self) { i in
                Capsule().fill(Color.green).frame(width: 2, height: on ? 7 : 3)
                    .animation(.easeInOut(duration: 0.45).repeatForever().delay(Double(i) * 0.15), value: on)
            }
        }
        .frame(height: 7)
        .onAppear { on = true }
    }
}

struct AddFavoriteMenu: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        Menu {
            let running = NSWorkspace.shared.runningApplications
                .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil && !state.settings.favorites.contains($0.bundleIdentifier!) }
                .sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
            ForEach(running, id: \.processIdentifier) { app in
                Button {
                    state.addFavorite(bundleID: app.bundleIdentifier!)
                } label: {
                    Label { Text(app.localizedName ?? "") } icon: { Image(nsImage: app.icon ?? NSImage()) }
                }
            }
            Divider()
            Button("Choose app…") { chooseApp() }
        } label: {
            Label("Add favorite", systemImage: "plus")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        StatusBarController.shared.closePanel()   // the popup floats above normal windows
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK {
            for url in panel.urls {
                if let id = Bundle(url: url)?.bundleIdentifier { state.addFavorite(bundleID: id) }
            }
        }
    }
}
