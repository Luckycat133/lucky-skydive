import Accelerate
import AVFoundation
import Foundation
import os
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
    /// Window (seconds) after a real physical keystroke during which VAD onset is suppressed,
    /// so keyboard clicks picked up by the mic never start a fake voice utterance.
    public static let typingSuppressionWindowSeconds: TimeInterval = 0.28

    private let lock = NSLock()
    private var preset: BlossomTimingPreset = .standard
    private var customSpeechThreshold: Float?
    private var envelope: Float = 0
    private var vadLevel: Float = 0
    private var noiseFloor: Float = 0.004
    private var speaking: Bool = false
    private var assistantSpeaking: Bool = false
    private var assistantEchoCooldownUntil: Date = .distantPast
    private var lastKeystrokeUptime: TimeInterval = -.infinity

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

    /// Records a real (non-synthetic) physical keystroke. Safe to call from any thread.
    public func notifyPhysicalKeystroke(at uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        lock.withLock {
            lastKeystrokeUptime = uptime
        }
    }

    public func process(buffer: AVAudioPCMBuffer) -> MicrophoneReading {
        process(buffer: buffer, now: ProcessInfo.processInfo.systemUptime)
    }

    /// `now` is a `systemUptime` timestamp; exposed for deterministic tests.
    public func process(buffer: AVAudioPCMBuffer, now: TimeInterval) -> MicrophoneReading {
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

            // Typing only blocks a new onset; speech that is already in progress keeps its normal release.
            let isTypingSuppressed = (now - lastKeystrokeUptime) <= Self.typingSuppressionWindowSeconds

            if speaking {
                if vadLevel < effectiveIdleThreshold { speaking = false }
            } else {
                if !isTypingSuppressed && vadLevel > effectiveStartThreshold && rms >= minNearFieldRMS {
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
            lastKeystrokeUptime = -.infinity
        }
    }
}

/// Captures microphone audio via AVAudioEngine, computes speech envelopes, and emits PCM16 chunks
/// for bidirectional real-time voice models (OpenAI Realtime 24kHz / Gemini Live 16kHz) plus speaker playback.
public final class DesktopAudioEngine: @unchecked Sendable {
    public var onMeterReading: ((MicrophoneReading) -> Void)?
    /// Like `onMeterReading`, tagged with the capture generation that produced it (`0` for meter resets).
    /// Check it with `isCaptureCurrent(_:)` after hopping threads so a stopped/replaced capture's late
    /// readings are dropped.
    public var onCaptureMeterReading: ((MicrophoneReading, UInt64) -> Void)?
    public var onPCM16Chunk: ((Data, Int) -> Void)?
    /// Synchronized audio + VAD callback emitted directly from the capture tap so speech state
    /// and PCM chunks never reorder across async MainActor tasks.
    /// The last argument is the capture generation; check it with `isCaptureCurrent(_:)` after hopping threads.
    public var onPCM16ChunkWithVAD: ((Data, Int, Bool, UInt64) -> Void)?
    public var onRawBuffer: ((AVAudioPCMBuffer, AVAudioTime) -> Void)?
    public var onAudioError: ((Error) -> Void)?

    public let meter = MicrophoneMeter()

    private static let logger = Logger(subsystem: "com.skydive.clone", category: "DesktopAudioEngine")

    /// Replaced whenever a capture ends or fails to start (guarded by `engineLock`): a reused graph keeps the
    /// previous device's formats and can fail the next start with `-10868`, and an idle one can hold on to VPIO.
    private var engine = AVAudioEngine()
    private var playerNode = AVAudioPlayerNode()
    /// Set only while capturing through the fallback; `engine` is then output-only, so never touch its `inputNode`.
    private var captureSession: MicrophoneCaptureSession?
    /// After the output engine fails to start, playback chunks are dropped until this uptime (guarded by
    /// `engineLock`), so a broken output can't block the caller on every streamed chunk.
    private var playbackRetryUptime: TimeInterval = 0
    private static let playbackRetryInterval: TimeInterval = 2
    private let lock = NSLock()
    /// Serializes `AVAudioConverter` creation, teardown, and `convert(...)` across CoreAudio's tap thread
    /// and caller lifecycle (`start`/`stop`), preventing data races on converter internal state.
    private let converterLock = NSLock()
    /// Serializes `AVAudioEngine` / `AVAudioPlayerNode` lifecycle (`start`, `stop`, `enqueuePlaybackPCM16`,
    /// `interruptPlayback`) without ever being acquired on the CoreAudio capture tap thread.
    private let engineLock = NSLock()
    /// Serial queue for `startAsync` / `stopAsync`. Slow CoreAudio work (VPIO setup, Bluetooth HFP
    /// negotiation, `engine.start()`) runs here instead of on the caller's thread.
    private let lifecycleQueue = DispatchQueue(label: "com.skydive.audio.lifecycle", qos: .userInitiated)

