import Accelerate
import AVFoundation
import CoreAudio
import CoreMedia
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
        case .standard: return 0.30
        case .fasterRelease: return 0.42
        case .fasterReleaseAndFade: return 0.50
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
///
/// Time-normalized across varying capture buffer sizes (e.g. 20ms `AVCaptureAudioDataOutput` buffers
/// vs 42–64ms `AVAudioEngine` taps), with anti-stuck ambient noise floor tracking, short-transient
/// onset confirmation, and physical keyboard typing suppression.
public final class MicrophoneMeter: @unchecked Sendable {
    /// Acoustic suppression window (seconds) after a physical keystroke to reject keyboard clacks.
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
    private var onsetSpeechMs: Double = 0
    private var lowEnergyWhileSpeakingMs: Double = 0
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
                self.onsetSpeechMs = 0
                self.lowEnergyWhileSpeakingMs = 0
                self.assistantEchoCooldownUntil = .distantFuture
            } else if wasSpeaking {
                self.speaking = false
                self.vadLevel = 0
                self.onsetSpeechMs = 0
                self.lowEnergyWhileSpeakingMs = 0
                self.assistantEchoCooldownUntil = Date().addingTimeInterval(0.35)
            }
        }
    }

    /// Records a real physical keystroke timestamp so short keyboard click transients cannot
    /// falsely trigger VAD or prolong an already-finished spoken utterance.
    public func notifyPhysicalKeystroke(at uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        lock.withLock {
            self.lastKeystrokeUptime = uptime
        }
    }

    public func process(buffer: AVAudioPCMBuffer) -> MicrophoneReading {
        process(buffer: buffer, now: ProcessInfo.processInfo.systemUptime)
    }

    public func process(buffer: AVAudioPCMBuffer, now: TimeInterval) -> MicrophoneReading {
        guard let channelData = buffer.floatChannelData?[0], buffer.frameLength > 0 else {
            return MicrophoneReading()
        }
        var rms: Float = 0
        vDSP_rmsqv(channelData, 1, &rms, vDSP_Length(buffer.frameLength))

        let sampleRate = buffer.format.sampleRate
        let dt: Double = (sampleRate > 0)
            ? min(0.25, max(0.005, Double(buffer.frameLength) / sampleRate))
            : 0.02
        let dtMs = dt * 1000.0
        let dtRatio = dt / 0.0213 // reference 1024 frames @ 48kHz

        return lock.withLock {
            let isTypingSuppressed = (now - lastKeystrokeUptime) <= Self.typingSuppressionWindowSeconds

            // Time-normalized adaptive noise floor tracking.
            // Floor is clamped >= 0.0014 so brief AirPods startup silence cannot pin noiseFloor to 0
            // and trap `speaking == true` against normal ambient room/Bluetooth hiss, while matching
            // Apple VPIO Studio Display room ambience (~0.0014 RMS).
            let minFloor: Float = 0.0014
            let maxFloor: Float = 0.035
            if rms < noiseFloor {
                if !isTypingSuppressed {
                    let alphaDown = Float(1.0 - exp(-dt / 0.45))
                    noiseFloor = max(minFloor, noiseFloor + (rms - noiseFloor) * alphaDown)
                }
            } else if !speaking {
                let alphaUp = Float(1.0 - exp(-dt / 1.80))
                noiseFloor = min(maxFloor, noiseFloor + (rms - noiseFloor) * alphaUp)
            } else if rms < max(0.016, noiseFloor * 2.8) {
                // Anti-stuck safeguard: if ambient noise rose slightly after speech began, allow
                // slow upward drift so steady hiss can never lock `speaking == true` for 30s.
                let alphaSlow = Float(1.0 - exp(-dt / 2.20))
                noiseFloor = min(maxFloor, noiseFloor + (rms - noiseFloor) * alphaSlow)
            }

            let aboveFloor = max(0, rms - noiseFloor * 1.15)
            let normalized = min(1.0, powf(aboveFloor * 9.5, 0.72))

            // Smooth visual envelope for Blossom orb animation (time-normalized across buffer sizes)
            let baseAttack = Double(max(0.05, min(0.95, preset.meterAttack)))
            let baseRelease = Double(max(0.05, min(0.95, preset.meterRelease)))
            let attackAlpha = Float(1.0 - pow(1.0 - baseAttack, dtRatio))
            let releaseAlpha = Float(1.0 - pow(1.0 - baseRelease, dtRatio))

            if normalized > envelope {
                envelope += (normalized - envelope) * attackAlpha
            } else {
                envelope += (normalized - envelope) * releaseAlpha
            }

            // Dedicated fast speech-energy follower for snappy VAD release (~100-140ms instead of >1s visual tail)
            let vadAttackAlpha = Float(1.0 - pow(1.0 - 0.68, dtRatio))
            let vadReleaseAlpha = Float(1.0 - pow(1.0 - 0.48, dtRatio))
            if normalized > vadLevel {
                vadLevel += (normalized - vadLevel) * vadAttackAlpha
            } else {
                vadLevel += (normalized - vadLevel) * vadReleaseAlpha
            }

            let echoGuardActive = assistantSpeaking || Date() < assistantEchoCooldownUntil
            let baseStartThreshold = customSpeechThreshold ?? preset.speakingThreshold
            var effectiveStartThreshold = Self.effectiveSpeakingThreshold(
                baseThreshold: baseStartThreshold,
                assistantSpeaking: echoGuardActive
            )
            var effectiveIdleThreshold = Self.effectiveIdleThreshold(startThreshold: effectiveStartThreshold)

            if isTypingSuppressed {
                effectiveStartThreshold = max(effectiveStartThreshold, 0.42)
                effectiveIdleThreshold = max(effectiveIdleThreshold, 0.14)
            }

            // Near-field SNR gate tuned for Apple VPIO desk mics (e.g. Studio Display / AirPods):
            // blocks steady room ambience (~0.0014 RMS), faint distant voices (<0.0035 RMS), and
            // physical keyboard clacks, while reliably picking up normal conversational speech.
            let minSpeechRMS = isTypingSuppressed
                ? max(Float(0.006), noiseFloor * 4.5)
                : max(Float(0.0035), noiseFloor * 2.0)
            let lowSpeechRMS = max(Float(0.0045), noiseFloor * 1.50)

            if speaking {
                if rms < lowSpeechRMS {
                    lowEnergyWhileSpeakingMs += dtMs
                } else {
                    lowEnergyWhileSpeakingMs = 0
                }
                if vadLevel < effectiveIdleThreshold || lowEnergyWhileSpeakingMs >= 160.0 {
                    speaking = false
                    onsetSpeechMs = 0
                    lowEnergyWhileSpeakingMs = 0
                }
            } else {
                let qualifies = vadLevel > effectiveStartThreshold && rms >= minSpeechRMS
                if qualifies {
                    onsetSpeechMs += dtMs
                    // Loud close-mic speech (rms >= 0.08, not during active typing) triggers immediately;
                    // moderate speech requires >= 60ms continuous onset (140ms while typing) so 20ms
                    // keyboard clicks and desk bumps never flash "Hearing you…".
                    let immediateLoudSpeech = !isTypingSuppressed && !echoGuardActive && rms >= 0.08
                    let requiredOnsetMs: Double = isTypingSuppressed ? 140.0 : 60.0
                    if immediateLoudSpeech || onsetSpeechMs >= requiredOnsetMs {
                        speaking = true
                        lowEnergyWhileSpeakingMs = 0
                    }
                } else {
                    onsetSpeechMs = 0
                }
            }

            return MicrophoneReading(level: envelope, isSpeaking: speaking, noiseFloor: noiseFloor)
        }
    }

    public func reset() {
        lock.withLock {
            envelope = 0
            vadLevel = 0
            noiseFloor = 0.004
            speaking = false
            onsetSpeechMs = 0
            lowEnergyWhileSpeakingMs = 0
            assistantEchoCooldownUntil = .distantPast
        }
    }
}

