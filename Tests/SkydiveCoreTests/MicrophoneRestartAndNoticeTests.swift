import AVFoundation
@testable import DesktopCapture
import Foundation
import SkyPermissions
import SkydiveSupport
import XCTest

private final class SpyAudioCaptureBackend: AudioCaptureBackend, @unchecked Sendable {
    let id = UUID()
    var notificationObject: AnyObject? { self }
    var isRunning = false
    var isVoiceProcessingActive = false
    var vpioSupported = false
    var vpioError: Error?
    var inputSampleRate: Double = 48_000
    var inputChannelCount: AVAudioChannelCount = 1
    var inputFormat: AVAudioFormat? = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)
    var hardwareInputFormat: AVAudioFormat? = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)

    var installTapCalls = 0
    var removeTapCalls = 0
    var configurePlaybackCalls = 0
    var prepareCalls = 0
    var startCalls = 0
    var stopCalls = 0
    var resetCalls = 0
    var playCalls = 0
    var stopPlaybackCalls = 0
    var scheduledBufferCount = 0
    var isPlaybackActive = false
    var startError: Error?
    var playError: Error?
    var scheduleError: Error?
    var startDelaySeconds: TimeInterval = 0
    var onStartEntered: (() -> Void)?
    var startRanOnMainThread: Bool?

    private var tapBlock: ((AVAudioPCMBuffer, AVAudioTime) -> Void)?

    func configureVoiceProcessing(_ enabled: Bool) throws -> Bool {
        if enabled {
            if let vpioError {
                isVoiceProcessingActive = false
                throw vpioError
            }
            isVoiceProcessingActive = vpioSupported
            return isVoiceProcessingActive
        }
        isVoiceProcessingActive = false
        return false
    }

    func installInputTap(bufferSize: AVAudioFrameCount, block: @escaping (AVAudioPCMBuffer, AVAudioTime) -> Void) {
        installTapCalls += 1
        tapBlock = block
    }

    func removeInputTap() {
        removeTapCalls += 1
        tapBlock = nil
    }

    func configurePlayback(format: AVAudioFormat) {
        configurePlaybackCalls += 1
    }

    func prepare() {
        prepareCalls += 1
    }

    func start() throws {
        startCalls += 1
        startRanOnMainThread = Thread.isMainThread
        onStartEntered?()
        if startDelaySeconds > 0 {
            Thread.sleep(forTimeInterval: startDelaySeconds)
        }
        if let startError {
            throw startError
        }
        isRunning = true
    }

    func stop() {
        stopCalls += 1
        isRunning = false
    }

    func reset() {
        resetCalls += 1
        isRunning = false
        isPlaybackActive = false
        tapBlock = nil
    }

    func play() throws {
        playCalls += 1
        if let playError {
            throw playError
        }
        isPlaybackActive = true
    }

    func stopPlayback() {
        stopPlaybackCalls += 1
        isPlaybackActive = false
    }

    func schedulePlaybackBuffer(_ buffer: AVAudioPCMBuffer) throws {
        if let scheduleError {
            throw scheduleError
        }
        scheduledBufferCount += 1
    }
}

final class MicrophoneRestartAndNoticeTests: XCTestCase {
    func testDesktopAudioEngineCreatesFreshBackendOnEveryRestartAndResetsOnStop() throws {
        var created: [SpyAudioCaptureBackend] = []
        let engine = DesktopAudioEngine(
            authorizationStatusProvider: { .authorized },
            backendFactory: {
                let backend = SpyAudioCaptureBackend()
                created.append(backend)
                return backend
            },
            retrySettleDelays: [0]
        )

        var meterReadings: [MicrophoneReading] = []
        engine.onMeterReading = { meterReadings.append($0) }

        // First voice session (Local Qwen3-ASR: playback disabled)
        try engine.start(targetSampleRate: 16_000, enablePlayback: false)
        XCTAssertEqual(created.count, 1)
        let first = created[0]
        XCTAssertTrue(engine.isAudioEngineRunning)
        XCTAssertEqual(first.installTapCalls, 1)
        XCTAssertEqual(first.configurePlaybackCalls, 0)
        XCTAssertEqual(first.prepareCalls, 1)
        XCTAssertEqual(first.startCalls, 1)

        engine.stop()
        XCTAssertFalse(engine.isAudioEngineRunning)
        XCTAssertEqual(first.removeTapCalls, 1)
        XCTAssertEqual(first.stopPlaybackCalls, 1)
        XCTAssertEqual(first.stopCalls, 1)
        XCTAssertEqual(first.resetCalls, 1)
        XCTAssertEqual(meterReadings.last?.level, 0)
        XCTAssertEqual(meterReadings.last?.isSpeaking, false)

        // Second voice session must construct a brand-new backend rather than reusing `first`
        try engine.start(targetSampleRate: 16_000, enablePlayback: false)
        XCTAssertEqual(created.count, 2)
        let second = created[1]
        XCTAssertNotIdentical(first, second)
        XCTAssertTrue(engine.isAudioEngineRunning)
        XCTAssertEqual(first.startCalls, 1)
        XCTAssertEqual(second.startCalls, 1)

        // Third session switching to Realtime playback mode must also succeed cleanly
        try engine.start(targetSampleRate: 24_000, enablePlayback: true)
        XCTAssertEqual(created.count, 3)
        let third = created[2]
        XCTAssertNotIdentical(second, third)
        XCTAssertEqual(second.resetCalls, 1)
        XCTAssertEqual(third.configurePlaybackCalls, 1)
        XCTAssertEqual(third.playCalls, 1)
        XCTAssertTrue(engine.isAudioEngineRunning)

        engine.stop()
        XCTAssertFalse(engine.isAudioEngineRunning)
        XCTAssertEqual(third.resetCalls, 1)
    }

    func testDesktopAudioEngineRetriesOnceOnTransientCoreAudioRouteSwitchError() throws {
        var created: [SpyAudioCaptureBackend] = []
        let engine = DesktopAudioEngine(
            authorizationStatusProvider: { .authorized },
            backendFactory: {
                let backend = SpyAudioCaptureBackend()
                if created.isEmpty {
                    backend.startError = NSError(
                        domain: "com.apple.coreaudio.avfaudio",
                        code: -10868,
                        userInfo: [NSLocalizedDescriptionKey: "The operation couldn’t be completed. (com.apple.coreaudio.avfaudio error -10868.)"]
                    )
                }
                created.append(backend)
                return backend
            },
            retrySettleDelays: [0]
        )

        try engine.start(targetSampleRate: 16_000, enablePlayback: false)
        XCTAssertEqual(created.count, 2, "Transient CoreAudio error must tear down failed engine and retry with a new instance")
        XCTAssertEqual(created[0].removeTapCalls, 1)
        XCTAssertEqual(created[0].stopCalls, 1)
        XCTAssertEqual(created[0].resetCalls, 1)
        XCTAssertFalse(created[0].isRunning)
        XCTAssertTrue(created[1].isRunning)
        XCTAssertTrue(engine.isAudioEngineRunning)

        engine.stop()
        XCTAssertFalse(engine.isAudioEngineRunning)
    }

