import Foundation

enum Route: String, Codable, CaseIterable {
    case one, two, both
    var label: String { self == .one ? "1" : self == .two ? "2" : "1+2" }
    var longLabel: String { self == .one ? "Output 1" : self == .two ? "Output 2" : "Both outputs" }
    var next: Route { self == .one ? .two : self == .two ? .both : .one }
}

struct AppSetting: Codable, Equatable {
    var volume: Float = 1
    var muted = false
    var route: Route = .one

    var isDefault: Bool { volume >= 0.999 && !muted && route == .one }
}

struct Shortcut: Codable, Equatable, Hashable {
    var keyCode: UInt32
    var carbonModifiers: UInt32
    var display: String
}

enum KeyMode: String, Codable { case macKeys, custom }

struct TargetShortcuts: Codable, Equatable {
    var mode: KeyMode = .custom
    var down: Shortcut?
    var up: Shortcut?
    var mute: Shortcut?
}

enum ShortcutTarget: String, Codable, CaseIterable, Identifiable {
    case output1, output2, input, system
    var id: String { rawValue }
    var title: String {
        switch self {
        case .output1: return "Output 1"
        case .output2: return "Output 2"
        case .input: return "Microphone"
        case .system: return "System sounds"
        }
    }
    var canUseMacKeys: Bool { self == .output1 || self == .output2 }
}

struct DeviceLook: Codable, Equatable {
    var symbol: String?
    var alias: String?
    /// Swap left and right channels on this output device.
    var swapLR: Bool?
    /// The device's stereo channels before MeiSound swapped them, restored when switched off.
    var originalStereo: [UInt32]?
    /// USB output only: re-send mute/unmute after a long mute (USBWake). Off unless switched on.
    var usbWake: Bool?
}

struct Settings: Codable, Equatable {
    var favorites: [String] = []
    var apps: [String: AppSetting] = [:]
    /// Device keys (`AudioDevice.key`) are used everywhere below; some names still say UID so that
    /// older settings files load.
    var output2UID: String?
    var output2Enabled = true
    var systemSoundsRoute: Route = .one
    /// When set, system sounds are pinned to this device (UID) instead of following output 1 or 2.
    var systemSoundsUID: String?
    var devices: [String: DeviceLook] = [:]
    /// Software volume for devices without hardware volume, keyed by device UID.
    var softVolume: [String: Float] = [:]
    var shortcuts: [ShortcutTarget: TargetShortcuts] = [
        .output1: TargetShortcuts(mode: .macKeys),
        .output2: TargetShortcuts(mode: .custom),
        .input: TargetShortcuts(),
        .system: TargetShortcuts()
    ]
    var swapShortcut: Shortcut?
    var openShortcut: Shortcut?
    var showPercentages = true
    var showHUD = true
    var menuBarShowsDeviceIcon = false
    var stepFraction: Float = 1.0 / 16.0
    /// Devices hidden from the menu's pickers, keyed by device UID (separate lists, since one device can be both).
    var hiddenOutputs: Set<String> = []
    var hiddenInputs: Set<String> = []
    /// Preferred device order (UIDs), set by dragging in Settings › Devices. Used to pick the
    /// next device when the one in use is hidden.
    var outputOrder: [String] = []
    var inputOrder: [String] = []
    /// Take over the Mac volume keys for output 1 so MeiSound's popup replaces the macOS one.
    var replaceSystemHUD = false
    /// Play a short click on the changed output when MeiSound changes its volume.
    var playFeedback = false
    /// Bluetooth addresses hidden from the pickers' "Bluetooth – not connected" section.
    var hiddenBluetooth: Set<String> = []

    /// Apps the user chose not to be warned about again for sharing the volume keys.
    var ignoredKeyConflicts: Set<String> = []

    func shortcuts(for t: ShortcutTarget) -> TargetShortcuts { shortcuts[t] ?? TargetShortcuts() }
}