public struct DefaultAudioInputDeviceInfo: Equatable, Sendable {
    public let deviceID: AudioDeviceID
    public let uid: String
    public let name: String
    public let channelCount: Int
    public let nominalSampleRate: Double

    public init(
        deviceID: AudioDeviceID,
        uid: String,
        name: String,
        channelCount: Int,
        nominalSampleRate: Double
    ) {
        self.deviceID = deviceID
        self.uid = uid
        self.name = name
        self.channelCount = channelCount
        self.nominalSampleRate = nominalSampleRate
    }
}

/// Pure lifecycle disposition rules for asynchronous `DesktopAudioEngine.startAsync(...)`
/// completions and cancellations on `@MainActor`, preventing a stale startup attempt from
/// stopping a newly started voice session or leaving the UI wedged in `.connecting`.
public enum VoiceStartCompletionDisposition: Equatable, Sendable {
    case proceed
    case stopAudioAndIgnore
    case ignoreWithoutStoppingAudio
}

public enum VoiceStartCancellationDisposition: Equatable, Sendable {
    case ignore
    case resetCurrentVoiceSession
}

public enum VoiceStartLifecyclePolicy {
    public static func completionDisposition(
        isGenerationCurrent: Bool,
        isVoiceActive: Bool,
        matchesExpectedMode: Bool
    ) -> VoiceStartCompletionDisposition {
        if isGenerationCurrent && isVoiceActive && matchesExpectedMode {
            return .proceed
        }
        return isVoiceActive ? .ignoreWithoutStoppingAudio : .stopAudioAndIgnore
    }

    public static func cancellationDisposition(
        isGenerationCurrent: Bool,
        isVoiceActive: Bool,
        matchesExpectedMode: Bool
    ) -> VoiceStartCancellationDisposition {
        if isGenerationCurrent && isVoiceActive && matchesExpectedMode {
            return .resetCurrentVoiceSession
        }
        return .ignore
    }
}

package protocol AudioCaptureBackend: AnyObject {
    var notificationObject: AnyObject? { get }
    var isRunning: Bool { get }
    var isVoiceProcessingActive: Bool { get }
    var inputSampleRate: Double { get }
    var inputChannelCount: AVAudioChannelCount { get }
    var inputFormat: AVAudioFormat? { get }
    var hardwareInputFormat: AVAudioFormat? { get }
    func configureVoiceProcessing(_ enabled: Bool) throws -> Bool
    func installInputTap(bufferSize: AVAudioFrameCount, block: @escaping (AVAudioPCMBuffer, AVAudioTime) -> Void)
    func removeInputTap()
    func configurePlayback(format: AVAudioFormat)
    func prepare()
    func start() throws
    func stop()
    func reset()
    var isPlaybackActive: Bool { get }
    func play() throws
    func stopPlayback()
    func schedulePlaybackBuffer(_ buffer: AVAudioPCMBuffer) throws
}

extension AudioCaptureBackend {
    package var isVoiceProcessingActive: Bool { false }
    package func configureVoiceProcessing(_ enabled: Bool) throws -> Bool { false }
}

