import Accelerate
import AVFoundation
import Foundation
import SkydiveSupport

public enum BlossomTimingPreset: String, Codable, CaseIterable, Sendable, Identifiable {
    case standard
    case fasterRelease
    case fasterReleaseAndFade

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .standard: return "Standard"
        case .fasterRelease: return "Faster Release"
        case .fasterReleaseAndFade: return "Faster Release & Fade"
        }
    }

    public var meterAttack: Float { 0.42 }
    public var meterRelease: Float {
        switch self {
        case .standard: return 0.14
        case .fasterRelease: return 0.28
        case .fasterReleaseAndFade: return 0.34
        }
    }
    public var speakingThreshold: Float { 0.045 }
    public var idleThreshold: Float { 0.018 }
}

public struct MicrophoneReading: Sendable {
    public let level: Float
    public let isSpeaking: Bool
    public let noiseFloor: Float

    public init(level: Float = 0, isSpeaking: Bool = false, noiseFloor: Float = 0.01) {
        self.level = level
        self.isSpeaking = isSpeaking
        self.noiseFloor = noiseFloor
    }
}

/// Real-time speech envelope follower driving Skydive's Blossom Metal shader & voice activity detection.
public final class MicrophoneMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var preset: BlossomTimingPreset = .standard
    private var envelope: Float = 0
    private var noiseFloor: Float = 0.004
    private var speaking: Bool = false

    public init(preset: BlossomTimingPreset = .standard) {
        self.preset = preset
    }

    public func updatePreset(_ preset: BlossomTimingPreset) {
        lock.lock()
        self.preset = preset
        lock.unlock()
    }

    public func process(buffer: AVAudioPCMBuffer) -> MicrophoneReading {
        guard let channelData = buffer.floatChannelData?[0], buffer.frameLength > 0 else {
            return MicrophoneReading()
        }
        var rms: Float = 0
        vDSP_rmsqv(channelData, 1, &rms, vDSP_Length(buffer.frameLength))

        lock.lock()
        defer { lock.unlock() }

        // Adaptive noise floor tracking
        if rms < noiseFloor {
            noiseFloor = noiseFloor * 0.92 + rms * 0.08
        } else if !speaking {
            noiseFloor = noiseFloor * 0.995 + rms * 0.005
        }

        let aboveFloor = max(0, rms - noiseFloor * 1.15)
        let normalized = min(1.0, powf(aboveFloor * 9.5, 0.72))

        if normalized > envelope {
            envelope += (normalized - envelope) * preset.meterAttack
        } else {
            envelope += (normalized - envelope) * preset.meterRelease
        }

        if speaking {
            if envelope < preset.idleThreshold { speaking = false }
        } else {
            if envelope > preset.speakingThreshold { speaking = true }
        }

        return MicrophoneReading(level: envelope, isSpeaking: speaking, noiseFloor: noiseFloor)
    }

    public func reset() {
        lock.lock()
        envelope = 0
        speaking = false
        lock.unlock()
    }
}

/// Captures microphone audio via AVAudioEngine, computes speech envelopes, and emits PCM16 chunks
/// for bidirectional real-time voice models (OpenAI Realtime 24kHz / Gemini Live 16kHz) plus speaker playback.
public final class DesktopAudioEngine: @unchecked Sendable {
    public var onMeterReading: ((MicrophoneReading) -> Void)?
    public var onPCM16Chunk: ((Data, Int) -> Void)?
    /// Synchronized audio + VAD callback emitted directly from the capture tap so speech state
    /// and PCM chunks never reorder across async MainActor tasks.
    public var onPCM16ChunkWithVAD: ((Data, Int, Bool) -> Void)?
    public var onRawBuffer: ((AVAudioPCMBuffer, AVAudioTime) -> Void)?

    public let meter = MicrophoneMeter()

    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let lock = NSLock()

    private var converter: AVAudioConverter?
    private var outputFormat: AVAudioFormat?
    private var playbackFormat: AVAudioFormat?
    private var isCapturing = false
    private var isMuted = false
    private var targetSampleRate: Double = 24_000

    public init() {}

    public func setMuted(_ muted: Bool) {
        lock.lock()
        isMuted = muted
        lock.unlock()
        if muted {
            meter.reset()
            onMeterReading?(MicrophoneReading())
        }
    }

