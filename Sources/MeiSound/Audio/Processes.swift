import AppKit
import CoreAudio

/// One audio-producing app, with all of its helper processes merged in.
struct AudioApp: Identifiable, Equatable {
    var id: String { bundleID }
    let bundleID: String
    let name: String
    let pid: pid_t
    var processObjects: [AudioObjectID]
    var isPlaying: Bool
}

/// Reads the Core Audio process list (macOS 14.2+) and groups processes by app.
enum Processes {
    private typealias ResponsibleFn = @convention(c) (pid_t) -> pid_t
    private static let responsible: ResponsibleFn? = {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(sym, to: ResponsibleFn.self)
    }()

    static func snapshot() -> [AudioApp] {
        let objects = AO.getArray(AO.system, AO.address(kAudioHardwarePropertyProcessObjectList), of: AudioObjectID.self)
        let ownPID = ProcessInfo.processInfo.processIdentifier
        var byApp: [String: AudioApp] = [:]

        for obj in objects {
            let pid: pid_t = AO.get(obj, AO.address(kAudioProcessPropertyPID), default: -1)
            guard pid > 0, pid != ownPID else { continue }
            let running: UInt32 = AO.get(obj, AO.address(kAudioProcessPropertyIsRunningOutput), default: 0)
            guard let app = owningApp(for: pid, bundleID: AO.getString(obj, AO.address(kAudioProcessPropertyBundleID))) else { continue }
            let key = app.bundleIdentifier ?? "pid.\(app.processIdentifier)"
            if var existing = byApp[key] {
                existing.processObjects.append(obj)
                existing.isPlaying = existing.isPlaying || running != 0
                byApp[key] = existing
            } else {
                byApp[key] = AudioApp(bundleID: key,
                                      name: app.localizedName ?? key,
                                      pid: app.processIdentifier,
                                      processObjects: [obj],
                                      isPlaying: running != 0)
            }
        }
        return Array(byApp.values)
    }

    /// Maps a helper process (browser renderer, WebKit, Electron) to the app the user sees.
    private static func owningApp(for pid: pid_t, bundleID: String?) -> NSRunningApplication? {
        let regular = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        if let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular {
            return app
        }
        if let fn = responsible {
            let rpid = fn(pid)
            if rpid > 0, rpid != pid, let app = NSRunningApplication(processIdentifier: rpid), app.activationPolicy == .regular {
                return app
            }
        }
        if let bid = bundleID {
            if let match = regular
                .filter({ guard let b = $0.bundleIdentifier else { return false }; return bid.hasPrefix(b) })
                .max(by: { ($0.bundleIdentifier?.count ?? 0) < ($1.bundleIdentifier?.count ?? 0) }) {
                return match
            }
        }
        return nil
    }

    /// Icons are looked up once per bundle ID: menu rows re-render on every volume step.
    @MainActor private static var iconCache: [String: NSImage] = [:]

    @MainActor static func icon(forBundleID id: String) -> NSImage {
        if let cached = iconCache[id] { return cached }
        let icon = lookupIcon(id)
        iconCache[id] = icon
        return icon
    }

    private static func lookupIcon(_ id: String) -> NSImage {
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first, let icon = app.icon {
            return icon
        }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil) ?? NSImage()
    }

    static func name(forBundleID id: String) -> String {
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first, let n = app.localizedName { return n }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        }
        return id
    }
}