/// Manages the output-only `AVAudioEngine` + `AVAudioPlayerNode` used by `AVCaptureAudioCaptureBackend`.
///
/// Never touches `engine.inputNode`, so CoreAudio never creates a `CADefaultDeviceAggregate`.
/// Always verifies and restarts `engine.isRunning` before invoking `AVAudioPlayerNode.play()` or
/// `scheduleBuffer(_:)` so an output device change that stops `engine` while microphone capture is
/// still running can never trigger an uncaught Objective-C `NSInternalInconsistencyException`.
package final class OutputPlaybackController {
    private static let logger = Logger(subsystem: "com.skydive.clone", category: "DesktopAudioEngine")

    private var engine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var playbackFormat: AVAudioFormat?
    private let startEngineHook: ((AVAudioEngine) throws -> Void)?

    package init(startEngineHook: ((AVAudioEngine) throws -> Void)? = nil) {
        self.startEngineHook = startEngineHook
    }

    package var isEngineRunning: Bool {
        engine?.isRunning ?? false
    }

    package var isPlaybackActive: Bool {
        (engine?.isRunning ?? false) && (playerNode?.isPlaying ?? false)
    }

    package func configure(format: AVAudioFormat) {
        playbackFormat = format
        let engine = self.engine ?? AVAudioEngine()
        self.engine = engine
        let player = self.playerNode ?? AVAudioPlayerNode()
        self.playerNode = player
        if !engine.attachedNodes.contains(player) {
            engine.attach(player)
        }
        engine.disconnectNodeOutput(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
    }

    package func prepare() {
        engine?.prepare()
    }

    package func startEngineIfConfigured() throws {
        guard let engine else { return }
        try startEngine(engine)
    }

    package func play() throws {
        guard let player = try ensureEngineRunning() else { return }
        if !player.isPlaying {
            player.play()
        }
    }

    package func stopPlayback() {
        playerNode?.stop()
    }

    package func scheduleBuffer(_ buffer: AVAudioPCMBuffer) throws {
        guard let player = try ensureEngineRunning() else { return }
        player.scheduleBuffer(buffer)
    }

    /// Stops only the underlying `AVAudioEngine` while keeping nodes configured, simulating
    /// a macOS output device configuration change for lifecycle regression tests.
    package func stopEngineOnlyForTesting() {
        engine?.stop()
    }

    package func stop() {
        playerNode?.stop()
        if let engine {
            engine.stop()
            if let player = playerNode {
                if engine.attachedNodes.contains(player) {
                    engine.disconnectNodeOutput(player)
                    engine.detach(player)
                }
                playerNode = nil
            }
        }
        playbackFormat = nil
    }

    package func reset() {
        playerNode?.stop()
        engine?.stop()
        engine?.reset()
        playerNode = nil
        engine = nil
        playbackFormat = nil
    }

    private func ensureEngineRunning() throws -> AVAudioPlayerNode? {
        guard let player = playerNode, let engine else { return nil }
        if !engine.isRunning {
            if let playbackFormat {
                if !engine.attachedNodes.contains(player) {
                    engine.attach(player)
                }
                if engine.outputConnectionPoints(for: player, outputBus: 0).isEmpty {
                    engine.connect(player, to: engine.mainMixerNode, format: playbackFormat)
                }
            }
            engine.prepare()
            try startEngine(engine)
        }
        guard engine.isRunning else {
            throw SkydiveError.apple("Playback audio engine failed to start.")
        }
        return player
    }

    private func startEngine(_ engine: AVAudioEngine) throws {
        do {
            if let startEngineHook {
                try startEngineHook(engine)
            } else {
                try engine.start()
            }
        } catch {
            Self.logger.error("Playback AVAudioEngine start failed: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }
}

/// Primary macOS microphone capture backend backed by `AVCaptureSession` + `AVCaptureAudioDataOutput`,
/// with an independent output-only `AVAudioEngine` when Realtime playback is enabled.
///
/// Capturing input via `AVCaptureSession` avoids `AVAudioEngine`'s macOS `CADefaultDeviceAggregate`
/// graph (which fails with `-10868` / `-10851` / `-10877` across Bluetooth HFP rate transitions,
/// mono devices whose `inputFormat` differs from `outputFormat`, and concurrent `ComposerVoiceSounds`
/// / `AVSpeechSynthesizer` output streams).
package final class AVCaptureAudioCaptureBackend: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, AudioCaptureBackend, @unchecked Sendable {
    private static let logger = Logger(subsystem: "com.skydive.clone", category: "DesktopAudioEngine")

    private let deviceInfo: DefaultAudioInputDeviceInfo
    private let captureDevice: AVCaptureDevice
    private let captureSession = AVCaptureSession()
    private let sampleQueue = DispatchQueue(label: "com.skydive.desktop.audio.capture", qos: .userInteractive)
    private let listenerQueue = DispatchQueue(label: "com.skydive.desktop.audio.listener", qos: .userInitiated)
    private let stateLock = NSLock()

    private var tapBlock: ((AVAudioPCMBuffer, AVAudioTime) -> Void)?
    private var isSessionConfigured = false
    private var isStopping = false
    private var sessionObservers: [NSObjectProtocol] = []
    private var defaultInputListenerBlock: AudioObjectPropertyListenerBlock?

    // Optional output-only playback engine for Realtime Voice mode (`enablePlayback: true`).
    // Never touches `playbackEngine.inputNode`, so CoreAudio never creates an input/output aggregate.
    private let playbackController = OutputPlaybackController()

    package init?(deviceInfo: DefaultAudioInputDeviceInfo) {
        guard let device = AVCaptureDevice(uniqueID: deviceInfo.uid) else {
            return nil
        }
        self.deviceInfo = deviceInfo
        self.captureDevice = device
        super.init()
    }

    deinit {
        stop()
        reset()
    }

    package var notificationObject: AnyObject? { self }
    package var isRunning: Bool { captureSession.isRunning }

    package var inputSampleRate: Double {
        deviceInfo.nominalSampleRate > 0 ? deviceInfo.nominalSampleRate : 48_000
    }

    package var inputChannelCount: AVAudioChannelCount {
        AVAudioChannelCount(max(1, deviceInfo.channelCount))
    }

    package var hardwareInputFormat: AVAudioFormat? {
        let channels = inputChannelCount
        let rate = inputSampleRate
        if channels > 2,
           let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | UInt32(channels)) {
            return AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, interleaved: false, channelLayout: layout)
        }
        return AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: channels, interleaved: false)
    }

    package var inputFormat: AVAudioFormat? {
        hardwareInputFormat
    }

    package func installInputTap(bufferSize: AVAudioFrameCount, block: @escaping (AVAudioPCMBuffer, AVAudioTime) -> Void) {
        stateLock.withLock {
            tapBlock = block
        }
    }

    package func removeInputTap() {
        stateLock.withLock {
            tapBlock = nil
        }
    }

    package func configurePlayback(format: AVAudioFormat) {
        playbackController.configure(format: format)
    }

    package func prepare() {
        playbackController.prepare()
    }

    package func start() throws {
        stateLock.withLock {
            isStopping = false
        }

        if !isSessionConfigured {
            let deviceInput = try AVCaptureDeviceInput(device: captureDevice)
            let audioOutput = AVCaptureAudioDataOutput()
            audioOutput.audioSettings = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsNonInterleaved: true,
            ]
            audioOutput.setSampleBufferDelegate(self, queue: sampleQueue)

            captureSession.beginConfiguration()
            guard captureSession.canAddInput(deviceInput) else {
                captureSession.commitConfiguration()
                throw SkydiveError.apple("Cannot attach microphone '\(deviceInfo.name)' to audio capture session.")
            }
            captureSession.addInput(deviceInput)

            guard captureSession.canAddOutput(audioOutput) else {
                captureSession.commitConfiguration()
                throw SkydiveError.apple("Cannot attach audio capture output for '\(deviceInfo.name)'.")
            }
            captureSession.addOutput(audioOutput)
            captureSession.commitConfiguration()
            isSessionConfigured = true
        }

        installDeviceObservers()
        captureSession.startRunning()

        guard captureSession.isRunning else {
            removeDeviceObservers()
            throw SkydiveError.apple("Audio capture session failed to start for '\(deviceInfo.name)'.")
        }

        do {
            try playbackController.startEngineIfConfigured()
        } catch {
            stop()
            throw error
        }
    }

    package func stop() {
        stateLock.withLock {
            isStopping = true
            tapBlock = nil
        }
        removeDeviceObservers()

        for output in captureSession.outputs {
            if let audioOutput = output as? AVCaptureAudioDataOutput {
                audioOutput.setSampleBufferDelegate(nil, queue: nil)
            }
        }
        if captureSession.isRunning {
            captureSession.stopRunning()
        }

        playbackController.stop()
    }

    package func reset() {
        stateLock.withLock {
            isStopping = true
            tapBlock = nil
        }
        removeDeviceObservers()

        if captureSession.isRunning {
            captureSession.stopRunning()
        }
        if isSessionConfigured || !captureSession.inputs.isEmpty || !captureSession.outputs.isEmpty {
            captureSession.beginConfiguration()
            for output in captureSession.outputs {
                if let audioOutput = output as? AVCaptureAudioDataOutput {
                    audioOutput.setSampleBufferDelegate(nil, queue: nil)
                }
                captureSession.removeOutput(output)
            }
            for input in captureSession.inputs {
                captureSession.removeInput(input)
            }
            captureSession.commitConfiguration()
            isSessionConfigured = false
        }

        playbackController.reset()
    }

    package var isPlaybackActive: Bool {
        playbackController.isPlaybackActive
    }

    package func play() throws {
        try playbackController.play()
    }

    package func stopPlayback() {
        playbackController.stopPlayback()
    }

    package func schedulePlaybackBuffer(_ buffer: AVAudioPCMBuffer) throws {
        try playbackController.scheduleBuffer(buffer)
    }

    package func stopPlaybackEngineForTesting() {
        playbackController.stopEngineOnlyForTesting()
    }

    package func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        let block = stateLock.withLock { isStopping ? nil : tapBlock }
        guard let block,
              let (pcmBuffer, audioTime) = DesktopAudioEngine.pcmBuffer(from: sampleBuffer) else {
            return
        }
        block(pcmBuffer, audioTime)
    }

    private func installDeviceObservers() {
        removeDeviceObservers()

        let runtimeErrObserver = NotificationCenter.default.addObserver(
            forName: AVCaptureSession.runtimeErrorNotification,
            object: captureSession,
            queue: nil
        ) { [weak self] notification in
            guard let self else { return }
            let stopping = self.stateLock.withLock { self.isStopping }
            guard !stopping else { return }
            if let err = notification.userInfo?[AVCaptureSessionErrorKey] as? NSError {
                Self.logger.error("AVCaptureSession runtime error: \(err.domain, privacy: .public) code=\(err.code) \(err.localizedDescription, privacy: .public)")
            }
            NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: self)
        }

        let disconnectObserver = NotificationCenter.default.addObserver(
            forName: AVCaptureDevice.wasDisconnectedNotification,
            object: captureDevice,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            let stopping = self.stateLock.withLock { self.isStopping }
            guard !stopping else { return }
            Self.logger.info("Active microphone disconnected: \(self.deviceInfo.name, privacy: .public)")
            NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: self)
        }

        sessionObservers = [runtimeErrObserver, disconnectObserver]

        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let activeDeviceID = deviceInfo.deviceID
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            let stopping = self.stateLock.withLock { self.isStopping }
            guard !stopping else { return }
            let currentDefaultID = DesktopAudioEngine.systemDefaultInputDevice()?.deviceID ?? AudioDeviceID(kAudioObjectUnknown)
            if currentDefaultID != activeDeviceID {
                Self.logger.info("System default input device changed (\(activeDeviceID) -> \(currentDefaultID))")
                NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: self)
            }
        }
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &addr,
            listenerQueue,
            block
        )
        if status == noErr {
            defaultInputListenerBlock = block
        }
    }

    private func removeDeviceObservers() {
        for observer in sessionObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        sessionObservers.removeAll()

        if let block = defaultInputListenerBlock {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultInputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &addr,
                listenerQueue,
                block
            )
            defaultInputListenerBlock = nil
        }
    }
}

