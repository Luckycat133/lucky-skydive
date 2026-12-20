import Foundation
import SkydiveSupport
import XCTest
@testable import DesktopCapture

final class VoiceFallbackAndVADConfigTests: XCTestCase {
    func testLocalVoiceASRSettingsBackwardsCompatibleDecodingAndClamping() throws {
        let legacyJSON = """
        {
          "enabled": true,
          "baseURL": "http://127.0.0.1:8990",
          "model": "0.6b",
          "language": "zh",
          "silenceCommitMilliseconds": 900,
          "autoStartLocalServer": false,
          "speakReplies": true
        }
        """.data(using: .utf8)!

        let decodedLegacy = try JSONDecoder().decode(LocalVoiceASRSettings.self, from: legacyJSON)
        XCTAssertEqual(decodedLegacy.vadSpeechThreshold, LocalVoiceASRSettings.defaultVadSpeechThreshold, accuracy: 0.0001)
        XCTAssertEqual(decodedLegacy.silenceCommitMs, LocalVoiceASRSettings.defaultSilenceCommitMs)
        XCTAssertEqual(decodedLegacy.allowAppleOfflineFallback, LocalVoiceASRSettings.defaultAllowAppleOfflineFallback)

        let outOfRangeJSON = """
        {
          "vadSpeechThreshold": 0.95,
          "silenceCommitMs": 50,
          "allowAppleOfflineFallback": false
        }
        """.data(using: .utf8)!

        let decodedClamped = try JSONDecoder().decode(LocalVoiceASRSettings.self, from: outOfRangeJSON)
        XCTAssertEqual(decodedClamped.vadSpeechThreshold, LocalVoiceASRSettings.vadSpeechThresholdRange.upperBound, accuracy: 0.0001)
        XCTAssertEqual(decodedClamped.silenceCommitMs, LocalVoiceASRSettings.silenceCommitMsRange.lowerBound)
        XCTAssertFalse(decodedClamped.allowAppleOfflineFallback)
    }

    func testMicrophoneMeterSpeechThresholdAndEchoGuardMultiplier() {
        XCTAssertEqual(
            MicrophoneMeter.effectiveSpeakingThreshold(baseThreshold: 0.015, assistantSpeaking: false),
            0.015,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            MicrophoneMeter.effectiveSpeakingThreshold(baseThreshold: 0.015, assistantSpeaking: true),
            0.036,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            MicrophoneMeter.effectiveSpeakingThreshold(baseThreshold: 0.5, assistantSpeaking: true),
            0.85,
            accuracy: 0.0001
        )

        let meter = MicrophoneMeter()
        meter.setSpeechThreshold(0.008)
        meter.setAssistantSpeaking(true)
        meter.setSpeechThreshold(nil)
        meter.reset()
    }

    func testVoiceUtteranceAccumulatorUpdateSilenceCommitMs() {
        let accumulator = VoiceUtteranceAccumulator(sampleRate: 16_000, silenceCommitMs: 850)
        let bytesPerMs = 32
        let speechChunk = Data(repeating: 0x10, count: bytesPerMs * 320)
        let silenceChunk = Data(repeating: 0x00, count: bytesPerMs * 200)

        XCTAssertNil(accumulator.append(pcm16Chunk: speechChunk, isSpeaking: true))

        accumulator.updateSilenceCommitMs(400)
        XCTAssertNil(accumulator.append(pcm16Chunk: silenceChunk, isSpeaking: false))
        let completed = accumulator.append(pcm16Chunk: silenceChunk, isSpeaking: false)
        XCTAssertNotNil(completed)
    }

    func testAppleOfflineSpeechRecognizerBestLocaleMapping() {
        XCTAssertEqual(AppleOfflineSpeechRecognizer.bestLocale(preferredLanguage: "zh").identifier, "zh-CN")
        XCTAssertEqual(AppleOfflineSpeechRecognizer.bestLocale(preferredLanguage: "zh-CN").identifier, "zh-CN")
        XCTAssertEqual(AppleOfflineSpeechRecognizer.bestLocale(preferredLanguage: "en").identifier, "en-US")
        XCTAssertEqual(AppleOfflineSpeechRecognizer.bestLocale(preferredLanguage: "ja").identifier, "ja-JP")
        XCTAssertEqual(AppleOfflineSpeechRecognizer.bestLocale(preferredLanguage: "ko").identifier, "ko-KR")
        XCTAssertEqual(
            AppleOfflineSpeechRecognizer.bestLocale(preferredLanguage: "auto").identifier,
            Locale.current.identifier
        )
    }

    func testVADSliderBoundsAndWAVFallbackPayloadEncoding() {
        XCTAssertEqual(LocalVoiceASRSettings.clampVadSpeechThreshold(0.005), 0.005, accuracy: 0.0001)
        XCTAssertEqual(LocalVoiceASRSettings.clampVadSpeechThreshold(0.060), 0.060, accuracy: 0.0001)
        XCTAssertEqual(LocalVoiceASRSettings.clampSilenceCommitMs(350), 350)
        XCTAssertEqual(LocalVoiceASRSettings.clampSilenceCommitMs(2500), 2500)

        let pcm = Data(repeating: 0x01, count: 640)
        let wav = WAVAudioEncoder.encodePCM16Mono(pcm, sampleRate: 16_000)
        XCTAssertEqual(String(data: wav.prefix(4), encoding: .ascii), "RIFF")
        XCTAssertEqual(String(data: wav.subdata(in: 8..<12), encoding: .ascii), "WAVE")
        XCTAssertEqual(wav.count, 44 + pcm.count)
    }

    func testAppleOfflineSpeechRecognizerEmptyWAVThrowsCleanly() async {
        let recognizer = AppleOfflineSpeechRecognizer()
        do {
            _ = try await recognizer.transcribe(wavData: Data())
            XCTFail("Expected empty WAV payload to throw an error")
        } catch let error as SkydiveError {
            if case .providerError(let message) = error {
                XCTAssertEqual(message, "Empty audio buffer.")
            } else {
                XCTFail("Expected SkydiveError.providerError, got \(error)")
            }
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }
    }
}
