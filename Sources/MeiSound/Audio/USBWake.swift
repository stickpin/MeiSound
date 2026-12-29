import CoreAudio
import Foundation
import os

private let log = Logger(subsystem: "MeiSound", category: "USBWake")

/// Some USB speakers (seen with the EDIFIER M60) ignore an unmute that arrives while they wake up
/// after a long time muted: the Mac then plays to them normally, they report "unmuted", but stay
/// silent until power-cycled. What brings them back is a full mute → unmute with a short pause
/// while they're awake, so MeiSound does exactly that, once, shortly after it unmutes such a device.
///
/// Off by default: only for USB outputs the user switched it on for (Settings › Devices, "Wake
/// speakers after a long mute"), and only when the device had been muted for a while (or since before
/// MeiSound started). It waits until the volume has stopped changing for a second (the user is
/// usually still turning it up), and is dropped if the device is muted again meanwhile.
final class USBWake {
    /// How long a device must have been muted for the wake to run. Default 5 minutes; settable
    /// for testing with `defaults write com.meisound.app USBWakeAfterMutedSeconds -float <s>`.
    static var threshold: TimeInterval {
        UserDefaults.standard.object(forKey: "USBWakeAfterMutedSeconds") != nil
            ? UserDefaults.standard.double(forKey: "USBWakeAfterMutedSeconds") : 300
    }

    private struct Pending { var token: Int; let name: String; let onWrite: () -> Void }

    private let queue: DispatchQueue          // the same serial queue as all other device writes
    /// Since when each device is muted; `distantPast` if it was already muted when MeiSound first saw it.
    private var mutedAt: [AudioObjectID: Date] = [:]
    private var seenUnmuted: Set<AudioObjectID> = []
    private var pending: [AudioObjectID: Pending] = [:]
    private var inProgress: Set<AudioObjectID> = []
    private var enabled: Set<AudioObjectID> = []
    private let lock = NSLock()

    init(queue: DispatchQueue) { self.queue = queue }

    /// The devices it may run for; any other device's pending wake is dropped.
    func setEnabled(_ ids: Set<AudioObjectID>) {
        lock.lock(); defer { lock.unlock() }
        enabled = ids
        for id in pending.keys where !ids.contains(id) { pending[id] = nil }
    }

    /// Call after every mute/volume change MeiSound makes on a device (any thread).
    /// Muted again: the pending wake is dropped. Still unmuted: it waits another second.
    func noteChange(_ id: AudioObjectID, muted: Bool) {
        lock.lock(); defer { lock.unlock() }
        if muted {
            if mutedAt[id] == nil { mutedAt[id] = seenUnmuted.contains(id) ? Date() : .distantPast }
            pending[id] = nil
        } else {
            mutedAt[id] = nil
            seenUnmuted.insert(id)
            if pending[id] != nil { schedule(id) }
        }
    }

    /// Called right before (or as soon as it sees) `id` being unmuted. Starts the wake if the device
    /// had been muted long enough.
    func willUnmute(_ id: AudioObjectID, transport: UInt32, name: String, onWrite: @escaping () -> Void) {
        guard transport == kAudioDeviceTransportTypeUSB else { return }
        lock.lock(); defer { lock.unlock() }
        guard enabled.contains(id) else { return }
        guard let since = mutedAt[id], pending[id] == nil else { return }
        let mutedFor = Date().timeIntervalSince(since)
        guard mutedFor >= Self.threshold else { return }
        log.notice("\(name, privacy: .public) unmuted after \(since == .distantPast ? "being muted since before MeiSound saw it" : "\(Int(mutedFor)) s muted", privacy: .public): re-sending mute/unmute once the volume settles")
        pending[id] = Pending(token: 0, name: name, onWrite: onWrite)
        schedule(id)
    }

    /// (Re)starts the one-second wait. Call with `lock` held.
    private func schedule(_ id: AudioObjectID) {
        guard var p = pending[id] else { return }
        p.token += 1
        pending[id] = p
        let token = p.token
        queue.asyncAfter(deadline: .now() + 1.0) { [self] in run(id, token) }
    }

    private func run(_ id: AudioObjectID, _ token: Int) {
        lock.lock()
        guard let p = pending[id], p.token == token, enabled.contains(id) else { lock.unlock(); return }   // superseded or switched off
        pending[id] = nil
        lock.unlock()
        guard !Devices.isMuted(id, .output) else {
            log.notice("\(p.name, privacy: .public): wake skipped (muted again)"); return
        }
        let volume = Devices.volume(id, .output)
        guard volume > 0.0001 else { log.notice("\(p.name, privacy: .public): wake skipped (volume 0)"); return }
        p.onWrite()
        lock.lock(); inProgress.insert(id); lock.unlock()
        Devices.setMuted(id, .output, true)
        queue.asyncAfter(deadline: .now() + 0.5) { [self] in
            // Always unmute again, even if something changed meanwhile: never leave it muted.
            p.onWrite()
            Devices.setMuted(id, .output, false)
            Devices.setVolume(id, .output, volume)
            lock.lock(); inProgress.remove(id); lock.unlock()
            log.notice("\(p.name, privacy: .public): mute/unmute re-sent")
        }
    }

    /// Quitting mid-wake: unmute right away (synchronously).
    func finish() {
        lock.lock(); let ids = inProgress; lock.unlock()
        for id in ids { Devices.setMuted(id, .output, false) }
    }
}