private final class RealAVAudioEngineBackend: AudioCaptureBackend {
    private let engine = AVAudioEngine()
    private var playerNode: AVAudioPlayerNode?
    private var vpioActive = false

    var notificationObject: AnyObject? { engine }
    var isRunning: Bool { engine.isRunning }
    var isVoiceProcessingActive: Bool { vpioActive }

    func configureVoiceProcessing(_ enabled: Bool) throws -> Bool {
        let inputNode = engine.inputNode
        if enabled {
            do {
                try inputNode.setVoiceProcessingEnabled(true)
                if #available(macOS 14.0, *) {
                    inputNode.voiceProcessingOtherAudioDuckingConfiguration = AVAudioVoiceProcessingOtherAudioDuckingConfiguration(
                        enableAdvancedDucking: false,
                        duckingLevel: .min
                    )
                }
                vpioActive = inputNode.isVoiceProcessingEnabled
                if !vpioActive {
                    try? inputNode.setVoiceProcessingEnabled(false)
                    throw SkydiveError.apple("Voice Processing I/O did not activate on the current microphone.")
                }
                return true
            } catch {
                try? inputNode.setVoiceProcessingEnabled(false)
                vpioActive = false
                throw error
            }
        } else {
            try? inputNode.setVoiceProcessingEnabled(false)
            vpioActive = false
            return false
        }
    }

    var inputFormat: AVAudioFormat? {
        if vpioActive {
            let outFmt = engine.inputNode.outputFormat(forBus: 0)
            if outFmt.sampleRate > 0 && outFmt.channelCount > 0 {
                return outFmt
            }
        }
        let hw = engine.inputNode.inputFormat(forBus: 0)
        if hw.sampleRate > 0 && hw.channelCount > 0 {
            return hw
        }
        return engine.inputNode.outputFormat(forBus: 0)
    }

    var hardwareInputFormat: AVAudioFormat? {
        engine.inputNode.inputFormat(forBus: 0)
    }

    var inputSampleRate: Double {
        if vpioActive {
            let outFmt = engine.inputNode.outputFormat(forBus: 0)
            if outFmt.sampleRate > 0 && outFmt.channelCount > 0 {
                return outFmt.sampleRate
            }
        }
        let hw = engine.inputNode.inputFormat(forBus: 0)
        if hw.sampleRate > 0 && hw.channelCount > 0 {
            return hw.sampleRate
        }
        return 0
    }

    var inputChannelCount: AVAudioChannelCount {
        if vpioActive {
            let outFmt = engine.inputNode.outputFormat(forBus: 0)
            if outFmt.sampleRate > 0 && outFmt.channelCount > 0 {
                return outFmt.channelCount
            }
        }
        let hw = engine.inputNode.inputFormat(forBus: 0)
        if hw.sampleRate > 0 && hw.channelCount > 0 {
            return hw.channelCount
        }
        return 0
    }

    func installInputTap(bufferSize: AVAudioFrameCount, block: @escaping (AVAudioPCMBuffer, AVAudioTime) -> Void) {
        let inputNode = engine.inputNode
        inputNode.removeTap(onBus: 0)
        if vpioActive {
            // Under Apple VPIO, pass `format: nil` so the AU delivers its live processed format
            // (e.g. 10ch 48kHz on Studio Display, downmixed via `makeConverter` channelMap `[0]`).
            inputNode.installTap(onBus: 0, bufferSize: bufferSize, format: nil, block: block)
        } else {
            // Without VPIO, bind explicitly to the live hardware input format when valid. Passing `nil`
            // adopts `inputNode.outputFormat(forBus: 0)` (often stale 2ch 44.1kHz), which causes
            // AVAudioEngineGraph to reject graph initialization with `-10868` on 1ch 24kHz/48kHz mics.
            let hw = inputNode.inputFormat(forBus: 0)
            let tapFormat: AVAudioFormat? = (hw.sampleRate > 0 && hw.channelCount > 0) ? hw : nil
            inputNode.installTap(onBus: 0, bufferSize: bufferSize, format: tapFormat, block: block)
        }
    }

    func removeInputTap() {
        engine.inputNode.removeTap(onBus: 0)
    }

    func configurePlayback(format: AVAudioFormat) {
        let player = playerNode ?? AVAudioPlayerNode()
        playerNode = player
        if !engine.attachedNodes.contains(player) {
            engine.attach(player)
        }
        engine.disconnectNodeOutput(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
    }

    func prepare() {
        engine.prepare()
    }

    func start() throws {
        try engine.start()
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        playerNode?.stop()
        engine.stop()
        if vpioActive {
            try? engine.inputNode.setVoiceProcessingEnabled(false)
            vpioActive = false
        }
        if let player = playerNode {
            if engine.attachedNodes.contains(player) {
                engine.disconnectNodeOutput(player)
                engine.detach(player)
            }
            playerNode = nil
        }
    }

    func reset() {
        if vpioActive {
            try? engine.inputNode.setVoiceProcessingEnabled(false)
            vpioActive = false
        }
        engine.reset()
    }

    var isPlaybackActive: Bool {
        engine.isRunning && (playerNode?.isPlaying ?? false)
    }

    func play() throws {
        guard let player = playerNode else { return }
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
        guard engine.isRunning else {
            throw SkydiveError.apple("Audio engine failed to start for playback.")
        }
        if !player.isPlaying {
            player.play()
        }
    }

    func stopPlayback() {
        playerNode?.stop()
    }

    func schedulePlaybackBuffer(_ buffer: AVAudioPCMBuffer) throws {
        guard let player = playerNode else { return }
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
        guard engine.isRunning else {
            throw SkydiveError.apple("Audio engine failed to start for playback.")
        }
        player.scheduleBuffer(buffer)
    }
}

/// Captures microphone audio via AVAudioEngine, computes speech envelopes, and emits PCM16 chunks
/// for bidirectional real-time voice models (OpenAI Realtime 24kHz / Gemini Live 16kHz) plus speaker playback.
public final class DesktopAudioEngine: @unchecked Sendable {
    private static let maxRapidConfigRecoveries = 8
    private static let rapidConfigRecoveryWindowSeconds: TimeInterval = 2.0

