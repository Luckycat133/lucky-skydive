import AVFoundation
import XCTest
@testable import DesktopCapture

final class VoiceTypingSuppressionTests: XCTestCase {
    private func makeSine(amplitude: Float) throws -> AVAudioPCMBuffer {
        let fmt = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false))
        let buf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 1024))
        buf.frameLength = 1024
        if let ch = buf.floatChannelData?[0] {
            for i in 0..<1024 { ch[i] = sinf(Float(i) * 0.12) * amplitude }
        }
        return buf
    }

    private func settledMeter() throws -> MicrophoneMeter {
        let meter = MicrophoneMeter(preset: .standard)
        meter.setSpeechThreshold(LocalVoiceASRSettings.defaultVadSpeechThreshold)
        let ambience = try makeSine(amplitude: 0.002)
        for i in 0..<20 {
            XCTAssertFalse(meter.process(buffer: ambience, now: 100 + Double(i) * 0.02).isSpeaking)
        }
        return meter
    }

    func testKeystrokeBlocksVADOnsetOnlyInsideWindow() throws {
        let meter = try settledMeter()
        let loud = try makeSine(amplitude: 0.03)

        meter.notifyPhysicalKeystroke(at: 101)
        for i in 0..<5 {
            let now = 101 + Double(i) * 0.02 // all within 0.28s of the keystroke
            XCTAssertFalse(meter.process(buffer: loud, now: now).isSpeaking, "Key click energy must not start speech")
        }

        let afterWindow = 101 + MicrophoneMeter.typingSuppressionWindowSeconds + 0.05
        var triggered = false
        for i in 0..<5 where !triggered {
            triggered = meter.process(buffer: loud, now: afterWindow + Double(i) * 0.02).isSpeaking
        }
        XCTAssertTrue(triggered, "Real speech after the typing window must still trigger VAD")
    }

    func testKeystrokeDoesNotCutOffSpeechInProgress() throws {
        let meter = try settledMeter()
        let loud = try makeSine(amplitude: 0.03)
        var triggered = false
        for i in 0..<5 where !triggered {
            triggered = meter.process(buffer: loud, now: 101 + Double(i) * 0.02).isSpeaking
        }
        XCTAssertTrue(triggered)

        meter.notifyPhysicalKeystroke(at: 102)
        XCTAssertTrue(meter.process(buffer: loud, now: 102.01).isSpeaking)
    }

    // MARK: - Anti-blip trailing silence

    /// 20ms of PCM16 at 16kHz, loud enough to pass the accumulator's peak-RMS gate.
    private let chunk20ms = Data(repeating: 0x05, count: 640)

    private func startUtterance(_ acc: VoiceUtteranceAccumulator) {
        for _ in 0..<15 { XCTAssertNil(acc.append(pcm16Chunk: chunk20ms, isSpeaking: true)) } // 300ms speech
    }

    /// Returns how many silent 20ms chunks it took to commit, or nil if it never did.
    private func silentChunksUntilCommit(_ acc: VoiceUtteranceAccumulator, max: Int) -> Int? {
        for n in 1...max where acc.append(pcm16Chunk: chunk20ms, isSpeaking: false) != nil {
            return n
        }
        return nil
    }

    func testStrayBlipDuringTrailingSilenceDoesNotRestartCountdown() {
        let acc = VoiceUtteranceAccumulator(sampleRate: 16_000, silenceCommitMs: 400)
        startUtterance(acc)
        for _ in 0..<10 { XCTAssertNil(acc.append(pcm16Chunk: chunk20ms, isSpeaking: false)) } // 200ms silence
        XCTAssertNil(acc.append(pcm16Chunk: chunk20ms, isSpeaking: true)) // 20ms key click / breath

        XCTAssertEqual(silentChunksUntilCommit(acc, max: 30), 10, "Only the remaining 200ms of silence should be needed")
    }

    func testSustainedSpeechDuringTrailingSilenceRestartsCountdown() {
        let acc = VoiceUtteranceAccumulator(sampleRate: 16_000, silenceCommitMs: 400)
        startUtterance(acc)
        for _ in 0..<10 { XCTAssertNil(acc.append(pcm16Chunk: chunk20ms, isSpeaking: false)) }
        for _ in 0..<5 { XCTAssertNil(acc.append(pcm16Chunk: chunk20ms, isSpeaking: true)) } // 100ms real speech

        XCTAssertEqual(silentChunksUntilCommit(acc, max: 30), 20, "Resumed speech must restart the full 400ms countdown")
    }

    func testRepeatedShortBlipsNeverRestartCountdown() {
        let acc = VoiceUtteranceAccumulator(sampleRate: 16_000, silenceCommitMs: 400)
        startUtterance(acc)
        for _ in 0..<8 { XCTAssertNil(acc.append(pcm16Chunk: chunk20ms, isSpeaking: false)) } // 160ms silence
        for _ in 0..<3 { XCTAssertNil(acc.append(pcm16Chunk: chunk20ms, isSpeaking: true)) } // 60ms blip
        XCTAssertNil(acc.append(pcm16Chunk: chunk20ms, isSpeaking: false)) // silence resets the pending blip
        for _ in 0..<3 { XCTAssertNil(acc.append(pcm16Chunk: chunk20ms, isSpeaking: true)) } // another 60ms blip

        XCTAssertEqual(silentChunksUntilCommit(acc, max: 30), 11, "Two sub-80ms blips must not add up to a restart")
    }

    func testConfirmedResumedSpeechCountsHeldBackChunksAsVoiced() {
        // 140ms + 160ms pause + 100ms = 240ms of speech, above the 200ms minimum. The first 60ms of the
        // resumed segment is held back as a possible blip and must still count once speech is confirmed.
        let acc = VoiceUtteranceAccumulator(sampleRate: 16_000, silenceCommitMs: 400)
        for _ in 0..<7 { XCTAssertNil(acc.append(pcm16Chunk: chunk20ms, isSpeaking: true)) }
        for _ in 0..<8 { XCTAssertNil(acc.append(pcm16Chunk: chunk20ms, isSpeaking: false)) }
        for _ in 0..<5 { XCTAssertNil(acc.append(pcm16Chunk: chunk20ms, isSpeaking: true)) }

        var committed: Data?
        for _ in 0..<30 where committed == nil {
            committed = acc.append(pcm16Chunk: chunk20ms, isSpeaking: false)
        }
        XCTAssertNotNil(committed, "A short two-part command must not be dropped as too short")
    }

    func testMuteUnmuteKeepsTapCaptureGeneration() {
        // The tap closure captures its generation by value; mute must not bump it, or capture stays silent
        // after unmuting.
        let engine = DesktopAudioEngine()
        let before = engine.captureGenerationForTesting
        engine.setMuted(true)
        engine.setMuted(false)
        XCTAssertEqual(engine.captureGenerationForTesting, before)
        XCTAssertFalse(engine.muted)
    }

    func testResumedWordSurvivesTrimWhenConfirmingChunkIsOnVADReleaseTail() throws {
        let loud = Data(repeating: 0x20, count: 640) // RMS ~0.25
        let acc = VoiceUtteranceAccumulator(sampleRate: 16_000, silenceCommitMs: 400)
        for _ in 0..<15 { XCTAssertNil(acc.append(pcm16Chunk: loud, isSpeaking: true)) } // 300ms loud
        for _ in 0..<11 { XCTAssertNil(acc.append(pcm16Chunk: chunk20ms, isSpeaking: false)) } // 220ms pause
        for _ in 0..<3 { XCTAssertNil(acc.append(pcm16Chunk: loud, isSpeaking: true)) } // 60ms resumed word (held back)
        // Confirming chunk is quiet (VAD still releasing): below 28% of the utterance peak.
        XCTAssertNil(acc.append(pcm16Chunk: chunk20ms, isSpeaking: true))

        var committed: Data?
        for _ in 0..<30 where committed == nil {
            committed = acc.append(pcm16Chunk: chunk20ms, isSpeaking: false)
        }
        let data = try XCTUnwrap(committed)
        let resumedWordEnd = (15 + 11 + 3) * 640
        XCTAssertGreaterThanOrEqual(data.count, resumedWordEnd, "Commit trim must keep the resumed word")
    }
}