    func testDesktopAudioEngineRetriesTransientZeroSampleRateAndCleansUpOnPersistentFailure() {
        var attempt = 0
        var created: [SpyAudioCaptureBackend] = []
        let transientZeroRateEngine = DesktopAudioEngine(
            authorizationStatusProvider: { .authorized },
            backendFactory: {
                attempt += 1
                let backend = SpyAudioCaptureBackend()
                if attempt == 1 {
                    backend.inputSampleRate = 0
                    backend.inputChannelCount = 0
                }
                created.append(backend)
                return backend
            },
            retrySettleDelays: [0]
        )

        XCTAssertNoThrow(try transientZeroRateEngine.start(targetSampleRate: 16_000, enablePlayback: false))
        XCTAssertEqual(created.count, 2)
        XCTAssertEqual(created[0].resetCalls, 1)
        XCTAssertTrue(transientZeroRateEngine.isAudioEngineRunning)
        transientZeroRateEngine.stop()

        // Persistent CoreAudio failure cleans up both attempts and leaves engine stopped
        var failedBackends: [SpyAudioCaptureBackend] = []
        let failingEngine = DesktopAudioEngine(
            authorizationStatusProvider: { .authorized },
            backendFactory: {
                let backend = SpyAudioCaptureBackend()
                backend.startError = NSError(domain: "com.apple.coreaudio.avfaudio", code: -10877)
                failedBackends.append(backend)
                return backend
            },
            retrySettleDelays: [0]
        )

        XCTAssertThrowsError(try failingEngine.start(targetSampleRate: 16_000, enablePlayback: false))
        XCTAssertEqual(failedBackends.count, 2)
        for backend in failedBackends {
            XCTAssertFalse(backend.isRunning)
            XCTAssertEqual(backend.resetCalls, 1)
        }
        XCTAssertFalse(failingEngine.isAudioEngineRunning)
        failingEngine.enqueuePlaybackPCM16(Data(repeating: 0x02, count: 320), sampleRate: 24_000)
        XCTAssertFalse(failingEngine.isAudioEngineRunning)
    }

    func testDesktopAudioEnginePermissionDeniedSkipsBackendAndRetry() {
        var backendCount = 0
        let engine = DesktopAudioEngine(
            authorizationStatusProvider: { .denied },
            backendFactory: {
                backendCount += 1
                return SpyAudioCaptureBackend()
            },
            retrySettleDelays: [0]
        )

        XCTAssertThrowsError(try engine.start(targetSampleRate: 16_000, enablePlayback: false)) { err in
            guard case SkydiveError.permissionDenied = err else {
                XCTFail("Expected permissionDenied, got \(err)")
                return
            }
        }
        XCTAssertEqual(backendCount, 0)
    }

    func testDesktopAudioEngineConfigurationChangeRebuildsActiveCaptureWithoutLeakingAfterStop() throws {
        var created: [SpyAudioCaptureBackend] = []
        let lock = NSLock()
        let engine = DesktopAudioEngine(
            authorizationStatusProvider: { .authorized },
            backendFactory: {
                let backend = SpyAudioCaptureBackend()
                lock.withLock { created.append(backend) }
                return backend
            },
            retrySettleDelays: [0]
        )

        try engine.start(targetSampleRate: 16_000, enablePlayback: false)
        let first = try XCTUnwrap(lock.withLock { created.first })

        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: first)

