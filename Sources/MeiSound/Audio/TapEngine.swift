import CoreAudio
import AudioToolbox
import Foundation
import os

private let log = Logger(subsystem: "MeiSound", category: "TapEngine")

/// What one routed app needs on one output.
struct TapRequest: Equatable {
    let key: String                 // bundle ID
    let processObjects: [AudioObjectID]
    var gain: Float
}

/// One private aggregate device per output, holding the output device plus one
/// muting process tap per routed app. A single IOProc sums the taps with per-app gain.
final class OutputMixer {
    let outputUID: String
    private(set) var keys: [String] = []
    private var objectSets: [[AudioObjectID]] = []
    private var taps: [AudioObjectID] = []
    private var aggregate = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private let maxTaps = 64
    private let gains: UnsafeMutablePointer<Float>
    private var tapCount = 0
    private var tapOffset = 0
    private var gainMap: [String: Int] = [:]
    /// Stereo channel order the running IOProc was built with.
    private(set) var stereoChannels: [UInt32] = [1, 2]

    init(outputUID: String) {
        self.outputUID = outputUID
        gains = .allocate(capacity: maxTaps)
        gains.initialize(repeating: 1, count: maxTaps)
    }

    deinit {
        teardown()
        gains.deallocate()
    }

    /// True when the set of apps (or their processes) differs from what is running now.
    func needsRebuild(for requests: [TapRequest]) -> Bool {
        if requests.map(\.key) != keys || requests.map(\.processObjects) != objectSets { return true }
        // Rebuild when the device's left/right order changed (L/R swap switched).
        let now = Devices.id(forUID: outputUID).flatMap { Devices.stereoChannels($0) } ?? [1, 2]
        return !requests.isEmpty && now != stereoChannels
    }

    func apply(_ requests: [TapRequest]) {
        if needsRebuild(for: requests) {
            rebuild(requests)
        } else {
            for r in requests { if let i = gainMap[r.key] { gains[i] = r.gain } }
        }
    }

    private func rebuild(_ requests: [TapRequest]) {
        teardown()
        guard !requests.isEmpty else { return }
        let reqs = Array(requests.prefix(maxTaps))

        var tapUIDs: [String] = []
        var ok: [TapRequest] = []
        for r in reqs {
            let desc = CATapDescription(stereoMixdownOfProcesses: r.processObjects)
            desc.uuid = UUID()
            desc.name = "MeiSound tap \(r.key)"
            desc.isPrivate = true
            desc.muteBehavior = .mutedWhenTapped
            var tapID = AudioObjectID(kAudioObjectUnknown)
            let status = AudioHardwareCreateProcessTap(desc, &tapID)
            guard status == noErr, let uid = AO.getString(tapID, AO.address(kAudioTapPropertyUID)) else {
                log.error("Tap creation failed for \(r.key, privacy: .public): \(status)")
                continue
            }
            taps.append(tapID)
            tapUIDs.append(uid)
            ok.append(r)
        }
        guard !taps.isEmpty else { return }

        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "MeiSound \(outputUID)",
            kAudioAggregateDeviceUIDKey: "MeiSound-\(UUID().uuidString)",
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: tapUIDs.map { [kAudioSubTapUIDKey: $0, kAudioSubTapDriftCompensationKey: true] }
        ]
        var agg = AudioObjectID(kAudioObjectUnknown)
        let st = AudioHardwareCreateAggregateDevice(description as CFDictionary, &agg)
        guard st == noErr else {
            log.error("Aggregate creation failed: \(st)")
            teardown()
            return
        }
        aggregate = agg
        tapCount = taps.count
        // Taps are appended after the sub-device's own input streams.
        tapOffset = max(0, Devices.streamCount(agg, .input) - tapCount)
        for (i, r) in ok.enumerated() { gains[i] = r.gain }

