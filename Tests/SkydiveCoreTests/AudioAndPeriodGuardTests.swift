import AccessibilitySupport
import AVFoundation
import CoreGraphics
import DesktopCapture
import DesktopControl
import Foundation
import ImageIO
import Metal
import SkydiveSupport
import SkydiveTransceiver
import SkyPermissions
import UniformTypeIdentifiers
import XCTest

final class AudioAndPeriodGuardTests: XCTestCase {
    func testLocalQwenASRWAVEncodingMultipartAndVAD() {
        let pcm = Data(repeating: 0x12, count: 3200) // 100ms @ 16kHz PCM16 mono
        let wav = WAVAudioEncoder.encodePCM16Mono(pcm, sampleRate: 16_000)
        XCTAssertEqual(wav.count, 44 + pcm.count)
        XCTAssertEqual(String(data: wav.subdata(in: 0..<4), encoding: .ascii), "RIFF")
        XCTAssertEqual(String(data: wav.subdata(in: 8..<12), encoding: .ascii), "WAVE")
        XCTAssertEqual(String(data: wav.subdata(in: 36..<40), encoding: .ascii), "data")

        let multipart = LocalQwenASRClient.buildMultipartBody(
            wavData: wav,
            model: "0.6b",
            language: "zh",
            prompt: "Skydive",
            boundary: "TestBoundary123"
        )
        let bodyStr = String(decoding: multipart, as: UTF8.self)
        XCTAssertTrue(bodyStr.contains("name=\"model\"\r\n\r\n0.6b"))
        XCTAssertTrue(bodyStr.contains("name=\"language\"\r\n\r\nzh"))
        XCTAssertTrue(bodyStr.contains("filename=\"utterance.wav\""))

        // VAD accumulator: pre-roll + 400ms speech + 900ms silence -> emits utterance
        let vad = VoiceUtteranceAccumulator(sampleRate: 16_000, silenceCommitMs: 800)
        let chunk100ms = Data(repeating: 0x05, count: 3200)
        XCTAssertNil(vad.append(pcm16Chunk: chunk100ms, isSpeaking: false)) // pre-roll
        for _ in 0..<4 {
            XCTAssertNil(vad.append(pcm16Chunk: chunk100ms, isSpeaking: true))
        }
        var emitted: Data?
        for _ in 0..<9 {
            if let out = vad.append(pcm16Chunk: chunk100ms, isSpeaking: false) {
                emitted = out
                break
            }
        }
        XCTAssertNotNil(emitted)
        XCTAssertGreaterThanOrEqual(emitted?.count ?? 0, 3200 * 5)
    }