        let deadline = Date().addingTimeInterval(2.0)
        while lock.withLock({ created.count }) < 2 && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }

        let snapshot = lock.withLock { created }
        XCTAssertEqual(snapshot.count, 2, "Configuration change during active capture should rebuild backend")
        XCTAssertEqual(first.resetCalls, 1)
        XCTAssertTrue(engine.isAudioEngineRunning)

        engine.stop()
        XCTAssertFalse(engine.isAudioEngineRunning)
        XCTAssertEqual(snapshot[1].resetCalls, 1)
    }

    func testGlassNoticeActionDoesNotMisleadWithOpenSettingsWhenMicrophoneIsAlreadyAuthorized() {
        let grantedSnapshot = PermissionSnapshot(screenRecording: true, accessibility: true, microphone: true)
        let coreAudioMsg = "Couldn’t start microphone: The operation couldn’t be completed. (com.apple.coreaudio.avfaudio error -10868.)"

        let actionWhenAuthorized = GlassNoticeAction.infer(
            from: coreAudioMsg,
            microphoneStatus: .authorized,
            permissions: grantedSnapshot
        )
        XCTAssertEqual(actionWhenAuthorized, .retryVoice)
        XCTAssertNotEqual(actionWhenAuthorized, .permission(.microphone, title: "Open Settings"))

        XCTAssertEqual(
            GlassNoticeAction.infer(
                from: "Couldn't start voice: com.apple.coreaudio.avfaudio error -10877",
                microphoneStatus: .authorized,
                permissions: grantedSnapshot
            ),
            .retryVoice
        )
        XCTAssertEqual(
            GlassNoticeAction.infer(
                from: "No active microphone input device is available.",
                microphoneStatus: .authorized,
                permissions: grantedSnapshot
            ),
            .retryVoice
        )
        XCTAssertNil(
            GlassNoticeAction.infer(
                from: "Microphone is muted.",
                microphoneStatus: .authorized,
                permissions: grantedSnapshot
            )
        )
        XCTAssertNil(
            GlassNoticeAction.infer(
                from: "Allow microphone access to use voice.",
                microphoneStatus: .authorized,
                permissions: grantedSnapshot
            )
        )

        // When permission is genuinely missing, still offer Allow / Open Settings
        let deniedSnapshot = PermissionSnapshot(screenRecording: true, accessibility: true, microphone: false)
        XCTAssertEqual(
            GlassNoticeAction.infer(
                from: "Allow microphone access to use voice.",
                microphoneStatus: .denied,
                permissions: deniedSnapshot
            ),
            .permission(.microphone, title: "Open Settings")
        )
        XCTAssertEqual(
            GlassNoticeAction.infer(
                from: "Confirm macOS microphone access to start speaking…",
                microphoneStatus: .notDetermined,
                permissions: deniedSnapshot
            ),
            .permission(.microphone, title: "Allow")
        )

        // Screen Recording & Accessibility checks also respect already-granted snapshot
        XCTAssertNil(
            GlassNoticeAction.infer(
                from: "Accessibility context unavailable for background window.",
                microphoneStatus: .authorized,
                permissions: grantedSnapshot
            )
        )
        XCTAssertEqual(
            GlassNoticeAction.infer(
                from: "Allow Screen Recording to see your screen.",
                microphoneStatus: .authorized,
                permissions: PermissionSnapshot(screenRecording: false, accessibility: true, microphone: true)
            ),
            .permission(.screenRecording, title: "Open Settings")
        )

        // Settings deep links still work
        XCTAssertEqual(
            GlassNoticeAction.infer(
                from: "Add an API key for OpenAI in Settings → Providers.",
                microphoneStatus: .authorized,
                permissions: grantedSnapshot
            ),
            .appSettings(section: "Providers")
        )
        XCTAssertEqual(
            GlassNoticeAction.infer(
                from: "Enable Local Qwen3-ASR Voice in Settings → Local Mac, or choose a Realtime voice model.",
                microphoneStatus: .authorized,
                permissions: grantedSnapshot
            ),
            .appSettings(section: "Local Mac")
        )
        XCTAssertEqual(
            GlassNoticeAction.infer(
                from: "Microphone disconnected. Connect a microphone or select one in macOS Sound settings.",
                microphoneStatus: .authorized,
                permissions: grantedSnapshot
            ),
            .retryVoice
        )
        XCTAssertNil(
            GlassNoticeAction.infer(
                from: "Open System Settings → Sound to pick a device.",
                microphoneStatus: .authorized,
                permissions: grantedSnapshot
            )
        )
    }

    func testDesktopAudioEngineFailsFastWhenNoDefaultInputDeviceAvailable() {
        var backendCount = 0
        let engine = DesktopAudioEngine(
            authorizationStatusProvider: { .authorized },
            defaultInputAvailabilityProvider: { false },
            backendFactory: {
                backendCount += 1
                return SpyAudioCaptureBackend()
            },
            retrySettleDelays: [0, 0]
        )

        XCTAssertThrowsError(try engine.start(targetSampleRate: 16_000, enablePlayback: false)) { err in
            guard case SkydiveError.apple(let msg, _) = err else {
                XCTFail("Expected SkydiveError.apple, got \(err)")
                return
            }
            XCTAssertTrue(msg.localizedCaseInsensitiveContains("no active microphone"), "Unexpected message: \(msg)")
        }
        XCTAssertEqual(backendCount, 0, "Must never instantiate an AVAudioEngine when CoreAudio reports no default input device")
        XCTAssertFalse(engine.isAudioEngineRunning)
    }

    func testDesktopAudioEngineEmitsDisconnectErrorWhenDefaultInputDisappearsOnConfigChange() throws {
        var created: [SpyAudioCaptureBackend] = []
        let stateLock = NSLock()
        var hasDefaultInput = true
        var receivedError: Error?

        let engine = DesktopAudioEngine(
            authorizationStatusProvider: { .authorized },
            defaultInputAvailabilityProvider: { stateLock.withLock { hasDefaultInput } },
            backendFactory: {
                let backend = SpyAudioCaptureBackend()
                stateLock.withLock { created.append(backend) }
                return backend
            },
            retrySettleDelays: [0]
        )
        engine.onAudioError = { err in
            stateLock.withLock { receivedError = err }
        }

        try engine.start(targetSampleRate: 16_000, enablePlayback: false)
        let first = try XCTUnwrap(stateLock.withLock { created.first })

        stateLock.withLock { hasDefaultInput = false }
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: first)

        let deadline = Date().addingTimeInterval(2.0)
        while stateLock.withLock({ receivedError == nil }) && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }

        let err = try XCTUnwrap(stateLock.withLock { receivedError })
        XCTAssertTrue(err.localizedDescription.localizedCaseInsensitiveContains("disconnected"), "Unexpected error: \(err)")
        XCTAssertFalse(engine.isAudioEngineRunning)
        XCTAssertEqual(stateLock.withLock { created.count }, 1)
    }

    func testDesktopAudioEngineRealHardwareCaptureMultipleRestartsWithChimes() throws {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            throw XCTSkip("Microphone permission not authorized in test runner")
        }

        // 1. Verify default-device guard when this host currently has no system default input device
        if DesktopAudioEngine.systemDefaultInputDevice() == nil {
            let defaultEngine = DesktopAudioEngine()
            XCTAssertThrowsError(try defaultEngine.start(targetSampleRate: 16_000, enablePlayback: false)) { err in
                guard case SkydiveError.apple(let msg, _) = err else {
                    XCTFail("Expected clean no-active-microphone error instead of raw CoreAudio error, got: \(err)")
                    return
                }
                XCTAssertTrue(msg.localizedCaseInsensitiveContains("no active microphone"), "Unexpected message: \(msg)")
            }
        }

        // 2. Real hardware capture verification across 6 consecutive start/stop cycles + output chimes
        let targetInfo: DefaultAudioInputDeviceInfo
        if let sysDefault = DesktopAudioEngine.systemDefaultInputDevice() {
            targetInfo = sysDefault
        } else if let fallbackDevice = AVCaptureDevice.default(for: .audio) {
            targetInfo = DefaultAudioInputDeviceInfo(
                deviceID: 0,
                uid: fallbackDevice.uniqueID,
                name: fallbackDevice.localizedName,
                channelCount: 1,
                nominalSampleRate: 48_000
            )
        } else {
            throw XCTSkip("No CoreAudio / AVCapture audio input devices available on this machine")
        }

        let engine = DesktopAudioEngine(
            authorizationStatusProvider: { .authorized },
            defaultInputAvailabilityProvider: { true },
            backendFactory: {
                guard let backend = AVCaptureAudioCaptureBackend(deviceInfo: targetInfo) else {
                    fatalError("Failed to create AVCaptureAudioCaptureBackend for \(targetInfo.uid)")
                }
                return backend
            },
            retrySettleDelays: [0.12]
        )

        func playShortOutputChime() throws {
            let chimeEngine = AVAudioEngine()
            let player = AVAudioPlayerNode()
            let fmt = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
            chimeEngine.attach(player)
            chimeEngine.connect(player, to: chimeEngine.mainMixerNode, format: fmt)
            chimeEngine.prepare()
            try chimeEngine.start()
            let buf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 2205))
            buf.frameLength = 2205
            player.play()
            player.scheduleBuffer(buf)
            Thread.sleep(forTimeInterval: 0.04)
            player.stop()
            chimeEngine.stop()
            chimeEngine.reset()
        }

        let countLock = NSLock()
        var pcmChunks = 0
        var pcmBytes = 0
        engine.onPCM16ChunkWithVAD = { data, _, _ in
            countLock.withLock {
                pcmChunks += 1
                pcmBytes += data.count
            }
        }

        // 5 consecutive Local Qwen3-ASR cycles (16kHz, playback off) + 1 Realtime cycle (24kHz, playback on)
        let cycles: [(rate: Double, playback: Bool)] = [
            (16_000, false),
            (16_000, false),
            (16_000, false),
            (16_000, false),
            (16_000, false),
            (24_000, true),
        ]

        for (index, cycle) in cycles.enumerated() {
            countLock.withLock {
                pcmChunks = 0
                pcmBytes = 0
            }
            try engine.start(targetSampleRate: cycle.rate, enablePlayback: cycle.playback)
            XCTAssertTrue(engine.isAudioEngineRunning, "Cycle \(index + 1) should be running")
            try playShortOutputChime()
            Thread.sleep(forTimeInterval: 0.18)
            engine.stop()
            XCTAssertFalse(engine.isAudioEngineRunning, "Cycle \(index + 1) should be stopped cleanly")
            try playShortOutputChime()

            let (chunks, bytes) = countLock.withLock { (pcmChunks, pcmBytes) }
            XCTAssertGreaterThan(chunks, 0, "Cycle \(index + 1) should deliver real PCM16 chunks")
            XCTAssertGreaterThan(bytes, 0, "Cycle \(index + 1) should deliver non-empty PCM16 audio")
        }
    }

    func testMicrophoneMeterRejectsTypingTransientsAndPhysicalKeystrokes() throws {
        // Match real AirPods 24kHz / 480-frame (20ms) AVCaptureAudioDataOutput buffers
        let fmt = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false))
        func makeToneBuffer(amplitude: Float) throws -> AVAudioPCMBuffer {
            let buf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 480))
            buf.frameLength = 480
            if let ch = buf.floatChannelData?[0] {
                for i in 0..<480 {
                    ch[i] = sinf(Float(i) * 0.22) * amplitude
                }
            }
            return buf
        }

        let meter = MicrophoneMeter(preset: .standard)
        let quiet = try makeToneBuffer(amplitude: 0.003)
        let keyClick = try makeToneBuffer(amplitude: 0.042) // ~0.030 RMS transient
        let speech = try makeToneBuffer(amplitude: 0.045)   // ~0.032 RMS sustained voice

        var t: TimeInterval = 100.0

        // 1. Acoustic-only (no PhysicalInputMonitor): isolated 20ms keyclicks every 140ms must NOT trigger VAD
        for _ in 0..<12 {
            XCTAssertFalse(meter.process(buffer: keyClick, now: t).isSpeaking, "Single 20ms click must not trigger speaking")
            t += 0.02
            for _ in 0..<6 {
                XCTAssertFalse(meter.process(buffer: quiet, now: t).isSpeaking)
                t += 0.02
            }
        }

        // 2. Active physical typing (PhysicalInputMonitor keyDown + loud 40ms mechanical key bursts): must NOT trigger VAD
        for _ in 0..<10 {
            meter.notifyPhysicalKeystroke(at: t)
            for _ in 0..<2 {
                XCTAssertFalse(meter.process(buffer: keyClick, now: t).isSpeaking, "Physical keystroke burst must be suppressed")
                t += 0.02
            }
            for _ in 0..<4 {
                XCTAssertFalse(meter.process(buffer: quiet, now: t).isSpeaking)
                t += 0.02
            }
        }

        // 3. After typing stops (> 280ms later), real sustained indoor AirPods speech triggers cleanly within ~100ms
        t += 0.35
        var speechTriggered = false
        for _ in 0..<6 {
            if meter.process(buffer: speech, now: t).isSpeaking {
                speechTriggered = true
                break
            }
            t += 0.02
        }
        XCTAssertTrue(speechTriggered, "Real sustained speech after typing must still trigger VAD promptly")
    }

    func testMicrophoneMeterRecoversFromStartupSilenceAndAmbientHissWithout30sLockup() throws {
        let fmt = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false))
        func makeToneBuffer(amplitude: Float) throws -> AVAudioPCMBuffer {
            let buf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 480))
            buf.frameLength = 480
            if let ch = buf.floatChannelData?[0] {
                for i in 0..<480 {
                    ch[i] = sinf(Float(i) * 0.18) * amplitude
                }
            }
            return buf
        }

        let meter = MicrophoneMeter(preset: .standard)
        let zeros = try makeToneBuffer(amplitude: 0.0)
        let ambientHiss = try makeToneBuffer(amplitude: 0.0085) // ~0.006 RMS steady AirPods ambient hiss
        let voice = try makeToneBuffer(amplitude: 0.14)         // ~0.10 RMS speech
        let quietRoom = try makeToneBuffer(amplitude: 0.0025)

        var t: TimeInterval = 200.0

        // AirPods startup silence (200ms of zeros) must not pin noiseFloor to 0
        for _ in 0..<10 {
            _ = meter.process(buffer: zeros, now: t)
            t += 0.02
        }

        // User speaks for 600ms
        var spoke = false
        for _ in 0..<30 {
            if meter.process(buffer: voice, now: t).isSpeaking { spoke = true }
            t += 0.02
        }
        XCTAssertTrue(spoke)

        // User stops speaking in a quiet room -> must release within <= 180ms (9 frames @ 20ms)
        var framesToRelease = 0
        for frame in 1...15 {
            if !meter.process(buffer: quietRoom, now: t).isSpeaking {
                framesToRelease = frame
                break
            }
            t += 0.02
        }
        XCTAssertGreaterThan(framesToRelease, 0, "Expected VAD to release after speech stops")
        XCTAssertLessThanOrEqual(framesToRelease, 9, "Release tail must stay <= 180ms (was \(framesToRelease * 20)ms)")

        // User speaks again, then leaves steady AirPods ambient hiss (~0.006 RMS) -> must NOT lock for 30s
        for _ in 0..<15 {
            _ = meter.process(buffer: voice, now: t)
            t += 0.02
        }
        var releasedInHiss = false
        for _ in 0..<150 { // 3.0s max
            if !meter.process(buffer: ambientHiss, now: t).isSpeaking {
                releasedInHiss = true
                break
            }
            t += 0.02
        }
        XCTAssertTrue(releasedInHiss, "Steady AirPods ambient hiss must never lock speaking=true for 30s")
    }

    func testVoiceUtteranceAccumulatorRejectsShortClicksIgnoresStraySilenceBlipsAndTrimsTail() {
        let vad = VoiceUtteranceAccumulator(sampleRate: 16_000, silenceCommitMs: 600)
        // 20ms PCM16 @ 16kHz = 640 bytes
        let chunk20ms = Data(repeating: 0x11, count: 640)

        // 1. Pre-roll (350ms) + 60ms short click + 800ms silence -> must return nil (NOT commit click!)
        for _ in 0..<20 {
            XCTAssertNil(vad.append(pcm16Chunk: chunk20ms, isSpeaking: false))
        }
        for _ in 0..<3 { // 60ms < 220ms minActiveSpeechMs
            XCTAssertNil(vad.append(pcm16Chunk: chunk20ms, isSpeaking: true))
        }
        for _ in 0..<40 {
            XCTAssertNil(vad.append(pcm16Chunk: chunk20ms, isSpeaking: false), "Short non-speech transient must not emit utterance")
        }

        // 2. Real speech (600ms) + 300ms silence + 1 stray 20ms click + 320ms silence -> commits promptly & trims tail
        for _ in 0..<18 {
            XCTAssertNil(vad.append(pcm16Chunk: chunk20ms, isSpeaking: false)) // pre-roll
        }
        for _ in 0..<30 { // 600ms speech
            XCTAssertNil(vad.append(pcm16Chunk: chunk20ms, isSpeaking: true))
        }
        for _ in 0..<15 { // 300ms silence
            XCTAssertNil(vad.append(pcm16Chunk: chunk20ms, isSpeaking: false))
        }
        // Single 20ms stray click must NOT wipe the 300ms silence progress
        XCTAssertNil(vad.append(pcm16Chunk: chunk20ms, isSpeaking: true))

        var emitted: Data?
        var extraSilenceChunks = 0
        for _ in 0..<20 { // should commit around 15 more chunks (300ms), NOT 30 chunks (600ms)
            extraSilenceChunks += 1
            if let out = vad.append(pcm16Chunk: chunk20ms, isSpeaking: false) {
                emitted = out
                break
            }
        }
        XCTAssertNotNil(emitted, "Utterance should commit without being stalled by a 20ms stray blip")
        XCTAssertLessThanOrEqual(extraSilenceChunks, 16, "Stray 20ms blip must not reset silence timer")
        // Verify trailing silence was trimmed (350ms preRoll + 600ms speech + ~180ms tail = ~1130ms = ~36,160 B,
        // whereas untrimmed would be 350+600+620 = 1570ms = 50,240 B)
        XCTAssertLessThan(emitted?.count ?? 0, 42_000, "Excess trailing silence should be trimmed before ASR upload")
        XCTAssertGreaterThan(emitted?.count ?? 0, 30_000, "Pre-roll + speech + short tail should remain intact")

        // 3. Real mid-sentence pause (240ms silence) followed by continued speech (200ms) keeps everything in one utterance
        for _ in 0..<20 { // 400ms speech part 1
            XCTAssertNil(vad.append(pcm16Chunk: chunk20ms, isSpeaking: true))
        }
        for _ in 0..<12 { // 240ms pause
            XCTAssertNil(vad.append(pcm16Chunk: chunk20ms, isSpeaking: false))
        }
        for _ in 0..<10 { // 200ms speech part 2 (>= 80ms resume confirm)
            XCTAssertNil(vad.append(pcm16Chunk: chunk20ms, isSpeaking: true))
        }
        // After resuming, 200ms silence must NOT commit prematurely (timer was properly reset)
        for _ in 0..<10 {
            XCTAssertNil(vad.append(pcm16Chunk: chunk20ms, isSpeaking: false))
        }
        var combined: Data?
        for _ in 0..<25 {
            if let out = vad.append(pcm16Chunk: chunk20ms, isSpeaking: false) {
                combined = out
                break
            }
        }
        XCTAssertNotNil(combined, "Continued speech after a brief pause must emit as one combined utterance")
    }

    @MainActor
    func testDesktopAudioEngineStartAsyncRunsOffMainThreadAndDoesNotBlockMainActor() async throws {
        let stateLock = NSLock()
        var createdBackend: SpyAudioCaptureBackend?
        let engine = DesktopAudioEngine(
            authorizationStatusProvider: { .authorized },
            defaultInputAvailabilityProvider: { true },
            backendFactory: {
                let backend = SpyAudioCaptureBackend()
                backend.startDelaySeconds = 0.18
                stateLock.withLock { createdBackend = backend }
                return backend
            },
            retrySettleDelays: [0]
        )

        var mainActorTicks = 0
        let startTask = Task { @MainActor in
            try await engine.startAsync(targetSampleRate: 16_000, enablePlayback: false)
        }

        // MainActor must stay completely free to render UI while startAsync is running in background
        for _ in 0..<5 {
            try await Task.sleep(for: .milliseconds(25))
            mainActorTicks += 1
        }
        XCTAssertEqual(mainActorTicks, 5)

        try await startTask.value
        let backend = try XCTUnwrap(stateLock.withLock { createdBackend })
        XCTAssertEqual(backend.startRanOnMainThread, false, "AVCaptureSession / audio backend start() must never run on the main thread")
        XCTAssertTrue(engine.isAudioEngineRunning)

        engine.stopAsync()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(engine.isAudioEngineRunning)
    }

    @MainActor
    func testDesktopAudioEngineStopAsyncCancelsInFlightStartAndTearsDownCleanly() async throws {
        let stateLock = NSLock()
        var createdBackend: SpyAudioCaptureBackend?
        var enteredCont: CheckedContinuation<Void, Never>?
        var didEnter = false

        let engine = DesktopAudioEngine(
            authorizationStatusProvider: { .authorized },
            defaultInputAvailabilityProvider: { true },
            backendFactory: {
                let backend = SpyAudioCaptureBackend()
                backend.startDelaySeconds = 0.18
                backend.onStartEntered = {
                    let cont = stateLock.withLock { () -> CheckedContinuation<Void, Never>? in
                        didEnter = true
                        let c = enteredCont
                        enteredCont = nil
                        return c
                    }
                    cont?.resume()
                }
                stateLock.withLock { createdBackend = backend }
                return backend
            },
            retrySettleDelays: [0]
        )

        let startTask = Task { () -> Error? in
            do {
                try await engine.startAsync(targetSampleRate: 16_000, enablePlayback: false)
                return nil
            } catch {
                return error
            }
        }

        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let alreadyEntered = stateLock.withLock { () -> Bool in
                if didEnter { return true }
                enteredCont = cont
                return false
            }
            if alreadyEntered {
                cont.resume()
            }
        }

        // Calling stopAsync() on MainActor while start() is mid-flight must return immediately (< 30ms)
        let t0 = CFAbsoluteTimeGetCurrent()
        engine.stopAsync()
        let stopElapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        XCTAssertLessThan(stopElapsedMs, 30.0, "stopAsync() must not block MainActor waiting for in-flight start()")

        let resultError = await startTask.value
        XCTAssertTrue(resultError is CancellationError, "Expected CancellationError for cancelled in-flight start, got: \(String(describing: resultError))")

        let backend = try XCTUnwrap(stateLock.withLock { createdBackend })
        XCTAssertFalse(backend.isRunning)
        XCTAssertGreaterThanOrEqual(backend.resetCalls, 1, "Cancelled in-flight backend must be torn down and reset")
        XCTAssertFalse(engine.isAudioEngineRunning)
    }

    @MainActor
    func testDesktopAudioEngineRapidStartStopStartAsyncKeepsLatestSessionRunning() async throws {
        let stateLock = NSLock()
        var created: [SpyAudioCaptureBackend] = []
        var firstEnteredCont: CheckedContinuation<Void, Never>?
        var didFirstEnter = false

        let engine = DesktopAudioEngine(
            authorizationStatusProvider: { .authorized },
            defaultInputAvailabilityProvider: { true },
            backendFactory: {
                let backend = SpyAudioCaptureBackend()
                let idx = stateLock.withLock { () -> Int in
                    created.append(backend)
                    return created.count
                }
                if idx == 1 {
                    backend.startDelaySeconds = 0.14
                    backend.onStartEntered = {
                        let cont = stateLock.withLock { () -> CheckedContinuation<Void, Never>? in
                            didFirstEnter = true
                            let c = firstEnteredCont
                            firstEnteredCont = nil
                            return c
                        }
                        cont?.resume()
                    }
                }
                return backend
            },
            retrySettleDelays: [0]
        )

        let firstTask = Task {
            try? await engine.startAsync(targetSampleRate: 16_000, enablePlayback: false)
        }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let already = stateLock.withLock { () -> Bool in
                if didFirstEnter { return true }
                firstEnteredCont = cont
                return false
            }
            if already {
                cont.resume()
            }
        }

        // Rapidly cancel #1 and immediately start #2
        engine.stopAsync()
        try await engine.startAsync(targetSampleRate: 16_000, enablePlayback: false)
        _ = await firstTask.value

        let snapshot = stateLock.withLock { created }
        XCTAssertEqual(snapshot.count, 2)
        XCTAssertFalse(snapshot[0].isRunning, "First cancelled session must remain stopped")
        XCTAssertGreaterThanOrEqual(snapshot[0].resetCalls, 1)
        XCTAssertTrue(snapshot[1].isRunning, "Second active session must stay running")
        XCTAssertTrue(engine.isAudioEngineRunning)

        engine.stopAsync()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(engine.isAudioEngineRunning)
    }

    // MARK: - Gemini R1 Review Regression Tests (BLOCKER 1, BLOCKER 2, SUSPECT 1-3)

    func testOutputPlaybackControllerPlayAndScheduleSafelyHandleStoppedEngineAndStartFailure() throws {
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false))
        let pcmBuffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 240))
        pcmBuffer.frameLength = 240

        // 1) Engine start throws CoreAudio error while engine is stopped -> throws Swift error, never ObjC crashes
        var startAttempts = 0
        let failingController = OutputPlaybackController(startEngineHook: { _ in
            startAttempts += 1
            throw NSError(domain: NSOSStatusErrorDomain, code: -10868, userInfo: nil)
        })
        failingController.configure(format: format)
        XCTAssertFalse(failingController.isEngineRunning)
        XCTAssertFalse(failingController.isPlaybackActive)

        XCTAssertThrowsError(try failingController.play()) { error in
            XCTAssertEqual((error as NSError).code, -10868)
        }
        XCTAssertThrowsError(try failingController.scheduleBuffer(pcmBuffer)) { error in
            XCTAssertEqual((error as NSError).code, -10868)
        }
        XCTAssertEqual(startAttempts, 2)
        XCTAssertFalse(failingController.isPlaybackActive)
        failingController.stop()
        failingController.reset()

        // 2) Engine start hook returns without actually running engine -> still guarded before playerNode.play()
        let noopController = OutputPlaybackController(startEngineHook: { _ in })
        noopController.configure(format: format)
        XCTAssertThrowsError(try noopController.play())
        XCTAssertThrowsError(try noopController.scheduleBuffer(pcmBuffer))
        XCTAssertFalse(noopController.isPlaybackActive)
        noopController.reset()

        // 3) Real AVAudioEngine path: stopped engine restarted safely on play() and after stopEngineOnlyForTesting()
        let realController = OutputPlaybackController()
        realController.configure(format: format)
        XCTAssertFalse(realController.isEngineRunning)
        XCTAssertFalse(realController.isPlaybackActive)

        do {
            try realController.play()
            XCTAssertTrue(realController.isEngineRunning)
            XCTAssertTrue(realController.isPlaybackActive)

            // Simulate macOS output route change stopping playbackEngine while captureSession stays running
            realController.stopEngineOnlyForTesting()
            XCTAssertFalse(realController.isEngineRunning)
            XCTAssertFalse(realController.isPlaybackActive)

            try realController.play()
            XCTAssertTrue(realController.isEngineRunning)
            XCTAssertTrue(realController.isPlaybackActive)
            try realController.scheduleBuffer(pcmBuffer)
        } catch {
            // Headless CI runners without an audio output device may fail engine.start() with a Swift error;
            // the critical invariant is that play()/scheduleBuffer() throw cleanly rather than crashing with
            // NSInternalInconsistencyException (_engine->IsRunning()).
            XCTAssertFalse(realController.isPlaybackActive)
        }
        realController.stop()
        realController.reset()
    }

    func testAVCaptureAudioCaptureBackendPlayAfterPlaybackEngineStopDoesNotCrash() throws {
        guard let deviceInfo = DesktopAudioEngine.systemDefaultInputDevice(),
              let backend = AVCaptureAudioCaptureBackend(deviceInfo: deviceInfo) else {
            return
        }
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false))
        let pcmBuffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 240))
        pcmBuffer.frameLength = 240

        backend.configurePlayback(format: format)
        backend.stopPlaybackEngineForTesting()
        XCTAssertFalse(backend.isPlaybackActive)

        // Calling play() and schedulePlaybackBuffer() while playbackEngine is stopped must never throw an ObjC exception
        do {
            try backend.play()
            XCTAssertTrue(backend.isPlaybackActive)
            backend.stopPlaybackEngineForTesting()
            XCTAssertFalse(backend.isPlaybackActive)
            try backend.schedulePlaybackBuffer(pcmBuffer)
        } catch {
            XCTAssertFalse(backend.isPlaybackActive)
        }
        backend.stop()
        backend.reset()
    }

    func testDesktopAudioEnginePlaybackErrorOnStoppedPlaybackEngineDoesNotKillActiveCapture() throws {
        let backend = SpyAudioCaptureBackend()
        let engine = DesktopAudioEngine(
            authorizationStatusProvider: { .authorized },
            backendFactory: { backend },
            retrySettleDelays: [0]
        )

        var receivedErrors: [(Error, UInt64)] = []
        engine.onAudioErrorWithGeneration = { error, generation in
            receivedErrors.append((error, generation))
        }

        try engine.start(targetSampleRate: 24_000, enablePlayback: true)
        XCTAssertTrue(engine.isCapturingActive)
        XCTAssertTrue(backend.isPlaybackActive)

        // Simulate output-only playbackEngine stopping while microphone capture remains running
        backend.isPlaybackActive = false
        backend.playError = NSError(domain: NSOSStatusErrorDomain, code: -10868, userInfo: nil)

        let pcm16 = Data(repeating: 0x10, count: 480)
        engine.enqueuePlaybackPCM16(pcm16, sampleRate: 24_000)
        engine.interruptPlayback()

        XCTAssertEqual(receivedErrors.count, 2)
        XCTAssertTrue(engine.isLifecycleGenerationCurrent(receivedErrors[0].1))
        XCTAssertTrue(engine.isCapturingActive, "Output-only playback failure must not kill active microphone capture")
        XCTAssertTrue(engine.isAudioEngineRunning)

        engine.stop()
    }

    func testVoiceStartLifecyclePolicyStaleCompletionNeverStopsNewVoiceSessionAndHandlesCancellation() {
        // Active matching generation proceeds normally
        XCTAssertEqual(
            VoiceStartLifecyclePolicy.completionDisposition(
                isGenerationCurrent: true,
                isVoiceActive: true,
                matchesExpectedMode: true
            ),
            .proceed
        )

        // Stale completion after a newer voice session has already started MUST NOT call stopAsync()
        XCTAssertEqual(
            VoiceStartLifecyclePolicy.completionDisposition(
                isGenerationCurrent: false,
                isVoiceActive: true,
                matchesExpectedMode: true
            ),
            .ignoreWithoutStoppingAudio
        )

        // Mode switch (e.g. Local -> Realtime while voice is active) MUST NOT call stopAsync()
        XCTAssertEqual(
            VoiceStartLifecyclePolicy.completionDisposition(
                isGenerationCurrent: true,
                isVoiceActive: true,
                matchesExpectedMode: false
            ),
            .ignoreWithoutStoppingAudio
        )

        // Stale completion after voice was explicitly stopped stops residual audio safely
        XCTAssertEqual(
            VoiceStartLifecyclePolicy.completionDisposition(
                isGenerationCurrent: false,
                isVoiceActive: false,
                matchesExpectedMode: true
            ),
            .stopAudioAndIgnore
        )

        // Cancellation on superseded generation is ignored so the newer session keeps starting
        XCTAssertEqual(
            VoiceStartLifecyclePolicy.cancellationDisposition(
                isGenerationCurrent: false,
                isVoiceActive: true,
                matchesExpectedMode: true
            ),
            .ignore
        )

        // Cancellation on the active generation resets UI state instead of wedging in "Starting mic…"
        XCTAssertEqual(
            VoiceStartLifecyclePolicy.cancellationDisposition(
                isGenerationCurrent: true,
                isVoiceActive: true,
                matchesExpectedMode: true
            ),
            .resetCurrentVoiceSession
        )
    }

    @MainActor
    func testStaleStartAsyncCompletionRaceDoesNotKillNewSessionOrWedgeUIState() async throws {
        let stateLock = NSLock()
        var created: [SpyAudioCaptureBackend] = []
        let engine = DesktopAudioEngine(
            authorizationStatusProvider: { .authorized },
            defaultInputAvailabilityProvider: { true },
            backendFactory: {
                let backend = SpyAudioCaptureBackend()
                stateLock.withLock { created.append(backend) }
                return backend
            },
            retrySettleDelays: [0]
        )

        var voiceGeneration: UInt64 = 0
        var isVoiceActive = false
        var uiHeadline = "Idle"

        // Attempt #1 starts and finishes audioEngine.startAsync()
        voiceGeneration &+= 1
        let gen1 = voiceGeneration
        isVoiceActive = true
        uiHeadline = "Starting mic…"
        try await engine.startAsync(targetSampleRate: 16_000, enablePlayback: false)

        // Before Attempt #1's post-await continuation runs on MainActor, user stops and starts Attempt #2
        voiceGeneration &+= 1
        isVoiceActive = false
        engine.stopAsync()

        voiceGeneration &+= 1
        let gen2 = voiceGeneration
        isVoiceActive = true
        uiHeadline = "Starting mic…"

        let secondStartTask = Task { @MainActor in
            do {
                try await engine.startAsync(targetSampleRate: 16_000, enablePlayback: false)
                switch VoiceStartLifecyclePolicy.completionDisposition(
                    isGenerationCurrent: voiceGeneration == gen2,
                    isVoiceActive: isVoiceActive,
                    matchesExpectedMode: true
                ) {
                case .proceed:
                    uiHeadline = "Listening"
                case .stopAudioAndIgnore:
                    engine.stopAsync()
                case .ignoreWithoutStoppingAudio:
                    break
                }
            } catch is CancellationError {
                if VoiceStartLifecyclePolicy.cancellationDisposition(
                    isGenerationCurrent: voiceGeneration == gen2,
                    isVoiceActive: isVoiceActive,
                    matchesExpectedMode: true
                ) == .resetCurrentVoiceSession {
                    isVoiceActive = false
                    uiHeadline = "Idle"
                }
            }
        }

        // Now Attempt #1's stale post-await handler executes on MainActor
        switch VoiceStartLifecyclePolicy.completionDisposition(
            isGenerationCurrent: voiceGeneration == gen1,
            isVoiceActive: isVoiceActive,
            matchesExpectedMode: true
        ) {
        case .proceed:
            XCTFail("Stale generation must not proceed")
        case .stopAudioAndIgnore:
            XCTFail("Stale generation must NOT call stopAsync() while Attempt #2 is active")
            engine.stopAsync()
        case .ignoreWithoutStoppingAudio:
            break
        }

        try await secondStartTask.value

        XCTAssertEqual(uiHeadline, "Listening", "New session must transition to Listening rather than wedging on Starting mic…")
        XCTAssertTrue(isVoiceActive)
        XCTAssertTrue(engine.isCapturingActive)
        XCTAssertTrue(engine.isAudioEngineRunning)

        let backends = stateLock.withLock { created }
        XCTAssertEqual(backends.count, 2)
        XCTAssertFalse(backends[0].isRunning)
        XCTAssertTrue(backends[1].isRunning)

        engine.stopAsync()
        try await Task.sleep(for: .milliseconds(50))
    }

    func testDesktopAudioEngineRecoversAcrossThreeOrMoreConsecutiveConfigChangesAndDeduplicates() throws {
        let stateLock = NSLock()
        var created: [SpyAudioCaptureBackend] = []
        var hasInput = true

        let engine = DesktopAudioEngine(
            authorizationStatusProvider: { .authorized },
            defaultInputAvailabilityProvider: { stateLock.withLock { hasInput } },
            backendFactory: {
                let backend = SpyAudioCaptureBackend()
                stateLock.withLock { created.append(backend) }
                return backend
            },
            retrySettleDelays: [0]
        )

        var disconnectErrors: [(Error, UInt64)] = []
        let disconnectExpectation = expectation(description: "Disconnect after 4 recoveries still reports error")
        engine.onAudioErrorWithGeneration = { error, gen in
            stateLock.withLock { disconnectErrors.append((error, gen)) }
            disconnectExpectation.fulfill()
        }

        try engine.start(targetSampleRate: 16_000, enablePlayback: false)
        XCTAssertEqual(stateLock.withLock { created.count }, 1)

        // Fire 4 consecutive device switches (previously the 3rd switch was silently ignored)
        for step in 1...4 {
            let currentBackend = try XCTUnwrap(stateLock.withLock { created.last })
            NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: currentBackend)
            if step == 1 {
                // Duplicate notification for the same capture generation must be deduplicated
                NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: currentBackend)
            }
            let deadline = Date().addingTimeInterval(1.0)
            while stateLock.withLock({ created.count }) < step + 1 && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.01)
            }
            XCTAssertEqual(stateLock.withLock { created.count }, step + 1, "Config change #\(step) should rebuild backend")
            XCTAssertTrue(engine.isAudioEngineRunning)
            XCTAssertTrue(engine.isCapturingActive)
        }

        // 5th event disconnects microphone -> must still be handled and report error cleanly
        stateLock.withLock { hasInput = false }
        let fifthBackend = try XCTUnwrap(stateLock.withLock { created.last })
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: fifthBackend)

        wait(for: [disconnectExpectation], timeout: 1.5)
        let errs = stateLock.withLock { disconnectErrors }
        XCTAssertEqual(errs.count, 1)
        XCTAssertTrue(engine.isLifecycleGenerationCurrent(errs[0].1))
        XCTAssertFalse(engine.isCapturingActive)
        XCTAssertFalse(engine.isAudioEngineRunning)
    }

    @MainActor
    func testStopAsyncTeardownDoesNotDestroySubsequentSynchronousStart() async throws {
        let stateLock = NSLock()
        var created: [SpyAudioCaptureBackend] = []
        var firstEnteredCont: CheckedContinuation<Void, Never>?
        var didFirstEnter = false

        let engine = DesktopAudioEngine(
            authorizationStatusProvider: { .authorized },
            defaultInputAvailabilityProvider: { true },
            backendFactory: {
                let backend = SpyAudioCaptureBackend()
                let idx = stateLock.withLock { () -> Int in
                    created.append(backend)
                    return created.count
                }
                if idx == 1 {
                    backend.startDelaySeconds = 0.08
                    backend.onStartEntered = {
                        let cont = stateLock.withLock { () -> CheckedContinuation<Void, Never>? in
                            didFirstEnter = true
                            let c = firstEnteredCont
                            firstEnteredCont = nil
                            return c
                        }
                        cont?.resume()
                    }
                }
                return backend
            },
            retrySettleDelays: [0]
        )

        let firstTask = Task {
            try? await engine.startAsync(targetSampleRate: 16_000, enablePlayback: false)
        }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let already = stateLock.withLock { () -> Bool in
                if didFirstEnter { return true }
                firstEnteredCont = cont
                return false
            }
            if already {
                cont.resume()
            }
        }

        // Queue stopAsync() behind the in-flight startAsync() on audioLifecycleQueue, then immediately
        // call synchronous start() so backend #2 starts before stopAsync()'s queued closure runs.
        engine.stopAsync()
        try engine.start(targetSampleRate: 16_000, enablePlayback: false)
        _ = await firstTask.value

        // Allow stopAsync()'s queued closure on audioLifecycleQueue to execute
        try await Task.sleep(for: .milliseconds(120))

        let backends = stateLock.withLock { created }
        XCTAssertEqual(backends.count, 2)
        XCTAssertFalse(backends[0].isRunning)
        XCTAssertTrue(backends[1].isRunning, "Queued stopAsync() teardown must not tear down newer synchronous start()")
        XCTAssertEqual(backends[1].stopCalls, 0)
        XCTAssertEqual(backends[1].resetCalls, 0)
        XCTAssertTrue(engine.isCapturingActive)
        XCTAssertTrue(engine.isAudioEngineRunning)

        engine.stop()
    }

    @MainActor
    func testOnAudioErrorWithGenerationRejectsStaleSessionAndDoesNotBlockMainActorDuringStartAsync() async throws {
        let stateLock = NSLock()
        var created: [SpyAudioCaptureBackend] = []
        var hasInput = true
        var secondEnteredCont: CheckedContinuation<Void, Never>?
        var didSecondEnter = false

        let engine = DesktopAudioEngine(
            authorizationStatusProvider: { .authorized },
            defaultInputAvailabilityProvider: { stateLock.withLock { hasInput } },
            backendFactory: {
                let backend = SpyAudioCaptureBackend()
                let idx = stateLock.withLock { () -> Int in
                    created.append(backend)
                    return created.count
                }
                if idx == 2 {
                    backend.startDelaySeconds = 0.22
                    backend.onStartEntered = {
                        let cont = stateLock.withLock { () -> CheckedContinuation<Void, Never>? in
                            didSecondEnter = true
                            let c = secondEnteredCont
                            secondEnteredCont = nil
                            return c
                        }
                        cont?.resume()
                    }
                }
                return backend
            },
            retrySettleDelays: [0]
        )

        var capturedStaleErrorGen: UInt64?
        let errorExpectation = expectation(description: "Session #1 emits generation-scoped disconnect error")
        engine.onAudioErrorWithGeneration = { _, gen in
            stateLock.withLock { capturedStaleErrorGen = gen }
            errorExpectation.fulfill()
        }

        // Session #1 starts and disconnects
        try await engine.startAsync(targetSampleRate: 16_000, enablePlayback: false)
        stateLock.withLock { hasInput = false }
        let firstBackend = try XCTUnwrap(stateLock.withLock { created.first })
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: firstBackend)

        await fulfillment(of: [errorExpectation], timeout: 1.5)
        let staleGen = try XCTUnwrap(stateLock.withLock { capturedStaleErrorGen })
        XCTAssertTrue(engine.isLifecycleGenerationCurrent(staleGen))
        XCTAssertFalse(engine.isCapturingActive)

        // Session #2 reconnects and holds engineLock inside slow startRunning() on audioLifecycleQueue
        stateLock.withLock { hasInput = true }
        let secondTask = Task {
            try await engine.startAsync(targetSampleRate: 16_000, enablePlayback: false)
        }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let already = stateLock.withLock { () -> Bool in
                if didSecondEnter { return true }
                secondEnteredCont = cont
                return false
            }
            if already {
                cont.resume()
            }
        }

        // Simulate stale Session #1 onAudioError task running on MainActor while Session #2 holds engineLock
        let t0 = CFAbsoluteTimeGetCurrent()
        let isStillCurrent = engine.isLifecycleGenerationCurrent(staleGen)
        _ = engine.isCapturingActive
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0

        XCTAssertFalse(isStillCurrent, "Stale Session #1 error must be ignored once Session #2 starts")
        XCTAssertLessThan(elapsedMs, 30.0, "MainActor error guard must not contend on engineLock while Session #2 is starting")

        try await secondTask.value
        XCTAssertTrue(engine.isCapturingActive)
        XCTAssertTrue(engine.isAudioEngineRunning)

        engine.stopAsync()
        try await Task.sleep(for: .milliseconds(50))
    }

    func testDesktopAudioEngineVPIOSucceedsAndFallsBackToNonVPIOBackendOnFailure() async throws {
        // 1. When VPIO succeeds, `isVoiceProcessingActive` reports true and resets on stopAsync().
        var requestedFlags: [Bool] = []
        let vpioSuccessEngine = DesktopAudioEngine(
            authorizationStatusProvider: { .authorized },
            backendProvider: { enableVPIO in
                requestedFlags.append(enableVPIO)
                let backend = SpyAudioCaptureBackend()
                backend.vpioSupported = enableVPIO
                return backend
            },
            retrySettleDelays: [0]
        )

        try await vpioSuccessEngine.startAsync(targetSampleRate: 16_000, enablePlayback: false, enableVoiceProcessing: true)
        XCTAssertEqual(requestedFlags, [true])
        XCTAssertTrue(vpioSuccessEngine.isVoiceProcessingActive)
        XCTAssertTrue(vpioSuccessEngine.isAudioEngineRunning)

        vpioSuccessEngine.stopAsync()
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertFalse(vpioSuccessEngine.isVoiceProcessingActive)
        XCTAssertFalse(vpioSuccessEngine.isAudioEngineRunning)

        // 2. When VPIO rejects Bluetooth HFP with -10868, engine immediately falls back to non-VPIO backend.
        var fallbackFlags: [Bool] = []
        var fallbackBackends: [SpyAudioCaptureBackend] = []
        let vpioFallbackEngine = DesktopAudioEngine(
            authorizationStatusProvider: { .authorized },
            backendProvider: { enableVPIO in
                fallbackFlags.append(enableVPIO)
                let backend = SpyAudioCaptureBackend()
                if enableVPIO {
                    backend.startError = NSError(
                        domain: "com.apple.coreaudio.avfaudio",
                        code: -10868,
                        userInfo: [NSLocalizedDescriptionKey: "VPIO rejected HFP format"]
                    )
                }
                fallbackBackends.append(backend)
                return backend
            },
            retrySettleDelays: [0]
        )

        try await vpioFallbackEngine.startAsync(targetSampleRate: 16_000, enablePlayback: false, enableVoiceProcessing: true)
        XCTAssertEqual(fallbackFlags, [true, false], "Failed VPIO attempt must fall back immediately to non-VPIO capture")
        XCTAssertEqual(fallbackBackends.count, 2)
        XCTAssertEqual(fallbackBackends[0].resetCalls, 1)
        XCTAssertTrue(fallbackBackends[1].isRunning)
        XCTAssertFalse(vpioFallbackEngine.isVoiceProcessingActive)
        XCTAssertTrue(vpioFallbackEngine.isAudioEngineRunning)

        // 3. When user disables VPIO in Settings (`enableVoiceProcessing: false`), non-VPIO backend is chosen directly.
        fallbackFlags.removeAll()
        try await vpioFallbackEngine.startAsync(targetSampleRate: 16_000, enablePlayback: false, enableVoiceProcessing: false)
        XCTAssertEqual(fallbackFlags, [false])
        XCTAssertFalse(vpioFallbackEngine.isVoiceProcessingActive)
        vpioFallbackEngine.stop()
    }

    func testMicrophoneMeterLiveVADSliderInteractsCleanlyWithTypingSuppression() throws {
        let fmt = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false))
        func makeSine(amplitude: Float) throws -> AVAudioPCMBuffer {
            let buf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 1024))
            buf.frameLength = 1024
            if let ch = buf.floatChannelData?[0] {
                for i in 0..<1024 { ch[i] = sinf(Float(i) * 0.12) * amplitude }
            }
            return buf
        }

        let meter = MicrophoneMeter(preset: .standard)
        let ambience = try makeSine(amplitude: 0.002)
        let moderateSpeech = try makeSine(amplitude: 0.018) // ~0.0127 RMS -> normalized ~0.18
        let keyClick = try makeSine(amplitude: 0.035)
        var t: TimeInterval = 500.0

        for _ in 0..<15 {
            _ = meter.process(buffer: ambience, now: t)
            t += 0.0213
        }

        // High live VAD slider threshold (0.30) rejects moderate speech that default (0.075) accepts
        meter.setSpeechThreshold(0.30)
        for _ in 0..<8 {
            XCTAssertFalse(meter.process(buffer: moderateSpeech, now: t).isSpeaking, "High VAD slider setting must suppress moderate speech")
            t += 0.0213
        }

        // Lowering live VAD slider back to sensitive bound (0.02) accepts moderate speech immediately
        meter.setSpeechThreshold(0.02)
        var triggered = false
        for _ in 0..<5 {
            if meter.process(buffer: moderateSpeech, now: t).isSpeaking {
                triggered = true
                break
            }
            t += 0.0213
        }
        XCTAssertTrue(triggered, "Lowering live VAD slider must immediately make VAD respond to moderate speech")

        // Reset to idle, then verify physical typing suppression STILL blocks keyclicks even at 0.02 sensitivity
        for _ in 0..<10 {
            _ = meter.process(buffer: ambience, now: t)
            t += 0.0213
        }
        meter.notifyPhysicalKeystroke(at: t)
        for _ in 0..<2 {
            XCTAssertFalse(meter.process(buffer: keyClick, now: t).isSpeaking, "Physical typing guard must still block keyclicks even at low VAD threshold")
            t += 0.0213
        }
    }

    func testVoiceUtteranceAccumulatorFusesNoiseEscapeWithAntiBlipTrailingSilence() {
        let acc = VoiceUtteranceAccumulator(sampleRate: 16_000, silenceCommitMs: 450)
        func makePCM(amplitude: Int16, durationMs: Int) -> Data {
            let count = 16 * durationMs
            var data = Data(capacity: count * 2)
            for i in 0..<count {
                let sample: Int16 = (i % 2 == 0) ? amplitude : -amplitude
                var le = sample.littleEndian
                withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
            }
            return data
        }

        // Live silenceCommitMs update + anti-blip guard during trailing silence
        acc.updateSilenceCommitMs(500)
        XCTAssertNil(acc.append(pcm16Chunk: makePCM(amplitude: 10_000, durationMs: 300), isSpeaking: true))
        XCTAssertNil(acc.append(pcm16Chunk: makePCM(amplitude: 0, durationMs: 260), isSpeaking: false))
        // Single 20ms stray click blip during silence must NOT reset the 260ms silence progress
        XCTAssertNil(acc.append(pcm16Chunk: makePCM(amplitude: 4_000, durationMs: 20), isSpeaking: true))
        // Another 240ms silence reaches 500ms total and commits cleanly
        let emitted = acc.append(pcm16Chunk: makePCM(amplitude: 0, durationMs: 240), isSpeaking: false)
        XCTAssertNotNil(emitted, "Anti-blip protection must preserve silence progress across stray 20ms blips")

        // Steady fan hum after speech still triggers upstream Freefall noise-escape
        XCTAssertNil(acc.append(pcm16Chunk: makePCM(amplitude: 12_000, durationMs: 300), isSpeaking: true))
        var escaped: Data?
        for _ in 0..<10 {
            if let out = acc.append(pcm16Chunk: makePCM(amplitude: 1_200, durationMs: 100), isSpeaking: true) {
                escaped = out
                break
            }
        }
        XCTAssertNotNil(escaped, "Noise-escape must still finalize under steady fan hum")
    }
}