        let gains = self.gains
        let count = tapCount
        let offset = tapOffset
        // Left/right output channels, as macOS uses them for stereo on this device (MeiSound's
        // L/R swap sets this to 2,1). Our IOProc writes raw device channels, so map them here.
        let stereo = Devices.id(forUID: outputUID).flatMap { Devices.stereoChannels($0) } ?? [1, 2]
        let left = Int(max(1, stereo[0])) - 1, right = Int(max(1, stereo[1])) - 1
        stereoChannels = stereo
        var proc: AudioDeviceIOProcID?
        let ioStatus = AudioDeviceCreateIOProcIDWithBlock(&proc, agg, nil) { _, inInput, _, outOutput, _ in
            OutputMixer.mix(input: inInput, output: outOutput, gains: gains, tapCount: count, tapOffset: offset,
                            left: left, right: right)
        }
        guard ioStatus == noErr, let p = proc else {
            log.error("IOProc creation failed: \(ioStatus)")
            teardown()
            return
        }
        procID = p
        AudioDeviceStart(agg, p)
        // Record the full request so a failed tap is not retried on every refresh.
        keys = reqs.map(\.key)
        objectSets = reqs.map(\.processObjects)
        gainMap = ok.enumerated().reduce(into: [:]) { $0[$1.element.key] = $1.offset }
        log.info("Mixer for \(self.outputUID, privacy: .public) running \(self.keys.count) taps")
    }

    func teardown() {
        if let p = procID, aggregate != kAudioObjectUnknown {
            AudioDeviceStop(aggregate, p)
            AudioDeviceDestroyIOProcID(aggregate, p)
        }
        procID = nil
        if aggregate != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregate)
            aggregate = AudioObjectID(kAudioObjectUnknown)
        }
        for t in taps { AudioHardwareDestroyProcessTap(t) }
        taps.removeAll()
        keys.removeAll()
        objectSets.removeAll()
        gainMap.removeAll()
        tapCount = 0
    }

    /// Real-time audio thread: no allocation, no locks.
    private static func mix(input: UnsafePointer<AudioBufferList>,
                            output: UnsafeMutablePointer<AudioBufferList>,
                            gains: UnsafeMutablePointer<Float>,
                            tapCount: Int, tapOffset: Int, left: Int, right: Int) {
        let ins = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let outs = UnsafeMutableAudioBufferListPointer(output)

        for ob in outs {
            guard let od = ob.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let oc = max(1, Int(ob.mNumberChannels))
            let oFrames = Int(ob.mDataByteSize) / (MemoryLayout<Float>.size * oc)
            od.update(repeating: 0, count: oFrames * oc)

            for t in 0..<tapCount {
                let idx = tapOffset + t
                guard idx < ins.count else { break }
                let ib = ins[idx]
                guard let id = ib.mData?.assumingMemoryBound(to: Float.self) else { continue }
                let ic = max(1, Int(ib.mNumberChannels))
                let iFrames = Int(ib.mDataByteSize) / (MemoryLayout<Float>.size * ic)
                let frames = min(oFrames, iFrames)
                let g = gains[t]
                if g == 0 { continue }
                let l = left < oc ? left : 0, r = right < oc ? right : min(1, oc - 1)
                for f in 0..<frames {
                    if ic == 1 {
                        let s = id[f] * g
                        od[f * oc + l] += s
                        if r != l { od[f * oc + r] += s }
                    } else {
                        od[f * oc + l] += id[f * ic] * g
                        od[f * oc + r] += id[f * ic + 1] * g
                        // Any further channels (surround) pass straight through.
                        if ic > 2 { for c in 2..<min(oc, ic) { od[f * oc + c] += id[f * ic + c] * g } }
                    }
                }
            }
            // Hard clip as a last-resort safety net.
            for i in 0..<(oFrames * oc) { od[i] = max(-1, min(1, od[i])) }
        }
    }
}

/// Keeps one mixer per output device in sync with the routing the user chose.
final class TapEngine {
    private var mixers: [String: OutputMixer] = [:]

    func apply(_ plan: [String: [TapRequest]]) {
        for (uid, reqs) in plan {
            let m = mixers[uid] ?? OutputMixer(outputUID: uid)
            mixers[uid] = m
            m.apply(reqs)
        }
        for (uid, m) in mixers where plan[uid] == nil || plan[uid]!.isEmpty {
            m.teardown()
            mixers[uid] = nil
        }
    }

    func stopAll() {
        mixers.values.forEach { $0.teardown() }
        mixers.removeAll()
    }
}