    public var onMeterReading: ((MicrophoneReading) -> Void)?
    public var onPCM16Chunk: ((Data, Int) -> Void)?
    /// Synchronized audio + VAD callback emitted directly from the capture tap so speech state
    /// and PCM chunks never reorder across async MainActor tasks.
    public var onPCM16ChunkWithVAD: ((Data, Int, Bool) -> Void)?
    public var onRawBuffer: ((AVAudioPCMBuffer, AVAudioTime) -> Void)?
    public var onAudioError: ((Error) -> Void)?
    /// Generation-scoped audio error callback delivering `(error, lifecycleGeneration)` so UI
    /// coordinators can discard stale background errors without acquiring `engineLock` on `@MainActor`.
    public var onAudioErrorWithGeneration: ((Error, UInt64) -> Void)?

    public let meter = MicrophoneMeter()

    private let authorizationStatusProvider: () -> AVAuthorizationStatus
    private let defaultInputAvailabilityProvider: () -> Bool
    private let backendFactory: (_ enableVoiceProcessing: Bool) -> AudioCaptureBackend
    private let supportsVoiceProcessingFallback: Bool
    private let retrySettleDelays: [TimeInterval]

    private var backend: AudioCaptureBackend?
    private var configurationObserver: NSObjectProtocol?
    private let lock = NSLock()
    /// Serializes `AVAudioConverter` creation, teardown, and `convert(...)` across CoreAudio's tap thread
    /// and caller lifecycle (`start`/`stop`), preventing data races on converter internal state.
    private let converterLock = NSLock()
    /// Serializes `AVAudioEngine` / `AVAudioPlayerNode` lifecycle (`start`, `stop`, `enqueuePlaybackPCM16`,
    /// `interruptPlayback`) without ever being acquired on the CoreAudio capture tap thread.
    private let engineLock = NSLock()
    /// Dedicated serial background queue for non-blocking `startAsync` / `stopAsync` lifecycle work so
    /// `AVCaptureSession.startRunning()` / Bluetooth HFP negotiation never stalls `@MainActor`.
    private let audioLifecycleQueue = DispatchQueue(label: "com.skydive.audio.lifecycle", qos: .userInitiated)

    private var converter: AVAudioConverter?
    private var outputFormat: AVAudioFormat?
    private var playbackFormat: AVAudioFormat?
    private var cachedPlaybackFormat: AVAudioFormat?
    private var isCapturing = false
    private var isPlaybackEnabled = false
    private var isVoiceProcessingEnabled = false
    private var isVoiceProcessingRequested = true
    private var isMuted = false
    private var targetSampleRate: Double = 24_000
    private var captureGeneration: UInt64 = 0
    private var lifecycleRequestGeneration: UInt64 = 0
    private var activeCaptureLifecycleGeneration: UInt64 = 0
    private var recoveringCaptureGeneration: UInt64?
    private var configRecoveryAttempts = 0
    private var recentConfigRecoveryUptimes: [TimeInterval] = []

    public var isVoiceProcessingActive: Bool {
        lock.withLock { isVoiceProcessingEnabled }
    }

    public convenience init() {
        self.init(
            authorizationStatusProvider: { AVCaptureDevice.authorizationStatus(for: .audio) },
            defaultInputAvailabilityProvider: { DesktopAudioEngine.hasUsableSystemDefaultInputDevice() },
            backendProvider: { enableVoiceProcessing in
                if enableVoiceProcessing {
                    return RealAVAudioEngineBackend()
                }
                if let info = DesktopAudioEngine.systemDefaultInputDevice(),
                   let captureBackend = AVCaptureAudioCaptureBackend(deviceInfo: info) {
                    return captureBackend
                }
                return RealAVAudioEngineBackend()
            },
            retrySettleDelays: [0.12, 0.35]
        )
    }

    package convenience init(
        authorizationStatusProvider: @escaping () -> AVAuthorizationStatus,
        defaultInputAvailabilityProvider: @escaping () -> Bool = { true },
        backendFactory: @escaping () -> AudioCaptureBackend,
        retrySettleDelays: [TimeInterval] = [0]
    ) {
        self.init(
            authorizationStatusProvider: authorizationStatusProvider,
            defaultInputAvailabilityProvider: defaultInputAvailabilityProvider,
            backendProvider: { _ in backendFactory() },
            supportsVoiceProcessingFallback: false,
            retrySettleDelays: retrySettleDelays
        )
    }

    package init(
        authorizationStatusProvider: @escaping () -> AVAuthorizationStatus,
        defaultInputAvailabilityProvider: @escaping () -> Bool = { true },
        backendProvider: @escaping (_ enableVoiceProcessing: Bool) -> AudioCaptureBackend,
        supportsVoiceProcessingFallback: Bool = true,
        retrySettleDelays: [TimeInterval] = [0]
    ) {
        self.authorizationStatusProvider = authorizationStatusProvider
        self.defaultInputAvailabilityProvider = defaultInputAvailabilityProvider
        self.backendFactory = backendProvider
        self.supportsVoiceProcessingFallback = supportsVoiceProcessingFallback
        self.retrySettleDelays = retrySettleDelays
    }

    /// Queries CoreAudio HAL for the active system default input device, verifying it is alive
    /// and exposes at least one input channel. Returns `nil` when macOS reports no eligible default
    /// input device (`kAudioObjectUnknown` / `0`, e.g. Mac Studio with headphones out of ear).
    public static func systemDefaultInputDevice() -> DefaultAudioInputDeviceInfo? {
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &addr,
            0,
            nil,
            &size,
            &deviceID
        )
        guard status == noErr, deviceID != AudioDeviceID(kAudioObjectUnknown) else {
            return nil
        }

        // Verify the device is still alive if the driver supports the alive property.
        var aliveAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var aliveValue: UInt32 = 1
        var aliveSize = UInt32(MemoryLayout<UInt32>.size)
        if AudioObjectHasProperty(deviceID, &aliveAddr),
           AudioObjectGetPropertyData(deviceID, &aliveAddr, 0, nil, &aliveSize, &aliveValue) == noErr,
           aliveValue == 0 {
            return nil
        }

        let channelCount = inputChannelCount(for: deviceID)
        guard channelCount > 0 else {
            return nil
        }

