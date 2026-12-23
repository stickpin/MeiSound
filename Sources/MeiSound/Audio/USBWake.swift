import CoreAudio
import Foundation
import os

private let log = Logger(subsystem: "MeiSound", category: "USBWake")

/// Some USB speakers (seen with the EDIFIER M60) ignore an unmute that arrives while they wake up
/// after a long time muted: the Mac then plays to them normally, they report "unmuted", but stay
/// silent until power-cycled. What brings them back is a full mute → unmute with a short pause
/// while they're awake, so MeiSound does exactly that, once, shortly after it unmutes such a device.
///
/// Only for USB outputs, only when the device had been muted for a while (or since before MeiSound
/// started), and cancelled if the user changes that device's mute or volume in between.
final class USBWake {
    /// How long a device must have been muted for the wake to run. Default 5 minutes; settable
    /// for testing with `defaults write com.meisound.app USBWakeAfterMutedSeconds -float <s>`.
    static var threshold: TimeInterval {
        let v = UserDefaults.standard.double(forKey: "USBWakeAfterMutedSeconds")
        return v > 0 || UserDefaults.standard.object(forKey: "USBWakeAfterMutedSeconds") != nil ? v : 300
    }

    private let queue: DispatchQueue          // the same serial queue as all other device writes
    private var mutedAt: [AudioObjectID: Date] = [:]
    private var generation: [AudioObjectID: Int] = [:]
    private var inProgress: Set<AudioObjectID> = []
    private let lock = NSLock()

    init(queue: DispatchQueue) { self.queue = queue }

    /// Call on every mute/volume change MeiSound makes on a device (any thread); cancels a pending wake.
    func noteChange(_ id: AudioObjectID, muted: Bool) {
        lock.lock(); defer { lock.unlock() }
        generation[id, default: 0] += 1
        if muted { if mutedAt[id] == nil { mutedAt[id] = Date() } } else { mutedAt[id] = nil }
    }

    /// Called on `queue` right before MeiSound unmutes `id`. Schedules the wake if it applies.
    func willUnmute(_ id: AudioObjectID, transport: UInt32, name: String, volume: Float, onWrite: @escaping () -> Void) {
        guard transport == kAudioDeviceTransportTypeUSB else { return }
        lock.lock()
        let since = mutedAt[id]
        let gen = generation[id, default: 0] + 1     // the change being made now bumps it to this
        lock.unlock()
        let mutedFor = since.map { Date().timeIntervalSince($0) } ?? .infinity   // muted before we saw it
        guard mutedFor >= Self.threshold else { return }
        log.notice("\(name, privacy: .public) unmuted after \(mutedFor.isFinite ? "\(Int(mutedFor)) s" : "a long time", privacy: .public) muted: re-sending mute/unmute in 1 s")
        queue.asyncAfter(deadline: .now() + 1.0) { [self] in
            guard current(id, gen), !Devices.isMuted(id, .output), Devices.volume(id, .output) > 0.0001 else {
                log.notice("\(name, privacy: .public): wake skipped (changed, muted or gone)"); return
            }
            onWrite()
            lock.lock(); inProgress.insert(id); lock.unlock()
            Devices.setMuted(id, .output, true)
            queue.asyncAfter(deadline: .now() + 0.5) { [self] in
                // Always unmute again, even if something changed meanwhile: never leave it muted.
                onWrite()
                Devices.setMuted(id, .output, false)
                if current(id, gen) { Devices.setVolume(id, .output, volume) }
                lock.lock(); inProgress.remove(id); lock.unlock()
                log.notice("\(name, privacy: .public): mute/unmute re-sent")
            }
        }
    }

    /// Quitting mid-wake: unmute right away (synchronously).
    func finish() {
        lock.lock(); let ids = inProgress; lock.unlock()
        for id in ids { Devices.setMuted(id, .output, false) }
    }

    private func current(_ id: AudioObjectID, _ gen: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return generation[id, default: 0] == gen
    }
}
