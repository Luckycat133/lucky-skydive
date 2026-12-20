import AVFoundation
import DesktopCapture
import Foundation

/// Procedural audio feedback chimes mirroring `Skydive.ComposerVoiceSounds` (`start.caf` / `end.caf`).
///
/// Plays pre-synthesized 48kHz mono WAV chimes via `AVAudioPlayer` on a dedicated serial background
/// queue so UI feedback sounds **never** block `@MainActor` and never trigger `AVAudioEngine`
/// `-10874` (`kAudioUnitErr_TooManyFramesToProcess`) 5-second Bluetooth HFP stalls when AirPods switch
/// between 48kHz A2DP and 24kHz HFP.
public final class ComposerVoiceSounds: @unchecked Sendable {
    public enum Chime: Sendable {
        case voiceStart
        case voiceEnd
        case stop
        case confirm
    }

    private let playbackQueue = DispatchQueue(label: "com.skydive.composer.sounds", qos: .userInitiated)
    private let chimeWAVs: [Chime: Data]
    private var activePlayer: AVAudioPlayer?
    private var cleanupWorkItem: DispatchWorkItem?

    public init() {
        self.chimeWAVs = [
            .voiceStart: Self.synthesizeWAV(notes: [(523.25, 0.08), (659.25, 0.11)]), // C5 -> E5 gentle lift
            .voiceEnd: Self.synthesizeWAV(notes: [(587.33, 0.08), (440.0, 0.12)]),    // D5 -> A4 soft settle
            .stop: Self.synthesizeWAV(notes: [(392.0, 0.07), (329.63, 0.11)]),        // G4 -> E4 stop tone
            .confirm: Self.synthesizeWAV(notes: [(659.25, 0.07), (783.99, 0.09)]),    // E5 -> G5 crisp confirm
        ]
    }

    deinit {
        cleanupWorkItem?.cancel()
        activePlayer?.stop()
    }

    /// Plays `chime` asynchronously on the dedicated audio feedback queue without ever blocking the caller.
    public func play(_ chime: Chime) {
        guard let wavData = chimeWAVs[chime] else { return }
        playbackQueue.async { [weak self] in
            guard let self else { return }
            self.cleanupWorkItem?.cancel()
            self.cleanupWorkItem = nil
            self.activePlayer?.stop()
            self.activePlayer = nil

            do {
                let player = try AVAudioPlayer(data: wavData, fileTypeHint: AVFileType.wav.rawValue)
                player.volume = 0.85
                player.prepareToPlay()
                if player.play() {
                    self.activePlayer = player
                    let releaseDelay = max(0.35, player.duration + 0.18)
                    let work = DispatchWorkItem { [weak self, weak player] in
                        guard let self, let player, self.activePlayer === player else { return }
                        player.stop()
                        self.activePlayer = nil
                        self.cleanupWorkItem = nil
                    }
                    self.cleanupWorkItem = work
                    self.playbackQueue.asyncAfter(deadline: .now() + releaseDelay, execute: work)
                }
            } catch {
                self.activePlayer = nil
            }
        }
    }

    private static func synthesizeWAV(notes: [(freq: Double, duration: Double)], sampleRate: Int = 48_000) -> Data {
        let totalSamples = notes.reduce(0) { $0 + Int($1.duration * Double(sampleRate)) }
        var pcm = Data(capacity: totalSamples * MemoryLayout<Int16>.size)
        for note in notes {
            let count = max(1, Int(note.duration * Double(sampleRate)))
            for i in 0..<count {
                let t = Double(i) / Double(sampleRate)
                let progress = Double(i) / Double(count)
                let env = sin(progress * .pi)
                let val = sin(2.0 * .pi * note.freq * t) * env * 0.16
                var sample = Int16(max(-1.0, min(1.0, val)) * Double(Int16.max)).littleEndian
                withUnsafeBytes(of: &sample) { pcm.append(contentsOf: $0) }
            }
        }
        return WAVAudioEncoder.encodePCM16Mono(pcm, sampleRate: sampleRate)
    }
}