        let uid = stringProperty(for: deviceID, selector: kAudioDevicePropertyDeviceUID) ?? ""
        let name = stringProperty(for: deviceID, selector: kAudioObjectPropertyName) ?? "Microphone"
        let sampleRate = nominalSampleRate(for: deviceID)
        return DefaultAudioInputDeviceInfo(
            deviceID: deviceID,
            uid: uid,
            name: name,
            channelCount: channelCount,
            nominalSampleRate: sampleRate
        )
    }

    public static func hasUsableSystemDefaultInputDevice() -> Bool {
        systemDefaultInputDevice() != nil
    }

    /// Returns a concise diagnostic snapshot of the current CoreAudio default input device for logging.
    public static func audioInputDiagnosticsSummary() -> String {
        if let info = systemDefaultInputDevice() {
            return "defaultInput=\(info.name) (id=\(info.deviceID), \(info.channelCount)ch, \(Int(info.nominalSampleRate))Hz)"
        }
        return "defaultInput=none (kAudioObjectUnknown)"
    }

    private static func inputChannelCount(for deviceID: AudioDeviceID) -> Int {
        var streamAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: 0
        )
        var streamSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &streamAddr, 0, nil, &streamSize) == noErr,
              streamSize > 0 else {
            return 0
        }
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: Int(streamSize),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &streamAddr, 0, nil, &streamSize, raw) == noErr else {
            return 0
        }
        let abl = UnsafeMutableAudioBufferListPointer(raw.bindMemory(to: AudioBufferList.self, capacity: 1))
        return abl.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func stringProperty(for deviceID: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &cfStr) == noErr,
              let value = cfStr?.takeRetainedValue() else {
            return nil
        }
        return value as String
    }

    private static func nominalSampleRate(for deviceID: AudioDeviceID) -> Double {
        var rate: Double = 0
        var size = UInt32(MemoryLayout<Double>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &rate) == noErr, rate > 0 else {
            return 0
        }
        return rate
    }

    /// Converts an incoming `AVCaptureAudioDataOutput` `CMSampleBuffer` into an `AVAudioPCMBuffer`
    /// and matching `AVAudioTime` for `MicrophoneMeter` and `AVAudioConverter`.
    package static func pcmBuffer(from sampleBuffer: CMSampleBuffer) -> (AVAudioPCMBuffer, AVAudioTime)? {
        guard CMSampleBufferDataIsReady(sampleBuffer),
              let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc) else {
            return nil
        }
        let frameCount = CMSampleBufferGetNumSamples(sampleBuffer)
        guard frameCount > 0 else { return nil }

        let asbd = asbdPtr.pointee
        let channelCount = AVAudioChannelCount(asbd.mChannelsPerFrame)
        guard channelCount > 0, asbd.mSampleRate > 0 else { return nil }

        let avFormat: AVAudioFormat?
        if channelCount > 2,
           let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | UInt32(channelCount)) {
            avFormat = AVAudioFormat(streamDescription: asbdPtr, channelLayout: layout)
        } else {
            avFormat = AVAudioFormat(streamDescription: asbdPtr)
        }
        guard let avFormat,
              let pcmBuffer = AVAudioPCMBuffer(pcmFormat: avFormat, frameCapacity: AVAudioFrameCount(frameCount)) else {
            return nil
        }
        pcmBuffer.frameLength = AVAudioFrameCount(frameCount)

        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer,
            at: 0,
            frameCount: Int32(frameCount),
            into: pcmBuffer.mutableAudioBufferList
        )
        guard status == noErr else { return nil }

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let audioTime: AVAudioTime
        if pts.isValid && pts.isNumeric && pts.timescale > 0 {
            let seconds = CMTimeGetSeconds(pts)
            let sampleTime = AVAudioFramePosition((seconds * asbd.mSampleRate).rounded())
            audioTime = AVAudioTime(sampleTime: sampleTime, atRate: asbd.mSampleRate)
        } else {
            audioTime = AVAudioTime(hostTime: mach_absolute_time())
        }
        return (pcmBuffer, audioTime)
    }

    deinit {
        stop()
    }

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
        let reqGen = lock.withLock { () -> UInt64 in
            lifecycleRequestGeneration &+= 1
            return lifecycleRequestGeneration
        }
        try startBlocking(
            targetSampleRate: targetSampleRate,
            enablePlayback: enablePlayback,
            enableVoiceProcessing: enableVoiceProcessing,
            expectedLifecycleGeneration: reqGen
        )
    }

    /// Starts microphone capture asynchronously on a dedicated serial background queue so
    /// VPIO / `AVCaptureSession.startRunning()` and Bluetooth AirPods HFP negotiation never block `@MainActor`.
    /// If `stop()` / `stopAsync()` or a newer `startAsync()` arrives before startup completes,
    /// the stale attempt aborts cleanly and tears down any partially started backend.
    public func startAsync(
        targetSampleRate: Double = 24_000,
        enablePlayback: Bool = true,
        enableVoiceProcessing: Bool = true
    ) async throws {
        let reqGen = lock.withLock { () -> UInt64 in
            lifecycleRequestGeneration &+= 1
            return lifecycleRequestGeneration
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            audioLifecycleQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                do {
                    try self.startBlocking(
                        targetSampleRate: targetSampleRate,
                        enablePlayback: enablePlayback,
                        enableVoiceProcessing: enableVoiceProcessing,
                        expectedLifecycleGeneration: reqGen
                    )
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Non-blocking stop for `@MainActor` callers: immediately invalidates in-flight audio callbacks
    /// and any pending `startAsync()`, resets meter UI state, and tears down the capture backend on
    /// the dedicated serial background queue unless a newer `start()` / `startAsync()` supersedes it.
    public func stopAsync() {
        let (stopGen, shouldResetMeter) = lock.withLock { () -> (UInt64, Bool) in
            lifecycleRequestGeneration &+= 1
            let gen = lifecycleRequestGeneration
            let prev = isCapturing
            isCapturing = false
            isPlaybackEnabled = false
            isVoiceProcessingEnabled = false
            playbackFormat = nil
            cachedPlaybackFormat = nil
            captureGeneration &+= 1
            recoveringCaptureGeneration = nil
            return (gen, prev)
        }
        if shouldResetMeter {
            meter.reset()
            onMeterReading?(MicrophoneReading())
        }
        audioLifecycleQueue.async { [weak self] in
            guard let self else { return }
            self.engineLock.withLock {
                guard self.isLifecycleGenerationCurrent(stopGen) else { return }
                _ = self.teardownBackendLocked(resetMeter: false)
            }
        }
    }

    /// Returns true iff `expectedGen` is still the latest `start`/`startAsync`/`stop`/`stopAsync`
    /// lifecycle request. Acquires only `lock` (never `engineLock`), so it is safe to call from
    /// `@MainActor` while `AVCaptureSession.startRunning()` is executing on `audioLifecycleQueue`.
    public func isLifecycleGenerationCurrent(_ expectedGen: UInt64) -> Bool {
        lock.withLock { lifecycleRequestGeneration == expectedGen }
    }

    /// Lock-fast capture-active snapshot guarded only by `lock` (never `engineLock`),
    /// safe to inspect on `@MainActor` without contending with background `startRunning()`.
    public var isCapturingActive: Bool {
        lock.withLock { isCapturing }
    }

    private func emitAudioError(_ error: Error, lifecycleGeneration: UInt64) {
        onAudioError?(error)
        onAudioErrorWithGeneration?(error, lifecycleGeneration)
    }

    private func startBlocking(
        targetSampleRate: Double,
        enablePlayback: Bool,
        enableVoiceProcessing: Bool,
        expectedLifecycleGeneration reqGen: UInt64
    ) throws {
        guard isLifecycleGenerationCurrent(reqGen) else {
            throw CancellationError()
        }

        let shouldResetPrior = engineLock.withLock {
            teardownBackendLocked(resetMeter: true)
        }
        if shouldResetPrior {
            meter.reset()
            onMeterReading?(MicrophoneReading())
        }

        guard isLifecycleGenerationCurrent(reqGen) else {
            throw CancellationError()
        }

        guard authorizationStatusProvider() == .authorized else {
            throw SkydiveError.permissionDenied("Allow microphone access to use voice.")
        }

        guard defaultInputAvailabilityProvider() else {
            throw SkydiveError.apple("No active microphone input device is available. Connect a microphone or select one in macOS Sound settings.")
        }

        lock.withLock {
            configRecoveryAttempts = 0
            recoveringCaptureGeneration = nil
            recentConfigRecoveryUptimes.removeAll()
            isVoiceProcessingRequested = enableVoiceProcessing
        }

        do {
            try engineLock.withLock {
                guard isLifecycleGenerationCurrent(reqGen) else {
                    throw CancellationError()
                }
                try startAttemptWithVPIOFallbackLocked(
                    targetSampleRate: targetSampleRate,
                    enablePlayback: enablePlayback,
                    enableVoiceProcessing: enableVoiceProcessing,
                    lifecycleGeneration: reqGen
                )
                if !isLifecycleGenerationCurrent(reqGen) {
                    _ = teardownBackendLocked(resetMeter: false)
                    throw CancellationError()
                }
            }
            return
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            engineLock.withLock {
                _ = teardownBackendLocked(resetMeter: false)
            }
            guard isLifecycleGenerationCurrent(reqGen) else {
                throw CancellationError()
            }
            guard Self.isTransientAudioStartError(error) else {
                throw error
            }
            var lastError: Error = error
            for delay in retrySettleDelays {
                guard isLifecycleGenerationCurrent(reqGen) else {
                    throw CancellationError()
                }
                guard defaultInputAvailabilityProvider() else {
                    throw SkydiveError.apple("No active microphone input device is available. Connect a microphone or select one in macOS Sound settings.")
                }
                if delay > 0 {
                    Thread.sleep(forTimeInterval: delay)
                }
                guard isLifecycleGenerationCurrent(reqGen) else {
                    throw CancellationError()
                }
                do {
                    try engineLock.withLock {
                        guard isLifecycleGenerationCurrent(reqGen) else {
                            throw CancellationError()
                        }
                        try startAttemptWithVPIOFallbackLocked(
                            targetSampleRate: targetSampleRate,
                            enablePlayback: enablePlayback,
                            enableVoiceProcessing: supportsVoiceProcessingFallback ? false : enableVoiceProcessing,
                            lifecycleGeneration: reqGen
                        )
                        if !isLifecycleGenerationCurrent(reqGen) {
                            _ = teardownBackendLocked(resetMeter: false)
                            throw CancellationError()
                        }
                    }
                    return
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    engineLock.withLock {
                        _ = teardownBackendLocked(resetMeter: false)
                    }
                    lastError = error
                    guard isLifecycleGenerationCurrent(reqGen) else {
                        throw CancellationError()
                    }
                    guard Self.isTransientAudioStartError(error) else {
                        throw error
                    }
                }
            }
            throw lastError
        }
    }

    private func startAttemptWithVPIOFallbackLocked(
        targetSampleRate: Double,
        enablePlayback: Bool,
        enableVoiceProcessing: Bool,
        lifecycleGeneration: UInt64
    ) throws {
        do {
            try startAttemptLocked(
                targetSampleRate: targetSampleRate,
                enablePlayback: enablePlayback,
                enableVoiceProcessing: enableVoiceProcessing,
                lifecycleGeneration: lifecycleGeneration
            )
        } catch where enableVoiceProcessing && supportsVoiceProcessingFallback {
            guard isLifecycleGenerationCurrent(lifecycleGeneration) else {
                throw CancellationError()
            }
            // Fallback gracefully to non-VPIO capture (`AVCaptureSession`) if a Bluetooth HFP
            // or virtual audio device rejects Apple Voice Processing I/O or hits `-10868`.
            teardownBackendLocked(resetMeter: false)
            try startAttemptLocked(
                targetSampleRate: targetSampleRate,
                enablePlayback: enablePlayback,
                enableVoiceProcessing: false,
                lifecycleGeneration: lifecycleGeneration
            )
        }
    }

    package static func isTransientAudioStartError(_ error: Error) -> Bool {
        if let skydiveError = error as? SkydiveError {
            switch skydiveError {
            case .permissionDenied:
                return false
            case .apple(let message, _):
                return message.localizedCaseInsensitiveContains("no active microphone")
                    || message.localizedCaseInsensitiveContains("audio capture session failed to start")
                    || message.localizedCaseInsensitiveContains("input format is switching")
            default:
                return false
            }
        }
        let nsError = error as NSError
        return nsError.domain == "com.apple.coreaudio.avfaudio"
            || nsError.domain == NSOSStatusErrorDomain
            || nsError.domain == "NSOSStatusErrorDomain"
            || nsError.domain == AVFoundationErrorDomain
    }

    private func startAttemptLocked(
        targetSampleRate: Double,
        enablePlayback: Bool,
        enableVoiceProcessing: Bool,
        lifecycleGeneration: UInt64
    ) throws {
        teardownBackendLocked(resetMeter: false)

        let newBackend = backendFactory(enableVoiceProcessing)
        let vpioActive: Bool
        do {
            vpioActive = try newBackend.configureVoiceProcessing(enableVoiceProcessing)
        } catch {
            newBackend.reset()
            throw error
        }

        let hwSampleRate = newBackend.inputSampleRate
        let hwChannelCount = newBackend.inputChannelCount
        guard hwSampleRate > 0, hwChannelCount > 0 else {
            newBackend.reset()
            throw SkydiveError.apple("No active microphone input device is available. Connect a microphone or select one in macOS Sound settings.")
        }

        guard let targetFmt = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: targetSampleRate,
            channels: 1,
            interleaved: true
        ) else {
            newBackend.reset()
            throw SkydiveError.apple("Cannot initialize target PCM16 audio format.")
        }

        converterLock.withLock {
            self.outputFormat = targetFmt
            if let tapSourceFormat = newBackend.inputFormat ?? newBackend.hardwareInputFormat {
                self.converter = Self.makeConverter(from: tapSourceFormat, to: targetFmt)
            } else {
                self.converter = nil
            }
        }

        if enablePlayback {
            guard let playFmt = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: targetSampleRate,
                channels: 1,
                interleaved: false
            ) else {
                converterLock.withLock {
                    self.converter = nil
                    self.outputFormat = nil
                }
                newBackend.reset()
                throw SkydiveError.apple("Cannot initialize playback audio format.")
            }
            lock.withLock {
                self.playbackFormat = playFmt
                self.cachedPlaybackFormat = playFmt
                self.isPlaybackEnabled = true
            }
            newBackend.configurePlayback(format: playFmt)
        } else {
            lock.withLock {
                self.playbackFormat = nil
                self.cachedPlaybackFormat = nil
                self.isPlaybackEnabled = false
            }
        }

        let startGen = lock.withLock { () -> UInt64 in
            self.targetSampleRate = targetSampleRate
            self.captureGeneration &+= 1
            self.activeCaptureLifecycleGeneration = lifecycleGeneration
            self.isCapturing = true
            self.isVoiceProcessingEnabled = vpioActive
            return self.captureGeneration
        }

        self.backend = newBackend
        // 1024 frames (~21ms @ 48kHz) halves tap scheduling latency for snappy VAD & barge-in.
        newBackend.installInputTap(bufferSize: 1024) { [weak self] buffer, time in
            self?.handleInputBuffer(buffer, time: time, generation: startGen)
        }

        do {
            newBackend.prepare()
            try newBackend.start()
            if enablePlayback {
                try newBackend.play()
            }
            if let notificationObject = newBackend.notificationObject {
                configurationObserver = NotificationCenter.default.addObserver(
                    forName: .AVAudioEngineConfigurationChange,
                    object: notificationObject,
                    queue: nil
                ) { [weak self] _ in
                    self?.handleConfigurationChange(
                        forGeneration: startGen,
                        lifecycleGeneration: lifecycleGeneration
                    )
                }
            }
        } catch {
            teardownBackendLocked(resetMeter: false)
            throw error
        }
    }

    @discardableResult
    private func teardownBackendLocked(resetMeter: Bool) -> Bool {
        if let observer = configurationObserver {
            NotificationCenter.default.removeObserver(observer)
            configurationObserver = nil
        }
        let wasCapturing = lock.withLock { () -> Bool in
            let prev = isCapturing
            isCapturing = false
            isPlaybackEnabled = false
            isVoiceProcessingEnabled = false
            playbackFormat = nil
            cachedPlaybackFormat = nil
            captureGeneration &+= 1
            recoveringCaptureGeneration = nil
            return prev
        }
        let activeBackend = self.backend
        self.backend = nil

        if let activeBackend {
            activeBackend.removeInputTap()
            activeBackend.stopPlayback()
            activeBackend.stop()
            activeBackend.reset()
        }

        converterLock.withLock {
            converter = nil
            outputFormat = nil
        }
        return resetMeter && (wasCapturing || activeBackend != nil)
    }

    public func stop() {
        lock.withLock {
            lifecycleRequestGeneration &+= 1
        }
        let shouldResetMeter = engineLock.withLock {
            teardownBackendLocked(resetMeter: true)
        }
        guard shouldResetMeter else { return }
        meter.reset()
        onMeterReading?(MicrophoneReading())
    }

    private enum ConfigurationRecoveryDecision {
        case ignore
        case recover(rate: Double, playback: Bool, voiceProcessing: Bool)
        case stormExceeded
    }

    private func handleConfigurationChange(
        forGeneration expectedGen: UInt64,
        lifecycleGeneration expectedLifecycleGen: UInt64
    ) {
        let decision = lock.withLock { () -> ConfigurationRecoveryDecision in
            guard isCapturing,
                  captureGeneration == expectedGen,
                  lifecycleRequestGeneration == expectedLifecycleGen,
                  recoveringCaptureGeneration != expectedGen else {
                return .ignore
            }
            let now = ProcessInfo.processInfo.systemUptime
            recentConfigRecoveryUptimes.removeAll { now - $0 > Self.rapidConfigRecoveryWindowSeconds }
            if recentConfigRecoveryUptimes.count >= Self.maxRapidConfigRecoveries {
                recoveringCaptureGeneration = expectedGen
                return .stormExceeded
            }
            recoveringCaptureGeneration = expectedGen
            configRecoveryAttempts += 1
            recentConfigRecoveryUptimes.append(now)
            return .recover(
                rate: targetSampleRate,
                playback: isPlaybackEnabled,
                voiceProcessing: isVoiceProcessingRequested
            )
        }

        switch decision {
        case .ignore:
            return
        case .stormExceeded:
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self else { return }
                var stormError: Error?
                self.engineLock.withLock {
                    let stillSameCapture = self.lock.withLock {
                        self.isCapturing
                            && self.captureGeneration == expectedGen
                            && self.lifecycleRequestGeneration == expectedLifecycleGen
                    }
                    guard stillSameCapture else { return }
                    self.teardownBackendLocked(resetMeter: false)
                    stormError = SkydiveError.apple("Microphone audio route changed too frequently and stopped responding. Try starting voice again.")
                }
                if let stormError {
                    self.meter.reset()
                    self.onMeterReading?(MicrophoneReading())
                    self.emitAudioError(stormError, lifecycleGeneration: expectedLifecycleGen)
                }
            }
        case .recover(let rate, let playback, let voiceProcessing):
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self else { return }
                let settleDelay = self.retrySettleDelays.first ?? 0.08
                if settleDelay > 0 {
                    Thread.sleep(forTimeInterval: settleDelay)
                }
                var recoveryError: Error?
                self.engineLock.withLock {
                    let stillSameCapture = self.lock.withLock {
                        self.isCapturing
                            && self.captureGeneration == expectedGen
                            && self.lifecycleRequestGeneration == expectedLifecycleGen
                    }
                    guard stillSameCapture else { return }
                    guard self.defaultInputAvailabilityProvider() else {
                        self.teardownBackendLocked(resetMeter: false)
                        recoveryError = SkydiveError.apple("Microphone disconnected. Connect a microphone or select one in macOS Sound settings.")
                        return
                    }
                    do {
                        try self.startAttemptWithVPIOFallbackLocked(
                            targetSampleRate: rate,
                            enablePlayback: playback,
                            enableVoiceProcessing: voiceProcessing,
                            lifecycleGeneration: expectedLifecycleGen
                        )
                        self.lock.withLock {
                            self.configRecoveryAttempts = 0
                            self.recoveringCaptureGeneration = nil
                        }
                    } catch {
                        self.teardownBackendLocked(resetMeter: false)
                        recoveryError = error
                    }
                }
                if let recoveryError {
                    self.meter.reset()
                    self.onMeterReading?(MicrophoneReading())
                    self.emitAudioError(recoveryError, lifecycleGeneration: expectedLifecycleGen)
                }
            }
        }
    }

    /// Plays incoming model PCM16 mono audio (e.g. from OpenAI Realtime / Gemini Live).
    /// Serialized under `engineLock` and ignored if capture/playback has been stopped so late
    /// network audio frames never resurrect a stopped `AVAudioEngine`.
    public func enqueuePlaybackPCM16(_ data: Data, sampleRate: Double = 24_000) {
        let sampleCount = data.count / MemoryLayout<Int16>.size
        guard sampleCount > 0 else { return }

        var playbackFailure: Error?
        var failureGeneration: UInt64 = 0
        var shouldResetMeter = false
        engineLock.withLock {
            let state = lock.withLock { (canPlay: isCapturing && isPlaybackEnabled, gen: activeCaptureLifecycleGeneration) }
            guard state.canPlay, let activeBackend = backend else { return }
            failureGeneration = state.gen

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

            do {
                if !activeBackend.isRunning {
                    try activeBackend.start()
                }
                if !activeBackend.isPlaybackActive {
                    try activeBackend.play()
                }
                try activeBackend.schedulePlaybackBuffer(buffer)
            } catch {
                if !activeBackend.isRunning {
                    shouldResetMeter = teardownBackendLocked(resetMeter: true)
                }
                playbackFailure = error
            }
        }
        if shouldResetMeter {
            meter.reset()
            onMeterReading?(MicrophoneReading())
        }
        if let playbackFailure {
            emitAudioError(playbackFailure, lifecycleGeneration: failureGeneration)
        }
    }

    public func interruptPlayback() {
        var playbackFailure: Error?
        var failureGeneration: UInt64 = 0
        var shouldResetMeter = false
        engineLock.withLock {
            let state = lock.withLock { (canPlay: isCapturing && isPlaybackEnabled, gen: activeCaptureLifecycleGeneration) }
            guard let activeBackend = backend else { return }
            failureGeneration = state.gen
            activeBackend.stopPlayback()
            if state.canPlay && activeBackend.isRunning {
                do {
                    try activeBackend.play()
                } catch {
                    if !activeBackend.isRunning {
                        shouldResetMeter = teardownBackendLocked(resetMeter: true)
                    }
                    playbackFailure = error
                }
            }
        }
        if shouldResetMeter {
            meter.reset()
            onMeterReading?(MicrophoneReading())
        }
        if let playbackFailure {
            emitAudioError(playbackFailure, lifecycleGeneration: failureGeneration)
        }
    }

    /// Exposed for lifecycle verification tests without touching private CoreAudio internals.
    public var isAudioEngineRunning: Bool {
        engineLock.withLock { backend?.isRunning ?? false }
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