    private var converter: AVAudioConverter?
    private var outputFormat: AVAudioFormat?
    private var playbackFormat: AVAudioFormat?
    private var cachedPlaybackFormat: AVAudioFormat?
    private var isCapturing = false
    private var isPlaybackEnabled = false
    private var isVoiceProcessingEnabled = false
    private var isMuted = false
    private var targetSampleRate: Double = 24_000
    /// Identifies one installed tap / capture. Only lifecycle changes bump it: the tap closure captures it by
    /// value, so bumping it without reinstalling the tap would silence capture for good.
    private var captureGeneration: UInt64 = 0
    /// Bumped on mute so an in-flight tap callback can't deliver audio captured before the mute took effect.
    private var muteEpoch: UInt64 = 0
    /// Bumped by every lifecycle request (`start`, `stop`, `startAsync`, `stopAsync`). A queued async request
    /// that is no longer the latest is skipped, so rapid on/off toggles never open the mic for a stale start.
    private var lifecycleRequestGeneration: UInt64 = 0

    public var isVoiceProcessingActive: Bool {
        lock.withLock { isVoiceProcessingEnabled }
    }

    public init() {}

    public func setMuted(_ muted: Bool) {
        let shouldReset = lock.withLock { () -> Bool in
            isMuted = muted
            if muted {
                muteEpoch &+= 1
                return true
            }
            return false
        }
        if shouldReset {
            meter.reset()
            onMeterReading?(MicrophoneReading())
            onCaptureMeterReading?(MicrophoneReading(), 0)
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
        let request = advanceLifecycleRequest()
        try startNow(
            targetSampleRate: targetSampleRate,
            enablePlayback: enablePlayback,
            enableVoiceProcessing: enableVoiceProcessing,
            request: request
        )
    }

    /// True while `generation` is the live capture (not muted, stopped, or superseded by a newer request).
    public func isCaptureCurrent(_ generation: UInt64) -> Bool {
        lock.withLock { isCapturing && !isMuted && captureGeneration == generation }
    }

    /// Registers a new lifecycle request. Also invalidates the current capture generation right away, so the
    /// tap stops delivering audio from a capture that is about to be stopped or replaced, even while the
    /// actual CoreAudio teardown is still queued. (`isCapturing` stays set so the teardown still runs.)
    @discardableResult
    private func advanceLifecycleRequest() -> UInt64 {
        lock.withLock {
            lifecycleRequestGeneration &+= 1
            captureGeneration &+= 1
            return lifecycleRequestGeneration
        }
    }

    private func isLifecycleRequestCurrent(_ request: UInt64) -> Bool {
        lock.withLock { lifecycleRequestGeneration == request }
    }

    private func startNow(
        targetSampleRate: Double,
        enablePlayback: Bool,
        enableVoiceProcessing: Bool,
        request: UInt64
    ) throws {
        stopNow()

        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            throw SkydiveError.permissionDenied("Allow microphone access to use voice.")
        }
        // Without a default input, AVAudioEngine fails later with an opaque `-10868`; say what's wrong instead.
        guard let device = AudioInputDevice.systemDefault() else {
            throw SkydiveError.apple("No microphone is available. Connect one or select it in macOS Sound settings.")
        }

        try engineLock.withLock {
            // A `stop()` / newer start may have landed since this request was checked; never open the mic for it.
            guard isLifecycleRequestCurrent(request) else { throw CancellationError() }
            playbackRetryUptime = 0
            var engineError: Error?
            // Some devices only reject VPIO, so try the plain engine before leaving AVAudioEngine.
            for voiceProcessing in enableVoiceProcessing ? [true, false] : [false] {
                do {
                    try startLocked(
                        targetSampleRate: targetSampleRate,
                        enablePlayback: enablePlayback,
                        enableVoiceProcessing: voiceProcessing,
                        request: request
                    )
                    return
                } catch {
                    releaseGraphLocked(usesInput: true)
                    if error is CancellationError { throw error }
                    Self.logger.error("AVAudioEngine capture failed (VPIO \(voiceProcessing)): \(error.localizedDescription, privacy: .public)")
                    engineError = error
                }
            }
            do {
                // The default input may have changed while the engine was failing.
                try startCaptureSessionLocked(
                    device: AudioInputDevice.systemDefault() ?? device,
                    targetSampleRate: targetSampleRate,
                    enablePlayback: enablePlayback,
                    request: request
                )
            } catch {
                releaseGraphLocked(usesInput: false)
                if error is CancellationError { throw error }
                Self.logger.error("AVCaptureSession capture failed: \(error.localizedDescription, privacy: .public)")
                throw engineError ?? error
            }
        }
    }