    func testMicrophoneMeterEnvelopeResponse() throws {
        let meter = MicrophoneMeter(preset: .fasterRelease)
        let fmt = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let buf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 1024))
        buf.frameLength = 1024
        let ptr = try XCTUnwrap(buf.floatChannelData?[0])

        // Loud 440Hz sine wave should trigger speaking=true
        for i in 0..<1024 {
            ptr[i] = Float(sin(2.0 * .pi * 440.0 * Double(i) / 48_000.0)) * 0.4
        }
        let loudReading = meter.process(buffer: buf)
        XCTAssertGreaterThan(loudReading.level, 0.2)
        XCTAssertTrue(loudReading.isSpeaking)

        // Silence buffers should decay back below idleThreshold
        for i in 0..<1024 { ptr[i] = 0 }
        var silent = loudReading
        for _ in 0..<30 {
            silent = meter.process(buffer: buf)
        }
        XCTAssertFalse(silent.isSpeaking)
        XCTAssertLessThan(silent.level, 0.05)
    }

    // MARK: - PeriodSubstitutionGuard

    private func makeGuard(
        strategy: PeriodSubstitutionGuard.Strategy = .coalesce,
        triggerWindow: TimeInterval = 0.5,
        enabled: Bool = true,
        clock: ManualTestClock = ManualTestClock()
    ) -> PeriodSubstitutionGuard {
        PeriodSubstitutionGuard(
            strategy: strategy,
            triggerWindow: triggerWindow,
            substitutionEnabled: { enabled },
            clock: { clock.now }
        )
    }

    func testPeriodGuardCoalescesDoubleSpacesAfterWordCharacters() {
        let guardian = makeGuard()

        XCTAssertEqual(guardian.plan(for: "Hi  there"), [
            .text("H"), .text("i"), .text("  "),
            .text("t"), .text("h"), .text("e"), .text("r"), .text("e")
        ])
        // Digits are word characters too.
        XCTAssertEqual(guardian.plan(for: "7  x"), [.text("7"), .text("  "), .text("x")])
        // A lone space after a word is never altered.
        XCTAssertEqual(guardian.plan(for: "a b"), [.text("a"), .text(" "), .text("b")])
        // Spaces after punctuation cannot trigger the substitution, so they stay as single keystrokes.
        XCTAssertEqual(guardian.plan(for: "a.  b"), [.text("a"), .text("."), .text(" "), .text(" "), .text("b")])
        // Leading spaces have no preceding word character.
        XCTAssertEqual(guardian.plan(for: "  z"), [.text(" "), .text(" "), .text("z")])

        // Long runs are split into Unicode events no longer than maxUnicodeEventLength.
        let longRun = guardian.plan(for: "x" + String(repeating: " ", count: 25))
        XCTAssertEqual(longRun, [
            .text("x"),
            .text(String(repeating: " ", count: PeriodSubstitutionGuard.maxUnicodeEventLength)),
            .text(String(repeating: " ", count: 25 - PeriodSubstitutionGuard.maxUnicodeEventLength))
        ])

        // Inside a session, each coalesced run counts as one guarded pair.
        guardian.beginSession()
        _ = guardian.plan(for: "one  two  three")
        XCTAssertEqual(guardian.guardedPairs, 2)
        guardian.endSession()
    }

    func testPeriodGuardCrossChunkTrailingSpaceFallsBackToPauseWithinTriggerWindow() {
        let clock = ManualTestClock()
        let guardian = makeGuard(triggerWindow: 0.5, clock: clock)
        guardian.beginSession()
        XCTAssertTrue(guardian.isSessionActive)

        clock.now = 10.0
        XCTAssertEqual(guardian.plan(for: "word "), [.text("w"), .text("o"), .text("r"), .text("d"), .text(" ")])
        XCTAssertEqual(guardian.guardedPairs, 0)

        clock.now = 10.3 // within the 0.5 s trigger window
        XCTAssertEqual(guardian.plan(for: " next"), [
            .pause(milliseconds: 500), .text(" "),
            .text("n"), .text("e"), .text("x"), .text("t")
        ])
        XCTAssertEqual(guardian.guardedPairs, 1)

        // Outside a session nothing is carried between chunks.
        let detached = makeGuard(clock: clock)
        _ = detached.plan(for: "word ")
        XCTAssertEqual(detached.plan(for: " next").first, .text(" "))
        XCTAssertFalse(detached.isSessionActive)
    }

    func testPeriodGuardIgnoresStaleTrailingSpaceBeyondTriggerWindow() {
        let clock = ManualTestClock()
        let guardian = makeGuard(triggerWindow: 0.5, clock: clock)
        guardian.beginSession()

        clock.now = 1.0
        _ = guardian.plan(for: "word ")
        clock.now = 1.8 // 0.8 s later, beyond the 0.5 s window
        XCTAssertEqual(guardian.plan(for: " next"), [
            .text(" "), .text("n"), .text("e"), .text("x"), .text("t")
        ])
        XCTAssertEqual(guardian.guardedPairs, 0)
        guardian.endSession()
    }

    func testPeriodGuardSpacingDelayStrategy() {
        let clock = ManualTestClock()
        let guardian = makeGuard(strategy: .spacingDelay(milliseconds: 120), clock: clock)
        guardian.beginSession()

        XCTAssertEqual(guardian.plan(for: "a   b"), [
            .text("a"),
            .text(" "), .pause(milliseconds: 120),
            .text(" "), .pause(milliseconds: 120),
            .text(" "),
            .text("b")
        ])
        XCTAssertEqual(guardian.guardedPairs, 2)

        // Cross-chunk fallback pause uses the configured spacing delay rather than the trigger window.
        _ = guardian.plan(for: "c ")
        clock.now += 0.1
        XCTAssertEqual(guardian.plan(for: " d"), [.pause(milliseconds: 120), .text(" "), .text("d")])
        XCTAssertEqual(guardian.guardedPairs, 3)

        // Negative delays clamp to zero.
        let clamped = makeGuard(strategy: .spacingDelay(milliseconds: -50))
        XCTAssertEqual(clamped.plan(for: "e  f"), [.text("e"), .text(" "), .pause(milliseconds: 0), .text(" "), .text("f")])
        guardian.endSession()
    }

    func testPeriodGuardNewlinesAndTabsEmitNamedKeys() {
        let guardian = makeGuard()

        XCTAssertEqual(guardian.plan(for: "a\nb\tc\r\nd\re"), [
            .text("a"), .key("return"),
            .text("b"), .key("tab"),
            .text("c"), .key("return"),
            .text("d"), .key("return"),
            .text("e")
        ])

        // Newlines and tabs flush pending spaces and reset the word context, so following spaces are safe.
        XCTAssertEqual(guardian.plan(for: "a \n  b\t  c"), [
            .text("a"), .text(" "), .key("return"),
            .text(" "), .text(" "), .text("b"), .key("tab"),
            .text(" "), .text(" "), .text("c")
        ])

        // A trailing space carried across a newline boundary does not trigger a pause.
        let clock = ManualTestClock()
        let session = makeGuard(clock: clock)
        session.beginSession()
        _ = session.plan(for: "word\n")
        XCTAssertEqual(session.plan(for: " x"), [.text(" "), .text("x")])
        session.endSession()
    }

    func testPeriodGuardIsNoOpWhenSubstitutionDisabled() throws {
        let clock = ManualTestClock()
        let guardian = makeGuard(enabled: false, clock: clock)
        guardian.beginSession()

        XCTAssertEqual(guardian.plan(for: "Hi  there"), [
            .text("H"), .text("i"), .text(" "), .text(" "),
            .text("t"), .text("h"), .text("e"), .text("r"), .text("e")
        ])
        _ = guardian.plan(for: "word ")
        XCTAssertEqual(guardian.plan(for: " next").first, .text(" "))
        XCTAssertEqual(guardian.plan(for: "a\tb"), [.text("a"), .key("tab"), .text("b")])
        XCTAssertEqual(guardian.guardedPairs, 0)
        guardian.endSession()

        // The system probe reads (never writes) the defaults key; a missing key means enabled.
        let suite = "SkydiveCoreTests.PeriodGuard.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertTrue(PeriodSubstitutionGuard.systemSubstitutionEnabled(defaults: defaults))
        defaults.set(false, forKey: "NSAutomaticPeriodSubstitutionEnabled")
        XCTAssertFalse(PeriodSubstitutionGuard.systemSubstitutionEnabled(defaults: defaults))
        defaults.set(true, forKey: "NSAutomaticPeriodSubstitutionEnabled")
        XCTAssertTrue(PeriodSubstitutionGuard.systemSubstitutionEnabled(defaults: defaults))
    }

    func testPeriodGuardEndSessionClearsState() {
        let clock = ManualTestClock()
        let guardian = makeGuard(clock: clock)
        XCTAssertFalse(guardian.isSessionActive)

        guardian.beginSession()
        _ = guardian.plan(for: "a  b")
        _ = guardian.plan(for: "word ")
        XCTAssertEqual(guardian.guardedPairs, 1)

        guardian.endSession()
        XCTAssertFalse(guardian.isSessionActive)
        XCTAssertEqual(guardian.guardedPairs, 0)

        // A fresh session at the same instant must not see the previous trailing space.
        guardian.beginSession()
        XCTAssertTrue(guardian.isSessionActive)
        XCTAssertEqual(guardian.plan(for: " next"), [
            .text(" "), .text("n"), .text("e"), .text("x"), .text("t")
        ])
        XCTAssertEqual(guardian.guardedPairs, 0)

        // beginSession also resets an in-flight session.
        _ = guardian.plan(for: "c  d")
        _ = guardian.plan(for: "tail ")
        XCTAssertEqual(guardian.guardedPairs, 1)
        guardian.beginSession()
        XCTAssertEqual(guardian.guardedPairs, 0)
        XCTAssertEqual(guardian.plan(for: " e"), [.text(" "), .text("e")])
        guardian.endSession()
    }

    // MARK: - PromptMetadata / PromptMetadataBuilder

    private func renderedLine(_ metadata: PromptMetadata, prefix: String) -> String? {
        metadata.renderForPrompt().components(separatedBy: "\n").first { $0.hasPrefix(prefix) }
    }

    func testAudioResamplerPreservesInputRanDryChunksAndTriggersQuietSpeechVAD() throws {
        let outFmt = try XCTUnwrap(AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 16_000,
            channels: 1,
            interleaved: true
        ))

        // Regression: 24kHz AirPods HFP, 44.1kHz, and 48kHz Studio Display mics all return
        // AVAudioConverterOutputStatus.inputRanDry with valid resampled frames. None may be dropped.
        for hwRate in [24_000.0, 44_100.0, 48_000.0] {
            let inFmt = try XCTUnwrap(AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: hwRate,
                channels: 1,
                interleaved: false
            ))
            let converter = try XCTUnwrap(AVAudioConverter(from: inFmt, to: outFmt))
            let inBuf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: inFmt, frameCapacity: 2048))
            inBuf.frameLength = 2048
            if let ch = inBuf.floatChannelData?[0] {
                for i in 0..<2048 {
                    ch[i] = sinf(Float(i) * 0.12) * 0.35
                }
            }
            let pcm = DesktopAudioEngine.convertToPCM16(buffer: inBuf, using: converter, outputFormat: outFmt)
            XCTAssertNotNil(pcm, "Expected non-nil PCM16 data when resampling \(Int(hwRate))Hz -> 16kHz")
            XCTAssertGreaterThan(pcm?.count ?? 0, 1000, "Expected >1000 PCM16 bytes at \(Int(hwRate))Hz")
        }

        // Regression: moderate indoor / AirPods speaking amplitude (~0.025 RMS) must trigger VAD
        let meter = MicrophoneMeter()
        let vadFmt = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false))
        let speechBuf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: vadFmt, frameCapacity: 1024))
        speechBuf.frameLength = 1024
        if let ch = speechBuf.floatChannelData?[0] {
            for i in 0..<1024 {
                ch[i] = sinf(Float(i) * 0.2) * 0.035 // ~0.025 RMS
            }
        }
        var triggered = false
        for _ in 0..<4 {
            if meter.process(buffer: speechBuf).isSpeaking {
                triggered = true
                break
            }
        }
        XCTAssertTrue(triggered, "Expected normal indoor/AirPods speech amplitude to trigger MicrophoneMeter VAD")
    }
}


