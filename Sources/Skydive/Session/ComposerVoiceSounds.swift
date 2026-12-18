import AVFoundation
import Foundation

/// Procedural audio feedback chimes mirroring `Skydive.ComposerVoiceSounds` (`start.caf` / `end.caf`).
@MainActor
public final class ComposerVoiceSounds {
    public enum Chime {
        case voiceStart
        case voiceEnd
        case stop
        case confirm
    }

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var format: AVAudioFormat?

    public init() {
        let fmt = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)
        self.format = fmt
        if let fmt {
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: fmt)
        }
    }

    public func play(_ chime: Chime) {
        guard let fmt = format else { return }
        let notes: [(freq: Double, duration: Double)]
        switch chime {
        case .voiceStart:
            notes = [(523.25, 0.08), (659.25, 0.11)] // C5 -> E5 gentle lift
        case .voiceEnd:
            notes = [(587.33, 0.08), (440.0, 0.12)] // D5 -> A4 soft settle
        case .stop:
            notes = [(392.0, 0.07), (329.63, 0.11)] // G4 -> E4 stop tone
        case .confirm:
            notes = [(659.25, 0.07), (783.99, 0.09)] // E5 -> G5 crisp confirm
        }

        let sampleRate = fmt.sampleRate
        let totalSamples = notes.reduce(0) { $0 + Int($1.duration * sampleRate) }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(totalSamples)),
              let samples = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = AVAudioFrameCount(totalSamples)

        var offset = 0
        for note in notes {
            let count = Int(note.duration * sampleRate)
            for i in 0..<count {
                let t = Double(i) / sampleRate
                let progress = Double(i) / Double(max(1, count))
                let env = sin(progress * .pi)
                let val = sin(2.0 * .pi * note.freq * t) * env * 0.16
                samples[offset + i] = Float(val)
            }
            offset += count
        }

        if !engine.isRunning {
            try? engine.start()
        }
        if !player.isPlaying {
            player.play()
        }
        player.scheduleBuffer(buffer)
    }
}
