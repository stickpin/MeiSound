import AVFoundation

/// The short click macOS plays with "Play feedback when volume is changed", played on a
/// specific output device so an output 2 change is heard on output 2.
///
/// Starting playback on an audio device can take a noticeable moment (Bluetooth especially),
/// so all of it runs on a background queue, players are prepared once per device and reused,
/// and rapid requests (holding a volume key) collapse into one click after they settle.
final class VolumeFeedback: @unchecked Sendable {
    static let shared = VolumeFeedback()

    private static let soundURL: URL? = {
        let candidates = [
            "/System/Library/LoginPlugins/BezelServices.loginPlugin/Contents/Resources/volume.aiff",
            "/System/Library/Sounds/Tink.aiff",
            "/System/Library/Sounds/Pop.aiff"
        ]
        return candidates.map(URL.init(fileURLWithPath:)).first { FileManager.default.fileExists(atPath: $0.path) }
    }()

    private let queue = DispatchQueue(label: "MeiSound.VolumeFeedback", qos: .userInitiated)
    // Only touched on `queue`.
    private var players: [String: AVAudioPlayer] = [:]
    private var pending: [String: DispatchWorkItem] = [:]

    /// `volume` scales the click itself (used for devices with software volume only).
    func play(onDeviceUID uid: String, volume: Float = 1, settle: TimeInterval = 0.1) {
        queue.async { [self] in
            pending[uid]?.cancel()
            let work = DispatchWorkItem { [self] in
                pending[uid] = nil
                guard let p = player(for: uid) else { return }
                p.volume = max(0, min(1, volume))
                p.currentTime = 0
                if !p.isPlaying { p.play() }
            }
            pending[uid] = work
            queue.asyncAfter(deadline: .now() + settle, execute: work)
        }
    }

    private func player(for uid: String) -> AVAudioPlayer? {
        if let p = players[uid] { return p }
        guard let url = Self.soundURL, let p = try? AVAudioPlayer(contentsOf: url) else { return nil }
        p.currentDevice = uid
        p.prepareToPlay()
        players[uid] = p
        return p
    }
}