    /// Stops the graph, turns VPIO off, and installs a fresh one. Pass `usesInput: false` for an output-only graph
    /// so its `inputNode` is never created.
    private func releaseGraphLocked(usesInput: Bool) {
        if usesInput { engine.inputNode.removeTap(onBus: 0) }
        playerNode.stop()
        engine.stop()
        if usesInput, engine.inputNode.isVoiceProcessingEnabled {
            try? engine.inputNode.setVoiceProcessingEnabled(false)
        }
        engine = AVAudioEngine()
        playerNode = AVAudioPlayerNode()
    }

    /// Non-blocking `start(...)`: runs on a private serial queue so slow CoreAudio / VPIO / Bluetooth HFP
    /// startup never stalls the caller (e.g. `@MainActor`).
    ///
    /// The request is enqueued synchronously on the caller's isolation before the first suspension, so
    /// `startAsync` / `stopAsync` calls made from one actor always execute in call order. A later
    /// `stopAsync()` or `startAsync(...)` therefore always runs after (and supersedes) this one; if it is
    /// already superseded when its turn comes, it throws `CancellationError` without touching CoreAudio.
#if compiler(>=6.2)
    public nonisolated(nonsending) func startAsync(
        targetSampleRate: Double = 24_000,
        enablePlayback: Bool = true,
        enableVoiceProcessing: Bool = true
    ) async throws {
        let request = advanceLifecycleRequest()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            enqueueStartAsync(
                request: request,
                targetSampleRate: targetSampleRate,
                enablePlayback: enablePlayback,
                enableVoiceProcessing: enableVoiceProcessing,
                continuation: continuation
            )
        }
    }
#else
    public func startAsync(
        targetSampleRate: Double = 24_000,
        enablePlayback: Bool = true,
        enableVoiceProcessing: Bool = true,
        isolation: isolated (any Actor)? = #isolation
    ) async throws {
        let request = advanceLifecycleRequest()
        try await withCheckedThrowingContinuation(isolation: isolation) { (continuation: CheckedContinuation<Void, Error>) in
            enqueueStartAsync(
                request: request,
                targetSampleRate: targetSampleRate,
                enablePlayback: enablePlayback,
                enableVoiceProcessing: enableVoiceProcessing,
                continuation: continuation
            )
        }
    }
