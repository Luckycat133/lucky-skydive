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
    public var speakingThreshold: Float { 0.075 }
    public var idleThreshold: Float { 0.042 }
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
    private var customSpeechThreshold: Float?
    private var envelope: Float = 0
    private var vadLevel: Float = 0
    private var noiseFloor: Float = 0.004
    private var speaking: Bool = false
    private var assistantSpeaking: Bool = false
    private var assistantEchoCooldownUntil: Date = .distantPast

    public init(preset: BlossomTimingPreset = .standard) {
        self.preset = preset
    }

    public func updatePreset(_ preset: BlossomTimingPreset) {
        lock.withLock {
            self.preset = preset
        }
    }

    public func setSpeechThreshold(_ threshold: Float?) {
        lock.withLock {
            guard let threshold else {
                self.customSpeechThreshold = nil
                return
            }
            self.customSpeechThreshold = LocalVoiceASRSettings.clampVadSpeechThreshold(threshold)
        }
    }

    public static func effectiveSpeakingThreshold(baseThreshold: Float, assistantSpeaking: Bool) -> Float {
        assistantSpeaking ? min(0.85, baseThreshold * 2.4) : baseThreshold
    }

    public static func effectiveIdleThreshold(startThreshold: Float) -> Float {
        min(0.45, max(0.012, startThreshold * 0.55))
    }

    /// Raises the barge-in speech threshold while local TTS is playing (plus a brief post-TTS reverb cooldown)
    /// so speaker output does not self-trigger fake voice utterances, while real human speech still interrupts immediately.
    public func setAssistantSpeaking(_ speaking: Bool) {
        lock.withLock {
            let wasSpeaking = self.assistantSpeaking
            self.assistantSpeaking = speaking
            if speaking {
                self.speaking = false
                self.vadLevel = 0
                self.assistantEchoCooldownUntil = .distantFuture
            } else if wasSpeaking {
                self.speaking = false
                self.vadLevel = 0
                self.assistantEchoCooldownUntil = Date().addingTimeInterval(0.35)
            }
        }
    }

    public func process(buffer: AVAudioPCMBuffer) -> MicrophoneReading {
        guard let channelData = buffer.floatChannelData?[0], buffer.frameLength > 0 else {
            return MicrophoneReading()
        }
        var rms: Float = 0
        vDSP_rmsqv(channelData, 1, &rms, vDSP_Length(buffer.frameLength))

        return lock.withLock {
            // Adaptive noise floor tracking (tracks steady room ambience without rising during user speech)
            if rms < noiseFloor {
                noiseFloor = noiseFloor * 0.90 + rms * 0.10
            } else if !speaking {
                noiseFloor = noiseFloor * 0.992 + rms * 0.008
            }

            let aboveFloor = max(0, rms - noiseFloor * 1.15)
            let normalized = min(1.0, powf(aboveFloor * 9.5, 0.72))

            // Smooth visual envelope for Blossom orb animation
            if normalized > envelope {
                envelope += (normalized - envelope) * preset.meterAttack
            } else {
                envelope += (normalized - envelope) * preset.meterRelease
            }

            // Dedicated fast speech-energy follower for snappy VAD release (~100-140ms instead of >1s visual tail)
            let vadAttack: Float = 0.68
            let vadRelease: Float = 0.48
            if normalized > vadLevel {
                vadLevel += (normalized - vadLevel) * vadAttack
            } else {
                vadLevel += (normalized - vadLevel) * vadRelease
            }

            let echoGuardActive = assistantSpeaking || Date() < assistantEchoCooldownUntil
            let baseStartThreshold = customSpeechThreshold ?? preset.speakingThreshold
            let effectiveStartThreshold = Self.effectiveSpeakingThreshold(
                baseThreshold: baseStartThreshold,
                assistantSpeaking: echoGuardActive
            )
            let effectiveIdleThreshold = Self.effectiveIdleThreshold(startThreshold: effectiveStartThreshold)
            // Near-field SNR gate tuned for Apple VPIO desk mics (e.g. Studio Display / AirPods):
            // blocks steady room ambience (~0.0014 RMS) and faint distant voices (<0.0035 RMS),
            // while reliably picking up normal conversational speech at 60–80cm desk distance.
            let minNearFieldRMS = max(noiseFloor * 2.0, 0.0035)

            if speaking {
                if vadLevel < effectiveIdleThreshold { speaking = false }
            } else {
                if vadLevel > effectiveStartThreshold && rms >= minNearFieldRMS {
                    speaking = true
                }
            }

            return MicrophoneReading(level: envelope, isSpeaking: speaking, noiseFloor: noiseFloor)
        }
    }

    public func reset() {
        lock.withLock {
            envelope = 0
            vadLevel = 0
            speaking = false
            assistantEchoCooldownUntil = .distantPast
        }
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
    public var onAudioError: ((Error) -> Void)?

    public let meter = MicrophoneMeter()

    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let lock = NSLock()
    /// Serializes `AVAudioConverter` creation, teardown, and `convert(...)` across CoreAudio's tap thread
    /// and caller lifecycle (`start`/`stop`), preventing data races on converter internal state.
    private let converterLock = NSLock()
    /// Serializes `AVAudioEngine` / `AVAudioPlayerNode` lifecycle (`start`, `stop`, `enqueuePlaybackPCM16`,
    /// `interruptPlayback`) without ever being acquired on the CoreAudio capture tap thread.
    private let engineLock = NSLock()

    private var converter: AVAudioConverter?
    private var outputFormat: AVAudioFormat?
    private var playbackFormat: AVAudioFormat?
    private var cachedPlaybackFormat: AVAudioFormat?
    private var isCapturing = false
    private var isPlaybackEnabled = false
    private var isVoiceProcessingEnabled = false
    private var isMuted = false
    private var targetSampleRate: Double = 24_000
    private var captureGeneration: UInt64 = 0

    public var isVoiceProcessingActive: Bool {
        lock.withLock { isVoiceProcessingEnabled }
    }

    public init() {}

    public func setMuted(_ muted: Bool) {
        let shouldReset = lock.withLock { () -> Bool in
            isMuted = muted
            if muted {
                captureGeneration &+= 1
                return true
            }
            return false
        }
        if shouldReset {
            meter.reset()
            onMeterReading?(MicrophoneReading())
        }
    }

    public var muted: Bool {
        lock.withLock { isMuted }
    }

    public func start(
        targetSampleRate: Double = 24_000,
        enablePlayback: Bool = true,
        enableVoiceProcessing: Bool = true
    ) throws {
        stop()

        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            throw SkydiveError.permissionDenied("Allow microphone access to use voice.")
        }

        try engineLock.withLock {
            do {
                try startLocked(
                    targetSampleRate: targetSampleRate,
                    enablePlayback: enablePlayback,
                    enableVoiceProcessing: enableVoiceProcessing
                )
            } catch where enableVoiceProcessing {
                // Fallback gracefully if a specific virtual/Bluetooth audio device rejects VPIO.
                engine.inputNode.removeTap(onBus: 0)
                playerNode.stop()
                engine.stop()
                try? engine.inputNode.setVoiceProcessingEnabled(false)
                try startLocked(
                    targetSampleRate: targetSampleRate,
                    enablePlayback: enablePlayback,
                    enableVoiceProcessing: false
                )
            }
        }
    }

    private func startLocked(
        targetSampleRate: Double,
        enablePlayback: Bool,
        enableVoiceProcessing: Bool
    ) throws {
        let inputNode = engine.inputNode
        var vpioActive = false
        if enableVoiceProcessing {
            do {
                try inputNode.setVoiceProcessingEnabled(true)
                if #available(macOS 14.0, *) {
                    inputNode.voiceProcessingOtherAudioDuckingConfiguration = AVAudioVoiceProcessingOtherAudioDuckingConfiguration(
                        enableAdvancedDucking: false,
                        duckingLevel: .min
                    )
                }
                vpioActive = inputNode.isVoiceProcessingEnabled
            } catch {
                try? inputNode.setVoiceProcessingEnabled(false)
                vpioActive = false
            }
        } else {
            try? inputNode.setVoiceProcessingEnabled(false)
        }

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

        converterLock.withLock {
            self.outputFormat = targetFmt
            self.converter = Self.makeConverter(from: hwFormat, to: targetFmt)
        }

        if enablePlayback {
            guard let playFmt = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: targetSampleRate,
                channels: 1,
                interleaved: false
            ) else {
                throw SkydiveError.apple("Cannot initialize playback audio format.")
            }
            lock.withLock {
                self.playbackFormat = playFmt
                self.cachedPlaybackFormat = playFmt
                self.isPlaybackEnabled = true
            }
            if !engine.attachedNodes.contains(playerNode) {
                engine.attach(playerNode)
            }
            engine.disconnectNodeOutput(playerNode)
            engine.connect(playerNode, to: engine.mainMixerNode, format: playFmt)
        } else {
            lock.withLock {
                self.isPlaybackEnabled = false
            }
            if engine.attachedNodes.contains(playerNode) {
                playerNode.stop()
                engine.disconnectNodeOutput(playerNode)
                engine.detach(playerNode)
            }
        }

        let startGen = lock.withLock { () -> UInt64 in
            self.targetSampleRate = targetSampleRate
            self.captureGeneration &+= 1
            self.isCapturing = true
            self.isVoiceProcessingEnabled = vpioActive
            return self.captureGeneration
        }

        inputNode.removeTap(onBus: 0)
        // Pass `format: nil` so Bluetooth HFP (e.g. AirPods 24kHz) and USB mics (48kHz)
        // always deliver their live native format without sample-rate mismatch stalls.
        // 1024 frames (~21ms @ 48kHz) halves tap scheduling latency for snappy VAD & barge-in.
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, time in
            self?.handleInputBuffer(buffer, time: time, generation: startGen)
        }

        do {
            engine.prepare()
            try engine.start()
            if enablePlayback, !playerNode.isPlaying {
                playerNode.play()
            }
        } catch {
            inputNode.removeTap(onBus: 0)
            lock.withLock {
                isCapturing = false
                isPlaybackEnabled = false
                isVoiceProcessingEnabled = false
                captureGeneration &+= 1
            }
            throw error
        }
    }

    public func stop() {
        let shouldResetMeter = engineLock.withLock { () -> Bool in
            let wasCapturing = lock.withLock { () -> Bool in
                let prev = isCapturing
                isCapturing = false
                isPlaybackEnabled = false
                isVoiceProcessingEnabled = false
                captureGeneration &+= 1
                return prev
            }
            guard wasCapturing else { return false }
            engine.inputNode.removeTap(onBus: 0)
            playerNode.stop()
            engine.stop()
            converterLock.withLock {
                converter = nil
                outputFormat = nil
            }
            return true
        }
        guard shouldResetMeter else { return }
        meter.reset()
        onMeterReading?(MicrophoneReading())
    }

    /// Plays incoming model PCM16 mono audio (e.g. from OpenAI Realtime / Gemini Live).
    /// Serialized under `engineLock` and ignored if capture/playback has been stopped so late
    /// network audio frames never resurrect a stopped `AVAudioEngine`.
    public func enqueuePlaybackPCM16(_ data: Data, sampleRate: Double = 24_000) {
        let sampleCount = data.count / MemoryLayout<Int16>.size
        guard sampleCount > 0 else { return }

        var startFailure: Error?
        engineLock.withLock {
            let canPlay = lock.withLock { isCapturing && isPlaybackEnabled }
            guard canPlay else { return }

            let fmt: AVAudioFormat? = lock.withLock {
                if let cached = cachedPlaybackFormat, cached.sampleRate == sampleRate {
                    return cached
                }
                let created = AVAudioFormat(
                    commonFormat: .pcmFormatFloat32,
                    sampleRate: sampleRate,
                    channels: 1,
                    interleaved: false
                )
                cachedPlaybackFormat = created
                return created
            }

            guard let fmt,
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
                do {
                    try engine.start()
                } catch {
                    startFailure = error
                    return
                }
            }
            if !playerNode.isPlaying {
                playerNode.play()
            }
            playerNode.scheduleBuffer(buffer)
        }
        if let startFailure {
            onAudioError?(startFailure)
        }
    }

    public func interruptPlayback() {
        engineLock.withLock {
            let canPlay = lock.withLock { isCapturing && isPlaybackEnabled }
            playerNode.stop()
            if canPlay && engine.isRunning {
                playerNode.play()
            }
        }
    }

    /// Exposed for lifecycle verification tests without touching private CoreAudio internals.
    public var isAudioEngineRunning: Bool {
        engineLock.withLock { engine.isRunning }
    }

    private func handleInputBuffer(_ buffer: AVAudioPCMBuffer, time: AVAudioTime, generation: UInt64) {
        let state = lock.withLock { () -> (active: Bool, muted: Bool, rate: Int) in
            let active = isCapturing && captureGeneration == generation
            return (active, isMuted, Int(targetSampleRate))
        }
        guard state.active else { return }

        onRawBuffer?(buffer, time)

        if state.muted {
            return
        }

        let reading = meter.process(buffer: buffer)
        // Re-check generation so an in-flight tap callback cannot overwrite reset meter state after mute/stop.
        let stillActive = lock.withLock { isCapturing && !isMuted && captureGeneration == generation }
        guard stillActive else { return }
        onMeterReading?(reading)

        let chunk: Data? = converterLock.withLock {
            guard let outFmt = outputFormat else { return nil }
            if converter == nil ||
                converter?.inputFormat.sampleRate != buffer.format.sampleRate ||
                converter?.inputFormat.channelCount != buffer.format.channelCount ||
                converter?.inputFormat.commonFormat != buffer.format.commonFormat {
                converter = Self.makeConverter(from: buffer.format, to: outFmt)
            }
            guard let converter else { return nil }
            return Self.convertToPCM16(buffer: buffer, using: converter, outputFormat: outFmt)
        }

        guard let chunk else { return }
        let stillValid = lock.withLock { isCapturing && !isMuted && captureGeneration == generation }
        guard stillValid else { return }
        onPCM16Chunk?(chunk, state.rate)
        onPCM16ChunkWithVAD?(chunk, state.rate, reading.isSpeaking)
    }

    /// Creates an `AVAudioConverter` with explicit mono channel mapping `[0]` whenever the input
    /// is multi-channel (e.g. macOS Voice Processing I/O on Studio Display exposes 10 channels where
    /// default channel mixing silently outputs all-zero PCM16 without an explicit channelMap).
    public static func makeConverter(from inputFormat: AVAudioFormat, to outputFormat: AVAudioFormat) -> AVAudioConverter? {
        guard let converter = AVAudioConverter(from: inputFormat, to: outputFormat) else {
            return nil
        }
        if inputFormat.channelCount > 1 && outputFormat.channelCount == 1 {
            converter.channelMap = [0]
        }
        return converter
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
        if buffer.format.channelCount > 1 && outFmt.channelCount == 1 && converter.channelMap != [0] {
            converter.channelMap = [0]
        }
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