extension Settings {
    /// Tolerant decoding: keys missing from an older settings file keep their defaults
    /// instead of making the whole file unreadable.
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func v<T: Decodable>(_ k: CodingKeys, _ d: T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)) ?? d }
        favorites = v(.favorites, favorites)
        apps = v(.apps, apps)
        output2UID = v(.output2UID, output2UID)
        output2Enabled = v(.output2Enabled, output2Enabled)
        systemSoundsRoute = v(.systemSoundsRoute, systemSoundsRoute)
        systemSoundsUID = v(.systemSoundsUID, systemSoundsUID)
        devices = v(.devices, devices)
        softVolume = v(.softVolume, softVolume)
        shortcuts = v(.shortcuts, shortcuts)
        swapShortcut = v(.swapShortcut, swapShortcut)
        openShortcut = v(.openShortcut, openShortcut)
        showPercentages = v(.showPercentages, showPercentages)
        showHUD = v(.showHUD, showHUD)
        menuBarShowsDeviceIcon = v(.menuBarShowsDeviceIcon, menuBarShowsDeviceIcon)
        stepFraction = v(.stepFraction, stepFraction)
        hiddenOutputs = v(.hiddenOutputs, hiddenOutputs)
        hiddenInputs = v(.hiddenInputs, hiddenInputs)
        outputOrder = v(.outputOrder, outputOrder)
        inputOrder = v(.inputOrder, inputOrder)
        replaceSystemHUD = v(.replaceSystemHUD, replaceSystemHUD)
        playFeedback = v(.playFeedback, playFeedback)
        hiddenBluetooth = v(.hiddenBluetooth, hiddenBluetooth)
        ignoredKeyConflicts = v(.ignoredKeyConflicts, ignoredKeyConflicts)
    }
}

enum SettingsStore {
    static var url: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MeiSound", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("settings.json")
    }

    static func load() -> Settings {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return Settings() }
        if let s = read(url) {
            rotateBackups()
            return s
        }
        // Never start empty over a file that can't be read: the next save would replace it.
        let stamp = Int(Date().timeIntervalSince1970)
        let broken = url.deletingLastPathComponent().appendingPathComponent("settings.broken-\(stamp).json")
        try? fm.copyItem(at: url, to: broken)
        NSLog("MeiSound: settings.json can't be read; kept as \(broken.lastPathComponent), using the backup")
        return (1...backupCount).lazy.compactMap { read(backup($0)) }.first ?? Settings()
    }

    private static let backupCount = 3
    private static func backup(_ n: Int) -> URL {
        url.deletingLastPathComponent().appendingPathComponent("settings.backup-\(n).json")
    }
    private static func read(_ u: URL) -> Settings? {
        (try? Data(contentsOf: u)).flatMap { try? JSONDecoder().decode(Settings.self, from: $0) }
    }

    /// Keeps the last few versions, one per launch that found changes. 1 is the newest.
    private static func rotateBackups() {
        let fm = FileManager.default
        guard let now = try? Data(contentsOf: url), now != (try? Data(contentsOf: backup(1))) else { return }
        for n in stride(from: backupCount, to: 1, by: -1) where fm.fileExists(atPath: backup(n - 1).path) {
            try? fm.removeItem(at: backup(n))
            try? fm.moveItem(at: backup(n - 1), to: backup(n))
        }
        try? now.write(to: backup(1), options: .atomic)
    }

    private static let saveQueue = DispatchQueue(label: "MeiSound.SettingsSave", qos: .utility)
    private static var pendingSave: DispatchWorkItem?

    /// Coalesced: settings can change many times a second (dragging a slider), so the file is
    /// written once, off the main thread, after changes pause for a moment.
    @MainActor static func save(_ s: Settings) {
        pendingSave?.cancel()
        let work = DispatchWorkItem { write(s) }
        pendingSave = work
        saveQueue.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    /// Immediate write, for quitting.
    @MainActor static func saveNow(_ s: Settings) {
        pendingSave?.cancel()
        pendingSave = nil
        saveQueue.sync { write(s) }
    }

    private static func write(_ s: Settings) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(s) { try? data.write(to: url, options: .atomic) }
    }
}