    public var muted: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isMuted
    }

    public func start(targetSampleRate: Double = 24_000, enablePlayback: Bool = true) throws {
        stop()

        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            throw SkydiveError.permissionDenied("Allow microphone access to use voice.")
        }

        self.targetSampleRate = targetSampleRate
        let inputNode = engine.inputNode
        let hwFormat = inputNode.outputFormat(forBus: 0)
        guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else {
            throw SkydiveError.apple("No active microphone input device is available.")
        }

        guard let targetFmt = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: targetSampleRate,
            channels: 1,
            interleaved: true
        ) else {
            throw SkydiveError.apple("Cannot initialize target PCM16 audio format.")
        }

        self.outputFormat = targetFmt
        self.converter = AVAudioConverter(from: hwFormat, to: targetFmt)

        if enablePlayback {
            guard let playFmt = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: targetSampleRate,
                channels: 1,
                interleaved: false
            ) else {
                throw SkydiveError.apple("Cannot initialize playback audio format.")
            }
            self.playbackFormat = playFmt
            if !engine.attachedNodes.contains(playerNode) {
                engine.attach(playerNode)
            }
            engine.disconnectNodeOutput(playerNode)
            engine.connect(playerNode, to: engine.mainMixerNode, format: playFmt)
        } else if engine.attachedNodes.contains(playerNode) {
            playerNode.stop()
            engine.disconnectNodeOutput(playerNode)
            engine.detach(playerNode)
        }

        inputNode.removeTap(onBus: 0)
        // Pass `format: nil` so Bluetooth HFP (e.g. AirPods 24kHz) and USB mics (48kHz)
        // always deliver their live native format without sample-rate mismatch stalls.
        inputNode.installTap(onBus: 0, bufferSize: 2048, format: nil) { [weak self] buffer, time in
            self?.handleInputBuffer(buffer, time: time)
        }

        engine.prepare()
        try engine.start()
        if enablePlayback, !playerNode.isPlaying {
            playerNode.play()
        }

        lock.lock()
        isCapturing = true
        lock.unlock()
    }

    public func stop() {
        lock.lock()
        let wasCapturing = isCapturing
        isCapturing = false
        lock.unlock()

        guard wasCapturing else { return }
        engine.inputNode.removeTap(onBus: 0)
        playerNode.stop()
        engine.stop()
        meter.reset()
        onMeterReading?(MicrophoneReading())
    }

    /// Plays incoming model PCM16 mono audio (e.g. from OpenAI Realtime / Gemini Live).
    public func enqueuePlaybackPCM16(_ data: Data, sampleRate: Double = 24_000) {
        let sampleCount = data.count / MemoryLayout<Int16>.size
        guard sampleCount > 0 else { return }

        guard let fmt = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: false
        ),
        let buffer = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(sampleCount)),
        let dst = buffer.floatChannelData?[0] else { return }

        buffer.frameLength = AVAudioFrameCount(sampleCount)
        data.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            for i in 0..<sampleCount {
                dst[i] = Float(samples[i]) / Float(Int16.max)
            }
        }

        if !engine.isRunning {
            try? engine.start()
        }
        if !playerNode.isPlaying {
            playerNode.play()
        }
        playerNode.scheduleBuffer(buffer)
    }

    public func interruptPlayback() {
        playerNode.stop()
        if engine.isRunning {
            playerNode.play()
        }
    }

    private func handleInputBuffer(_ buffer: AVAudioPCMBuffer, time: AVAudioTime) {
        lock.lock()
        let mutedNow = isMuted
        let rate = Int(targetSampleRate)
        lock.unlock()

        onRawBuffer?(buffer, time)

        if mutedNow {
            return
        }

        let reading = meter.process(buffer: buffer)
        onMeterReading?(reading)

        guard let outFmt = outputFormat else { return }
        if converter == nil ||
            converter?.inputFormat.sampleRate != buffer.format.sampleRate ||
            converter?.inputFormat.channelCount != buffer.format.channelCount ||
            converter?.inputFormat.commonFormat != buffer.format.commonFormat {
            converter = AVAudioConverter(from: buffer.format, to: outFmt)
        }
        guard let converter,
              let chunk = Self.convertToPCM16(buffer: buffer, using: converter, outputFormat: outFmt) else {
            return
        }
        onPCM16Chunk?(chunk, rate)
        onPCM16ChunkWithVAD?(chunk, rate, reading.isSpeaking)
    }

    /// Converts an incoming hardware PCM buffer into mono interleaved Int16 PCM bytes.
    /// Accepts `.inputRanDry` alongside `.haveData` / `.endOfStream`, because Apple's
    /// resampling `AVAudioConverter` (e.g. 24kHz AirPods or 48kHz USB → 16kHz) returns
    /// `.inputRanDry` whenever a single tap buffer produces valid resampled frames without
    /// filling the entire rounded-up capacity.
    public static func convertToPCM16(
        buffer: AVAudioPCMBuffer,
        using converter: AVAudioConverter,
        outputFormat outFmt: AVAudioFormat
    ) -> Data? {
        guard buffer.frameLength > 0, buffer.format.sampleRate > 0 else { return nil }
        let ratio = outFmt.sampleRate / buffer.format.sampleRate
        let outFrames = AVAudioFrameCount(max(1, Int((Double(buffer.frameLength) * ratio).rounded(.up)) + 16))
        guard let converted = AVAudioPCMBuffer(pcmFormat: outFmt, frameCapacity: outFrames) else { return nil }

        var consumed = false
        var error: NSError?
        let status = converter.convert(to: converted, error: &error) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return buffer
        }

        guard status != .error, error == nil, converted.frameLength > 0,
              let int16Ptr = converted.int16ChannelData?[0] else {
            return nil
        }
        let byteCount = Int(converted.frameLength) * MemoryLayout<Int16>.size
        return Data(bytes: int16Ptr, count: byteCount)
    }
}