#endif

    private func enqueueStartAsync(
        request: UInt64,
        targetSampleRate: Double,
        enablePlayback: Bool,
        enableVoiceProcessing: Bool,
        continuation: CheckedContinuation<Void, Error>
    ) {
        lifecycleQueue.async { [self] in
            guard isLifecycleRequestCurrent(request) else {
                continuation.resume(throwing: CancellationError())
                return
            }
            do {
                try startNow(
                    targetSampleRate: targetSampleRate,
                    enablePlayback: enablePlayback,
                    enableVoiceProcessing: enableVoiceProcessing,
                    request: request
                )
                continuation.resume()
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }

    /// Non-blocking `stop()`, ordered after any previously requested `startAsync(...)`.
    /// Skipped if a newer lifecycle request supersedes it (that request stops the engine itself first).
    public func stopAsync() {
        let request = advanceLifecycleRequest()
        lifecycleQueue.async { [self] in
            guard isLifecycleRequestCurrent(request) else { return }
            stopNow()
        }
    }

    private func startLocked(
        targetSampleRate: Double,
        enablePlayback: Bool,
        enableVoiceProcessing: Bool,
        request: UInt64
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

        try configureFormatsLocked(inputFormat: hwFormat, targetSampleRate: targetSampleRate, enablePlayback: enablePlayback)
        // VPIO / Bluetooth setup above can take seconds, so this re-checks that the request is still current.
        let startGen = try beginCapture(request: request, targetSampleRate: targetSampleRate, voiceProcessing: vpioActive)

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
            abandonCapture()
            throw error
        }
    }

    /// `inputFormat` may be nil when unknown up front; `handleInputBuffer` then builds the converter lazily.
    private func configureFormatsLocked(
        inputFormat: AVAudioFormat?,
        targetSampleRate: Double,
        enablePlayback: Bool
    ) throws {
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
            self.converter = inputFormat.flatMap { Self.makeConverter(from: $0, to: targetFmt) }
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
    }

    /// Marks the capture live and returns its generation. Throws without doing so if `request` was superseded
    /// (checked atomically), so a stale start never opens the mic.
    private func beginCapture(request: UInt64, targetSampleRate: Double, voiceProcessing: Bool) throws -> UInt64 {
        try lock.withLock {
            guard self.lifecycleRequestGeneration == request else {
                self.isPlaybackEnabled = false
                throw CancellationError()
            }
            self.targetSampleRate = targetSampleRate
            self.captureGeneration &+= 1
            self.isCapturing = true
            self.isVoiceProcessingEnabled = voiceProcessing
            return self.captureGeneration
        }
    }

    private func abandonCapture() {
        lock.withLock {
            isCapturing = false
            isPlaybackEnabled = false
            isVoiceProcessingEnabled = false
            captureGeneration &+= 1
        }
    }

    /// Captures through `AVCaptureSession`; `engine` only plays audio.
    private func startCaptureSessionLocked(
        device: AudioInputDevice,
        targetSampleRate: Double,
        enablePlayback: Bool,
        request: UInt64
    ) throws {
        try configureFormatsLocked(inputFormat: nil, targetSampleRate: targetSampleRate, enablePlayback: enablePlayback)
        let startGen = try beginCapture(request: request, targetSampleRate: targetSampleRate, voiceProcessing: false)
        var session: MicrophoneCaptureSession?
        do {
            let newSession = try MicrophoneCaptureSession(device: device) { [weak self] buffer, time in
                self?.handleInputBuffer(buffer, time: time, generation: startGen)
            }
            session = newSession
            try newSession.start()
            if enablePlayback { startOutputLocked() }
            // Starting blocks; a stop or newer start may have landed meanwhile.
            guard isLifecycleRequestCurrent(request) else { throw CancellationError() }
            captureSession = newSession
        } catch {
            session?.stop()
            abandonCapture()
            throw error
        }
    }

    /// Starts the output-only engine here, off the main thread, rather than on the first playback chunk.
    /// Failure is not fatal: capture goes on and `enqueuePlaybackPCM16` retries later.
    private func startOutputLocked() {
        do {
            engine.prepare()
            try engine.start()
            playerNode.play()
        } catch {
            Self.logger.error("Playback engine failed to start: \(error.localizedDescription, privacy: .public)")
            playbackRetryUptime = ProcessInfo.processInfo.systemUptime + Self.playbackRetryInterval
        }
    }

    public func stop() {
        advanceLifecycleRequest()
        stopNow()
    }

    private func stopNow() {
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
            let usesInput = captureSession == nil
            captureSession?.stop()
            captureSession = nil
            releaseGraphLocked(usesInput: usesInput)
            converterLock.withLock {
                converter = nil
                outputFormat = nil
            }
            return true
        }
        guard shouldResetMeter else { return }
        meter.reset()
        onMeterReading?(MicrophoneReading())
        onCaptureMeterReading?(MicrophoneReading(), 0)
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
                guard ProcessInfo.processInfo.systemUptime >= playbackRetryUptime else { return }
                do {
                    try engine.start()
                } catch {
                    playbackRetryUptime = ProcessInfo.processInfo.systemUptime + Self.playbackRetryInterval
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
    /// Test hook: the live tap's capture generation.
    var captureGenerationForTesting: UInt64 {
        lock.withLock { captureGeneration }
    }

    public var isAudioEngineRunning: Bool {
        engineLock.withLock { engine.isRunning }
    }

    private func handleInputBuffer(_ buffer: AVAudioPCMBuffer, time: AVAudioTime, generation: UInt64) {
        let state = lock.withLock { () -> (active: Bool, muted: Bool, rate: Int, epoch: UInt64) in
            let active = isCapturing && captureGeneration == generation
            return (active, isMuted, Int(targetSampleRate), muteEpoch)
        }
        guard state.active else { return }

        onRawBuffer?(buffer, time)

        if state.muted {
            return
        }

        let reading = meter.process(buffer: buffer)
        // Re-check generation so an in-flight tap callback cannot overwrite reset meter state after mute/stop.
        let stillActive = lock.withLock {
            isCapturing && !isMuted && captureGeneration == generation && muteEpoch == state.epoch
        }
        guard stillActive else { return }
        onMeterReading?(reading)
        onCaptureMeterReading?(reading, generation)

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
        let stillValid = lock.withLock {
            isCapturing && !isMuted && captureGeneration == generation && muteEpoch == state.epoch
        }
        guard stillValid else { return }
        onPCM16Chunk?(chunk, state.rate)
        onPCM16ChunkWithVAD?(chunk, state.rate, reading.isSpeaking, generation)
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
