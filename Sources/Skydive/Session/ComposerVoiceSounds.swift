import AVFoundation
import DesktopCapture
import Foundation

/// Procedural audio feedback chimes mirroring `Skydive.ComposerVoiceSounds` (`start.caf` / `end.caf`).
///
/// Chimes are pre-rendered once as in-memory WAVs and played with `AVAudioPlayer` on a private serial
/// queue, so `play(_:)` never blocks the caller. (Starting an `AVAudioEngine` on the main thread could stall
/// for seconds while Bluetooth headsets switch profiles, freezing the composer right when voice starts.)
public final class ComposerVoiceSounds: @unchecked Sendable {
    public enum Chime: Sendable {
        case voiceStart
        case voiceEnd
        case stop
        case confirm
    }

    private let queue = DispatchQueue(label: "com.skydive.composer.sounds", qos: .userInitiated)
    private let wavs: [Chime: Data]
    /// Keeps the current player alive until it finishes or the next chime replaces it. Queue-confined.
    private var activePlayer: AVAudioPlayer?
    /// `AVAudioPlayer.delegate` is weak, so the releaser is kept here.
    private let releaser = PlayerReleaser()

    public init() {
        wavs = [
            .voiceStart: Self.renderWAV(notes: [(523.25, 0.08), (659.25, 0.11)]), // C5 -> E5 gentle lift
            .voiceEnd: Self.renderWAV(notes: [(587.33, 0.08), (440.0, 0.12)]), // D5 -> A4 soft settle
            .stop: Self.renderWAV(notes: [(392.0, 0.07), (329.63, 0.11)]), // G4 -> E4 stop tone
            .confirm: Self.renderWAV(notes: [(659.25, 0.07), (783.99, 0.09)]), // E5 -> G5 crisp confirm
        ]
        releaser.onFinish = { [weak self] player in
            guard let self else { return }
            self.queue.async {
                if self.activePlayer === player { self.activePlayer = nil }
            }
        }
    }

    public func play(_ chime: Chime) {
        guard let wav = wavs[chime] else { return }
        queue.async { [self] in
            activePlayer?.stop()
            activePlayer = nil
            guard let player = try? AVAudioPlayer(data: wav, fileTypeHint: AVFileType.wav.rawValue) else { return }
            player.delegate = releaser
            player.prepareToPlay()
            if player.play() {
                activePlayer = player
            }
        }
    }

    private static func renderWAV(notes: [(freq: Double, duration: Double)], sampleRate: Int = 44_100) -> Data {
        let rate = Double(sampleRate)
        var pcm = Data()
        for note in notes {
            let count = Int(note.duration * rate)
            for i in 0..<count {
                let t = Double(i) / rate
                let progress = Double(i) / Double(max(1, count))
                let env = sin(progress * .pi)
                let val = sin(2.0 * .pi * note.freq * t) * env * 0.16
                var sample = Int16(val * Double(Int16.max)).littleEndian
                withUnsafeBytes(of: &sample) { pcm.append(contentsOf: $0) }
            }
        }
        return WAVAudioEncoder.encodePCM16Mono(pcm, sampleRate: sampleRate)
    }
}

/// Releases a finished chime player so its audio output resources aren't held until the next chime.
private final class PlayerReleaser: NSObject, AVAudioPlayerDelegate, @unchecked Sendable {
    var onFinish: ((AVAudioPlayer) -> Void)?

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        onFinish?(player)
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        onFinish?(player)
    }
}
