import AppKit
import AVFoundation
import CoreGraphics
import DesktopControl
import Foundation
import SkydiveSupport
import SkydiveTransceiver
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
        XCTAssertEqual(decodedLegacy.enableVoiceProcessing, LocalVoiceASRSettings.defaultEnableVoiceProcessing)
        XCTAssertEqual(decodedLegacy.wakeWord, "")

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
        XCTAssertEqual(LocalVoiceASRSettings.clampVadSpeechThreshold(0.02), 0.02, accuracy: 0.0001)
        XCTAssertEqual(LocalVoiceASRSettings.clampVadSpeechThreshold(0.35), 0.35, accuracy: 0.0001)
        XCTAssertEqual(LocalVoiceASRSettings.clampSilenceCommitMs(250), 250)
        XCTAssertEqual(LocalVoiceASRSettings.clampSilenceCommitMs(2000), 2000)

        let pcm = Data(repeating: 0x01, count: 640)
        let wav = WAVAudioEncoder.encodePCM16Mono(pcm, sampleRate: 16_000)
        XCTAssertEqual(String(data: wav.prefix(4), encoding: .ascii), "RIFF")
        XCTAssertEqual(String(data: wav.subdata(in: 8..<12), encoding: .ascii), "WAVE")
        XCTAssertEqual(wav.count, 44 + pcm.count)
    }

    func testFastVADReleaseAndNearFieldBackgroundRejection() throws {
        let meter = MicrophoneMeter(preset: .standard)
        meter.setSpeechThreshold(LocalVoiceASRSettings.defaultVadSpeechThreshold)
        let fmt = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false))

        func makeSine(amplitude: Float) throws -> AVAudioPCMBuffer {
            let buf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 1024))
            buf.frameLength = 1024
            if let ch = buf.floatChannelData?[0] {
                for i in 0..<1024 { ch[i] = sinf(Float(i) * 0.12) * amplitude }
            }
            return buf
        }

        // Let noise floor settle to realistic VPIO room ambience (~0.0014 RMS)
        let ambience = try makeSine(amplitude: 0.002)
        for _ in 0..<20 {
            XCTAssertFalse(meter.process(buffer: ambience).isSpeaking)
        }

        // Faint distant background chatter (~0.0028 RMS) must NOT trigger near-field VAD
        let distantVoice = try makeSine(amplitude: 0.004)
        for _ in 0..<10 {
            XCTAssertFalse(meter.process(buffer: distantVoice).isSpeaking, "Distant room voice must not trigger near-field VAD")
        }

        // Normal Studio Display desk-distance speech (~0.012 RMS) triggers quickly
        let nearSpeech = try makeSine(amplitude: 0.018)
        var started = false
        for _ in 0..<4 {
            if meter.process(buffer: nearSpeech).isSpeaking {
                started = true
                break
            }
        }
        XCTAssertTrue(started, "Desk-distance Studio Display speech must trigger VAD immediately")

        // When user stops speaking, VAD must release within <= 6 buffers (~130ms), not > 20 buffers (~1s+)
        let silence = try makeSine(amplitude: 0.0)
        var releaseFrames = 0
        for i in 1...12 {
            if !meter.process(buffer: silence).isSpeaking {
                releaseFrames = i
                break
            }
        }
        XCTAssertGreaterThan(releaseFrames, 0)
        XCTAssertLessThanOrEqual(releaseFrames, 6, "Fast VAD should release within ~130ms instead of lagging behind visual envelope")
    }

    func testPictureCursorProjectionAndStaticSystemPromptSplit() {
        let frame = CapturedFrame(
            jpegData: Data([0xFF, 0xD8, 0xFF, 0xD9]),
            pictureSize: CGSize(width: 1024, height: 576),
            displayBounds: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            displayID: 1,
            displayUUID: "test",
            cursorLocation: CGPoint(x: 1280, y: 720)
        )
        let projected = VisionTurnClient.pictureCursorPoint(for: frame)
        XCTAssertEqual(projected.x, 512, accuracy: 1.0)
        XCTAssertEqual(projected.y, 288, accuracy: 1.0)

        let dynamicCtx = SkydiveSystemPrompt.buildPerTurnDynamicContext(
            runningAppsSummary: "- Gemini (com.google.GeminiMacOS)",
            activeTasksSummary: "- Active #1: Quit and reopen Gemini",
            turnMetadata: nil
        )
        XCTAssertTrue(dynamicCtx.contains("<running_apps_untrusted_data>"))
        XCTAssertTrue(dynamicCtx.contains("com.google.GeminiMacOS"))
        let blocks = VisionTurnClient.buildOpenAIUserContentBlocks(for: ConversationStepInput(
            userPrompt: "重开 Gemini",
            frame: frame,
            accessibilityText: "App: Gemini",
            dynamicContext: dynamicCtx
        ))
        let firstText = (blocks.first?["text"] as? String) ?? ""
        XCTAssertTrue(firstText.contains("Cursor: (512, 288)"), "Cursor must be projected into picture pixel coordinates")
        XCTAssertTrue(firstText.contains("<running_apps_untrusted_data>"), "Dynamic context must be appended to user turn")
    }

    func testMultiChannelVPIOToMonoPCM16PreservesNonZeroAudio() throws {
        // Exact replica of macOS Studio Display VPIO format: 10-channel discrete 48kHz Float32 -> 1ch 16kHz Int16
        let layout = try XCTUnwrap(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 10))
        let inFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, interleaved: false, channelLayout: layout)
        let outFmt = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true))
        let converter = try XCTUnwrap(DesktopAudioEngine.makeConverter(from: inFmt, to: outFmt))
        let buf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: inFmt, frameCapacity: 1024))
        buf.frameLength = 1024
        if let chData = buf.floatChannelData {
            for c in 0..<10 {
                for i in 0..<1024 {
                    chData[c][i] = sinf(Float(i) * 0.08) * 0.25
                }
            }
        }
        let pcm = try XCTUnwrap(DesktopAudioEngine.convertToPCM16(buffer: buf, using: converter, outputFormat: outFmt))
        XCTAssertGreaterThan(pcm.count, 500)
        let maxAbs: Int16 = pcm.withUnsafeBytes { raw in
            raw.bindMemory(to: Int16.self).reduce(Int16(0)) { acc, s in
                let a = s == Int16.min ? Int16.max : abs(s)
                return max(acc, a)
            }
        }
        XCTAssertGreaterThan(maxAbs, 1000, "10-channel VPIO downmix must NOT silently zero out PCM16 samples")
    }

    func testASRContextBiasFillerGuardElementIDClickManageAppAndStallDetector() {
        // 1. ASR domain vocabulary context prompt
        let ctx = LocalVoiceCommitPolicy.buildASRContextPrompt(
            runningAppsSummary: "Gemini Web Studio (com.gemini.studio) [frontmost], Antigravity, Blender",
            activeWindowTitle: "GEMINI-4-NEON Logs",
            activeModelName: "gemini-4-helium"
        )
        XCTAssertTrue(ctx.contains("Gemini Web Studio"))
        XCTAssertTrue(ctx.contains("Antigravity"))
        XCTAssertTrue(ctx.contains("Blender"))
        XCTAssertTrue(ctx.contains("gemini-4-helium"))

        // 2. Meaningless 1-char voice filler guard (preserves real stop commands)
        XCTAssertTrue(LocalVoiceCommitPolicy.isMeaninglessVoiceFiller("一"))
        XCTAssertTrue(LocalVoiceCommitPolicy.isMeaninglessVoiceFiller("嗯。"))
        XCTAssertTrue(LocalVoiceCommitPolicy.isMeaninglessVoiceFiller("uh"))
        XCTAssertFalse(LocalVoiceCommitPolicy.isMeaninglessVoiceFiller("停"))
        XCTAssertFalse(LocalVoiceCommitPolicy.isMeaninglessVoiceFiller("打开终端"))

        // 3. Direct AX element_id click & atomic relaunch/quit parsing
        XCTAssertEqual(
            DesktopCommandParser.parseToolCall(name: "click_mouse", arguments: ["element_id": 42, "button": "left"]),
            .clickElement(id: 42, button: .left, count: .single)
        )
        XCTAssertEqual(
            DesktopCommandParser.parseToolCall(name: "focus_app", arguments: ["name": "Gemini", "action": "relaunch"]),
            .manageApp(name: "Gemini", operation: .relaunch)
        )
        XCTAssertEqual(
            DesktopCommandParser.parseToolCall(name: "focus_app", arguments: ["name": "Gemini", "action": "quit"]),
            .manageApp(name: "Gemini", operation: .quit)
        )

        // 4. Post-action visual/AX stall detector
        var detector = ActionStallDetector()
        let frameA = Data(repeating: 0xAA, count: 4096)
        let frameB = Data(repeating: 0x55, count: 5120)
        let fpA = ActionStallDetector.StateFingerprint(
            appBundleOrName: "com.google.Chrome",
            windowTitle: "Docs",
            focusedElement: "Search",
            jpegData: frameA
        )
        let fpB = ActionStallDetector.StateFingerprint(
            appBundleOrName: "com.google.Chrome",
            windowTitle: "Settings",
            focusedElement: "Save",
            jpegData: frameB
        )
        detector.recordAction(summary: "left click (400, 300)", preState: fpA)
        let firstStall = detector.evaluateNewObservation(fpA)
        XCTAssertNotNil(firstStall)
        XCTAssertTrue(firstStall?.contains("did not visibly change") == true)

        detector.recordAction(summary: "left click (400, 300)", preState: fpA)
        let secondStall = detector.evaluateNewObservation(fpA)
        XCTAssertNotNil(secondStall)
        XCTAssertTrue(secondStall?.contains("Stall warning") == true)

        detector.recordAction(summary: "hotkey(cmd+s)", preState: fpA)
        XCTAssertNil(detector.evaluateNewObservation(fpB))
    }

    func testSetOfMarksAnnotatorRendersValidJPEGWithBadges() throws {
        // Generate a clean synthetic 640x360 JPEG screenshot
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: 640,
            height: 360,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(red: 0.94, green: 0.95, blue: 0.97, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: 640, height: 360))
        ctx.setFillColor(red: 0.2, green: 0.45, blue: 0.85, alpha: 1.0)
        ctx.fill(CGRect(x: 80, y: 100, width: 120, height: 34))
        let baseImg = try XCTUnwrap(ctx.makeImage())
        let baseData = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(baseData, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, baseImg, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        let rawJPEG = baseData as Data

        let marks = [
            SetOfMarksAnnotator.Mark(id: 1, rect: CGRect(x: 0, y: 0, width: 640, height: 360)), // giant root skipped
            SetOfMarksAnnotator.Mark(id: 12, rect: CGRect(x: 80, y: 226, width: 120, height: 34)),
            SetOfMarksAnnotator.Mark(id: 13, rect: CGRect(x: 240, y: 226, width: 100, height: 34))
        ]
        let annotated = SetOfMarksAnnotator.annotate(jpegData: rawJPEG, marks: marks, jpegQuality: 0.78)
        XCTAssertNotEqual(annotated, rawJPEG, "Set-of-Marks badges must visually modify the model JPEG")
        let decodedSrc = try XCTUnwrap(CGImageSourceCreateWithData(annotated as CFData, nil))
        let decodedImg = try XCTUnwrap(CGImageSourceCreateImageAtIndex(decodedSrc, 0, nil))
        XCTAssertEqual(decodedImg.width, 640)
        XCTAssertEqual(decodedImg.height, 360)
    }

    func testNativeSystemToolsParsingSafetyAndStreamingTTS() throws {
        // 1. open_url / clipboard / manage_window parsing
        XCTAssertEqual(
            DesktopCommandParser.parseToolCall(name: "open_url", arguments: ["url": "https://github.com/Luckycat133/lucky-skydive", "app": "Safari"]),
            .openURL(url: "https://github.com/Luckycat133/lucky-skydive", app: "Safari")
        )
        XCTAssertEqual(
            DesktopCommandParser.parseToolCall(name: "clipboard", arguments: ["operation": "read"]),
            .clipboard(.read)
        )
        XCTAssertEqual(
            DesktopCommandParser.parseToolCall(name: "clipboard", arguments: ["operation": "write", "text": "hello"]),
            .clipboard(.write(text: "hello"))
        )
        XCTAssertEqual(
            DesktopCommandParser.parseToolCall(name: "manage_window", arguments: ["action": "left_half"]),
            .manageWindow(.leftHalf)
        )

        // 2. SafetyGuardian rules on open_url & clipboard
        XCTAssertEqual(
            SafetyGuardian.evaluate(action: .openURL(url: "https://example.com", app: nil), focus: nil, strictness: .balanced).verdict,
            .allowed
        )
        XCTAssertEqual(
            SafetyGuardian.evaluate(action: .openURL(url: "file:///etc/passwd", app: nil), focus: nil, strictness: .balanced).verdict,
            .blocked
        )
        XCTAssertEqual(
            SafetyGuardian.evaluate(action: .openURL(url: "javascript:alert(1)", app: nil), focus: nil, strictness: .balanced).verdict,
            .blocked
        )
        XCTAssertEqual(
            SafetyGuardian.evaluate(action: .clipboard(.write(text: "rm -rf ~/Documents")), focus: nil, strictness: .balanced).verdict,
            .requiresApproval
        )
        XCTAssertEqual(
            SafetyGuardian.evaluate(action: .clipboard(.read), focus: nil, strictness: .strict).verdict,
            .requiresApproval
        )

        // 3. Sentence-streaming TTS splitting & OpenAI /v1/audio/speech payload
        let clauses = LocalVoiceSpeaker.splitIntoSpeakableSentences("已打开系统设置。接下来我帮你切到网络页面！需要我点保存吗？")
        XCTAssertEqual(clauses, ["已打开系统设置。", "接下来我帮你切到网络页面！", "需要我点保存吗？"])

        let enClauses = LocalVoiceSpeaker.splitIntoSpeakableSentences("Done! Switched to Safari. Ready for your next step.")
        XCTAssertEqual(enClauses, ["Done!", "Switched to Safari.", "Ready for your next step."])

        let body = try LocalVoiceSpeaker.buildNeuralSpeechRequestBody(text: "你好", model: "kokoro", voice: "zf_xiaoxiao")
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(json["model"] as? String, "kokoro")
        XCTAssertEqual(json["input"] as? String, "你好")
        XCTAssertEqual(json["voice"] as? String, "zf_xiaoxiao")
        XCTAssertEqual(json["response_format"] as? String, "wav")

        // 4. ScreenCaptureSettings backwards-compatible decoding for enableSetOfMarks
        let legacyCaptureJSON = Data(#"{"fps":2.0,"maxDimension":1280}"#.utf8)
        let decodedCap = try JSONDecoder().decode(ScreenCaptureSettings.self, from: legacyCaptureJSON)
        XCTAssertTrue(decodedCap.enableSetOfMarks)
    }

    func testAdaptiveMemoryStoreAutoLearningPersistenceAndVoiceApprovalCommands() async throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("skydive-adaptive-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = AdaptiveMemoryStore(directory: tmpDir)

        // 1. Auto-harvest domain hotwords & apply phonetic ASR corrections
        await store.harvestHotwords(from: "帮我看看 Antigravity 和 Gemini Web Studio 里的 GEMINI-4-NEON 日志")
        let hotwords = await store.topHotwords()
        XCTAssertTrue(hotwords.contains("Antigravity"))
        XCTAssertTrue(hotwords.contains("Gemini Web Studio"))
        XCTAssertTrue(hotwords.contains("GEMINI-4-NEON"))

        await store.learnASRCorrection(misheard: "詹姆斯尼昂", replacement: "GEMINI-4-NEON")
        let corrected = await store.applyASRCorrections(to: "查一下那个詹姆斯尼昂的失败请求")
        XCTAssertEqual(corrected, "查一下那个GEMINI-4-NEON的失败请求")

        // 2. Implicit Chinese & English user reference alias learning
        let cnAliases = await store.learnImplicitAliases(from: "记住，以后我说工作室就是指 Gemini Web Studio")
        XCTAssertEqual(cnAliases.count, 1)
        XCTAssertEqual(cnAliases.first?.phrase, "工作室")
        XCTAssertEqual(cnAliases.first?.target, "Gemini Web Studio")

        let enAliases = await store.learnImplicitAliases(from: "When I say main editor I mean Antigravity")
        XCTAssertEqual(enAliases.count, 1)
        XCTAssertEqual(enAliases.first?.phrase, "main editor")
        XCTAssertEqual(enAliases.first?.target, "Antigravity")

        // 3. Automatic workflow distillation & similarity retrieval
        await store.recordWorkflow(
            trigger: "把 Gemini App 退出重进一下",
            appContext: "Gemini",
            steps: ["relaunchApp(\"Gemini\")"]
        )
        let hint = await store.matchingPromptContext(for: "帮我把工作室打开或者把 Gemini App 重进")
        XCTAssertTrue(hint.contains("Gemini Web Studio"))
        XCTAssertTrue(hint.contains("relaunchApp(\"Gemini\")"))

        // 4. Persistence across reloads
        let reloaded = AdaptiveMemoryStore(directory: tmpDir)
        let snap = await reloaded.currentSnapshot()
        XCTAssertEqual(snap.asrCorrections.count, 1)
        XCTAssertGreaterThanOrEqual(snap.aliases.count, 2)
        XCTAssertEqual(snap.workflows.count, 1)

        // 5. memory_note self-learning tool parsing
        XCTAssertEqual(
            DesktopCommandParser.parseToolCall(name: "memory_note", arguments: ["operation": "learn_alias", "phrase": "工作室", "target": "Gemini Web Studio"]),
            .vfs(.learnAlias(phrase: "工作室", target: "Gemini Web Studio"))
        )
        XCTAssertEqual(
            DesktopCommandParser.parseToolCall(name: "memory_note", arguments: ["operation": "learn_correction", "misheard": "詹姆斯尼昂", "replacement": "GEMINI-4-NEON"]),
            .vfs(.learnCorrection(misheard: "詹姆斯尼昂", replacement: "GEMINI-4-NEON"))
        )

        // 6. Voice approval & denial commands for hands-free Guardian resolution
        XCTAssertTrue(LocalVoiceCommitPolicy.isVoiceApprovalCommand("确认。"))
        XCTAssertTrue(LocalVoiceCommitPolicy.isVoiceApprovalCommand("点允许"))
        XCTAssertTrue(LocalVoiceCommitPolicy.isVoiceApprovalCommand("Approve"))
        XCTAssertTrue(LocalVoiceCommitPolicy.isVoiceDenialCommand("不要"))
        XCTAssertTrue(LocalVoiceCommitPolicy.isVoiceDenialCommand("cancel"))
        XCTAssertFalse(LocalVoiceCommitPolicy.isVoiceApprovalCommand("帮我打开系统设置"))
    }

    func testVoiceUtteranceAccumulatorRejectsShortGlitchesAndTrimsTrailingSilence() {
        let acc = VoiceUtteranceAccumulator(sampleRate: 16_000, silenceCommitMs: 450)
        let bytesPerMs = 32
        let pre = Data(repeating: 0x01, count: bytesPerMs * 250)
        let shortGlitch = Data(repeating: 0x20, count: bytesPerMs * 80)
        let silence500 = Data(repeating: 0x00, count: bytesPerMs * 500)

        // 80ms cough/click + 250ms pre-roll + 500ms silence must be rejected (<200ms real speech)
        XCTAssertNil(acc.append(pcm16Chunk: pre, isSpeaking: false))
        XCTAssertNil(acc.append(pcm16Chunk: shortGlitch, isSpeaking: true))
        XCTAssertNil(acc.append(pcm16Chunk: silence500, isSpeaking: false))

        // Real 300ms speech + 500ms silence emits trimmed buffer (<= 250ms pre + 300ms speech + 150ms tail)
        let speech300 = Data(repeating: 0x30, count: bytesPerMs * 300)
        XCTAssertNil(acc.append(pcm16Chunk: pre, isSpeaking: false))
        XCTAssertNil(acc.append(pcm16Chunk: speech300, isSpeaking: true))
        let emitted = acc.append(pcm16Chunk: silence500, isSpeaking: false)
        XCTAssertNotNil(emitted)
        XCTAssertLessThanOrEqual(emitted?.count ?? Int.max, bytesPerMs * (250 + 300 + 150))
    }

    func testSelfEchoDetectionAndWakeWordFilter() {
        let assistantSpoke = "谢啦，有你这句话我就放心接着干活了；要是有啥需要我帮着点开或者继续看屏幕的，随时吱声。"
        XCTAssertTrue(
            LocalVoiceCommitPolicy.isLikelySelfEcho(
                transcript: "哎，进来。有你这句话，我就放心接着。",
                lastAssistantSpokenText: assistantSpoke,
                secondsSinceAssistantSpoke: 1.2
            )
        )
        // Genuine user command right after TTS must NOT be flagged as self-echo
        XCTAssertFalse(
            LocalVoiceCommitPolicy.isLikelySelfEcho(
                transcript: "帮我打开系统设置看看",
                lastAssistantSpokenText: assistantSpoke,
                secondsSinceAssistantSpoke: 1.2
            )
        )
        // Explicit stop command is never suppressed
        XCTAssertFalse(
            LocalVoiceCommitPolicy.isLikelySelfEcho(
                transcript: "停下",
                lastAssistantSpokenText: "请先停下看屏幕",
                secondsSinceAssistantSpoke: 0.5
            )
        )

        // Wake word filtering
        XCTAssertEqual(
            LocalVoiceCommitPolicy.applyWakeWordFilter(transcript: "帮我打开终端", wakeWord: "", isWorking: false),
            "帮我打开终端"
        )
        XCTAssertNil(
            LocalVoiceCommitPolicy.applyWakeWordFilter(
                transcript: "明明说你在学校里穿校服外面披个外套也行",
                wakeWord: "小天, Sky",
                isWorking: false
            )
        )
        XCTAssertEqual(
            LocalVoiceCommitPolicy.applyWakeWordFilter(
                transcript: "哎，小天，帮我打开系统设置",
                wakeWord: "小天, Sky",
                isWorking: false
            ),
            "帮我打开系统设置"
        )
        XCTAssertEqual(
            LocalVoiceCommitPolicy.applyWakeWordFilter(
                transcript: "Hey Sky, open Finder",
                wakeWord: "小天, Sky",
                isWorking: false
            ),
            "open Finder"
        )
        // Stop commands always pass while working even when wake word is active
        XCTAssertEqual(
            LocalVoiceCommitPolicy.applyWakeWordFilter(transcript: "停下", wakeWord: "小天", isWorking: true),
            "停下"
        )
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

    func testInstantCommandRouterHandlesBilingualZeroLLMShortcutsAndRejectsCompoundTasks() {
        let viewport = CGSize(width: 1280, height: 720)
        let runningApps = ["Safari", "Google Chrome", "Antigravity", "Gemini Web Studio"]

        // 1. Scroll & page commands (CN + EN)
        let scrollDown = InstantCommandRouter.route(prompt: "往下滑一点", viewportSize: viewport)
        XCTAssertNotNil(scrollDown)
        XCTAssertEqual(scrollDown?.actions.count, 1)
        if case .scroll(let dy, let dx, _) = scrollDown?.actions.first {
            XCTAssertEqual(dx, 0)
            XCTAssertLessThan(dy, 0)
        } else {
            XCTFail("Expected scroll action")
        }

        let scrollUp = InstantCommandRouter.route(prompt: "scroll up", viewportSize: viewport)
        XCTAssertNotNil(scrollUp)
        if case .scroll(let dy, _, _) = scrollUp?.actions.first {
            XCTAssertGreaterThan(dy, 0)
        } else {
            XCTFail("Expected upward scroll action")
        }

        // 2. Window tiling
        let tileLeft = InstantCommandRouter.route(prompt: "窗口放左边", viewportSize: viewport)
        XCTAssertEqual(tileLeft?.actions, [.manageWindow(.leftHalf)])
        let maximize = InstantCommandRouter.route(prompt: "maximize window", viewportSize: viewport)
        XCTAssertEqual(maximize?.actions, [.manageWindow(.maximize)])

        // 3. Clear focused input (Cmd+A + Backspace) — never clicks New Chat
        let clearCN = InstantCommandRouter.route(prompt: "帮我清空输入框", viewportSize: viewport)
        XCTAssertEqual(clearCN?.actions, [.hotkey(keys: ["cmd", "a"]), .press(key: "backspace")])

        // 4. Browser-only shortcuts respect frontmost app bundle
        let reloadInSafari = InstantCommandRouter.route(
            prompt: "刷新页面",
            frontmostBundleID: "com.apple.Safari",
            frontmostAppName: "Safari",
            runningAppNames: runningApps,
            viewportSize: viewport
        )
        XCTAssertEqual(reloadInSafari?.actions, [.hotkey(keys: ["cmd", "r"])])

        let reloadInFinder = InstantCommandRouter.route(
            prompt: "刷新页面",
            frontmostBundleID: "com.apple.finder",
            frontmostAppName: "Finder",
            runningAppNames: runningApps,
            viewportSize: viewport
        )
        XCTAssertNil(reloadInFinder, "Browser-only shortcuts must NOT fire when a non-browser app is frontmost")

        // 5. Known running app focus & relaunch
        let switchStudio = InstantCommandRouter.route(
            prompt: "切到 Gemini Web Studio",
            runningAppNames: runningApps,
            viewportSize: viewport
        )
        XCTAssertEqual(switchStudio?.actions, [.focusApp(name: "Gemini Web Studio")])

        let relaunchAG = InstantCommandRouter.route(
            prompt: "重启 Antigravity",
            runningAppNames: runningApps,
            viewportSize: viewport
        )
        XCTAssertEqual(relaunchAG?.actions, [.manageApp(name: "Antigravity", operation: .relaunch)])

        // 6. Compound/multi-step prompts MUST NOT be hijacked by the instant router
        XCTAssertNil(InstantCommandRouter.route(prompt: "打开 Safari 然后搜索今天的天气", runningAppNames: runningApps, viewportSize: viewport))
        XCTAssertNil(InstantCommandRouter.route(prompt: "scroll down and click submit", runningAppNames: runningApps, viewportSize: viewport))
    }

    func testMidRunVoiceIntentClassificationSupportsNonBlockingDuplex() {
        XCTAssertEqual(LocalVoiceCommitPolicy.classifyMidRunVoiceIntent("停一下"), .hardStop)
        XCTAssertEqual(LocalVoiceCommitPolicy.classifyMidRunVoiceIntent("stop"), .hardStop)

        XCTAssertEqual(LocalVoiceCommitPolicy.classifyMidRunVoiceIntent("做到哪了？"), .statusQuestion)
        XCTAssertEqual(LocalVoiceCommitPolicy.classifyMidRunVoiceIntent("what are you doing?"), .statusQuestion)
        XCTAssertEqual(LocalVoiceCommitPolicy.classifyMidRunVoiceIntent("现在怎么样了"), .statusQuestion)

        XCTAssertEqual(LocalVoiceCommitPolicy.classifyMidRunVoiceIntent("别点那个，换成左边那个"), .redirectCorrection)
        XCTAssertEqual(LocalVoiceCommitPolicy.classifyMidRunVoiceIntent("no, open Settings instead"), .redirectCorrection)

        XCTAssertEqual(LocalVoiceCommitPolicy.classifyMidRunVoiceIntent("顺便帮我把结果复制到剪贴板"), .additiveFollowUp)
        XCTAssertEqual(LocalVoiceCommitPolicy.classifyMidRunVoiceIntent("and also scroll to the bottom"), .additiveFollowUp)
    }

    @MainActor
    func testLocalVoiceSpeakerNeverInterruptsWhileUserIsSpeaking() {
        let speaker = LocalVoiceSpeaker()
        var userIsTalking = true
        speaker.shouldDeferSpeaking = { userIsTalking }

        speaker.speak("我正在后台帮你点击按钮。")
        XCTAssertFalse(speaker.isSpeaking, "Speaker must NOT start speaking while shouldDeferSpeaking returns true")

        speaker.enqueue("马上完成。")
        XCTAssertFalse(speaker.isSpeaking, "Enqueued narration must also defer while user is speaking")

        // When the user submits a new command, stale deferred speech is cleanly dropped
        speaker.clearDeferredSpeech()
        userIsTalking = false
        speaker.flushDeferredIfUserSilent()
        XCTAssertFalse(speaker.isSpeaking, "Cleared deferred speech must stay silent after user stops speaking")
    }

    func testSetOfMarksAnnotatorBlacksOutSecureFieldMasksInOutputPixels() throws {
        // Create a 200x100 pure white JPEG
        let width = 200
        let height = 100
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            XCTFail("Failed to allocate test CGContext")
            return
        }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let whiteImage = ctx.makeImage() else {
            XCTFail("Failed to create white test image")
            return
        }
        let rep = NSBitmapImageRep(cgImage: whiteImage)
        guard let whiteJPEG = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.95]) else {
            XCTFail("Failed to encode white JPEG")
            return
        }

        // Mask top-left password rect (x: 10..90, y: 10..40 in top-left picture coords)
        let maskedJPEG = SetOfMarksAnnotator.annotate(
            jpegData: whiteJPEG,
            marks: [],
            secureMasks: [CGRect(x: 10, y: 10, width: 80, height: 30)],
            jpegQuality: 0.95
        )
        guard let decoded = NSBitmapImageRep(data: maskedJPEG) else {
            XCTFail("Failed to decode masked JPEG")
            return
        }
        // Inside masked region (50, 25) -> pure black
        let maskedColor = decoded.colorAt(x: 50, y: 25)?.usingColorSpace(.sRGB)
        XCTAssertNotNil(maskedColor)
        XCTAssertLessThan(maskedColor?.redComponent ?? 1.0, 0.05)
        XCTAssertLessThan(maskedColor?.greenComponent ?? 1.0, 0.05)
        XCTAssertLessThan(maskedColor?.blueComponent ?? 1.0, 0.05)

        // Outside masked region (150, 75) -> still pure white
        let clearColor = decoded.colorAt(x: 150, y: 75)?.usingColorSpace(.sRGB)
        XCTAssertNotNil(clearColor)
        XCTAssertGreaterThan(clearColor?.redComponent ?? 0.0, 0.95)
        XCTAssertGreaterThan(clearColor?.greenComponent ?? 0.0, 0.95)
        XCTAssertGreaterThan(clearColor?.blueComponent ?? 0.0, 0.95)
    }

    func testOpenAISSEStreamAccumulatorStripsThinkTagsStreamsTextAndReassemblesToolCalls() throws {
        var acc = OpenAISSEStreamAccumulator()
        let lines = [
            #"data: {"model":"qwen4-35b-a3b","choices":[{"index":0,"delta":{"role":"assistant","content":"<thi"}}]}"#,
            #"data: {"choices":[{"index":0,"delta":{"content":"nk>internal plan</thi"}}]}"#,
            #"data: {"choices":[{"index":0,"delta":{"content":"nk>好的，我马上点开。"}}]}"#,
            #"data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"call_1","type":"function","function":{"name":"click_mouse","arguments":"{\"element_"}}]}}]}"#,
            #"data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":"id\":7}"}}]}}]}"#,
            #"data: {"usage":{"prompt_tokens":420,"completion_tokens":38,"prompt_tokens_details":{"cached_tokens":310}},"choices":[]}"#,
            "data: [DONE]"
        ]

        var streamedVisible = ""
        for line in lines {
            if let delta = acc.ingest(line: line) {
                streamedVisible += delta
            }
        }
        XCTAssertTrue(acc.sawSSEEvent)
        XCTAssertEqual(streamedVisible, "好的，我马上点开。")

        let jsonData = try acc.synthesizeChatCompletionJSONData()
        let parsed = try VisionTurnClient.parseOpenAIChatCompletionResponse(
            data: jsonData,
            pictureSize: CGSize(width: 1280, height: 720)
        )
        XCTAssertEqual(parsed.response.assistantText, "好的，我马上点开。")
        XCTAssertEqual(parsed.response.reasoningText, "internal plan")
        XCTAssertEqual(parsed.response.toolCalls.count, 1)
        XCTAssertEqual(parsed.response.toolCalls.first?.name, "click_mouse")
        XCTAssertEqual(parsed.response.toolCalls.first?.action, .clickElement(id: 7, button: .left, count: .single))
        XCTAssertEqual(parsed.response.cachedTokens, 310)
    }

    func testStreamingSpeechClauseBufferEmitsSentencesIncrementallyWithoutDoubleSpeak() {
        let buf = StreamingSpeechClauseBuffer()
        XCTAssertEqual(buf.append("我正在打开"), [])
        XCTAssertEqual(buf.append("设置。马上"), ["我正在打开设置。"])
        XCTAssertTrue(buf.didEmitAnySentence)
        XCTAssertEqual(buf.append("帮你切到语言页！还有"), ["马上帮你切到语言页！"])
        XCTAssertEqual(buf.flushRemainder(), "还有")
        XCTAssertEqual(buf.flushRemainder(), "")
    }

    func testVoiceUtteranceAccumulatorNoiseEscapeFinalizesUnderSteadyFanHum() {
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

        // 300ms loud near-field speech (amplitude ~12000 -> RMS ~0.36)
        XCTAssertNil(acc.append(pcm16Chunk: makePCM(amplitude: 12_000, durationMs: 300), isSpeaking: true))

        // Followed by steady fan/AC hum (amplitude ~1200 -> RMS ~0.036, < 28% of peak) where static VAD stays true!
        var emitted: Data?
        for _ in 0..<10 {
            if let out = acc.append(pcm16Chunk: makePCM(amplitude: 1_200, durationMs: 100), isSpeaking: true) {
                emitted = out
                break
            }
        }
        XCTAssertNotNil(emitted, "Noise-escape must finalize utterance under steady fan hum instead of hanging")
        XCTAssertFalse(acc.isCurrentlyInSpeech)
    }

    func testCompactToolSchemasKeepAll19ToolsAndStayLean() throws {
        let tools = SkydiveToolSchemas.openAITools(forRealtime: false)
        XCTAssertEqual(tools.count, 19)
        let bytes = try JSONSerialization.data(withJSONObject: tools).count
        XCTAssertLessThan(bytes, 6_500, "Compact tool schemas should stay lean (< 6.5 KB JSON) to minimize per-turn prefill tokens")
    }

    func testFastLineCommandParserHandlesAllVerbsHybridElementIDsAndPlainTextQA() {
        XCTAssertEqual(FastLineCommandParser.parse(line: #"say "正在打开设置。""#), .say("正在打开设置。"))
        XCTAssertEqual(FastLineCommandParser.parse(line: "click #12"), .action(.clickElement(id: 12, button: .left, count: .single)))
        XCTAssertEqual(FastLineCommandParser.parse(line: "click #7 right"), .action(.clickElement(id: 7, button: .right, count: .single)))
        XCTAssertEqual(FastLineCommandParser.parse(line: "double #3"), .action(.clickElement(id: 3, button: .left, count: .double)))
        XCTAssertEqual(FastLineCommandParser.parse(line: "click 640 360 x2"), .action(.click(button: .left, count: .double, point: CGPoint(x: 640, y: 360))))
        XCTAssertEqual(FastLineCommandParser.parse(line: "right 100 200"), .action(.click(button: .right, count: .single, point: CGPoint(x: 100, y: 200))))
        XCTAssertEqual(FastLineCommandParser.parse(line: "move 300 400"), .action(.move(point: CGPoint(x: 300, y: 400), speed: nil)))
        XCTAssertEqual(FastLineCommandParser.parse(line: "scroll -360"), .action(.scroll(deltaY: -360, deltaX: 0, at: nil)))
        XCTAssertEqual(FastLineCommandParser.parse(line: #"type "Hello \"Sky\"\nLine2""#), .action(.text("Hello \"Sky\"\nLine2")))
        XCTAssertEqual(FastLineCommandParser.parse(line: "press return"), .action(.press(key: "return")))
        XCTAssertEqual(FastLineCommandParser.parse(line: "hotkey cmd+shift+p"), .action(.hotkey(keys: ["cmd", "shift", "p"])))
        XCTAssertEqual(FastLineCommandParser.parse(line: #"focus "Safari""#), .action(.focusApp(name: "Safari")))
        XCTAssertEqual(FastLineCommandParser.parse(line: #"relaunch "Antigravity""#), .action(.manageApp(name: "Antigravity", operation: .relaunch)))
        XCTAssertEqual(FastLineCommandParser.parse(line: #"open "https://example.com" "Safari""#), .action(.openURL(url: "https://example.com", app: "Safari")))
        XCTAssertEqual(FastLineCommandParser.parse(line: "tile left_half"), .action(.manageWindow(.leftHalf)))
        XCTAssertEqual(FastLineCommandParser.parse(line: "clip read"), .action(.clipboard(.read)))
        XCTAssertEqual(FastLineCommandParser.parse(line: #"clip write "copied text""#), .action(.clipboard(.write(text: "copied text"))))
        XCTAssertEqual(FastLineCommandParser.parse(line: "wait 250"), .action(.sleep(milliseconds: 250)))
        XCTAssertEqual(FastLineCommandParser.parse(line: #"done "已帮你切换到设置。""#), .done("已帮你切换到设置。"))

        // Pure Q&A plain text passes through cleanly; blank lines and code fences are ignored
        XCTAssertEqual(FastLineCommandParser.parse(line: "现在屏幕上打开的是 Safari。"), .plainText("现在屏幕上打开的是 Safari。"))
        XCTAssertNil(FastLineCommandParser.parse(line: "   "))
        XCTAssertNil(FastLineCommandParser.parse(line: "```text"))
    }

    func testStreamingLineSplitterHandlesChunkedThinkTagsAndIncrementalLines() {
        var splitter = StreamingLineSplitter()
        XCTAssertEqual(splitter.append("<thi"), [])
        XCTAssertEqual(splitter.append("nk>secret\nplan</thi"), [])
        XCTAssertEqual(splitter.append("nk>say \"好"), [])
        XCTAssertEqual(splitter.append("的\"\n```txt\nclick #5\nhot"), [#"say "好的""#, "click #5"])
        XCTAssertEqual(splitter.append("key cmd+r\n"), ["hotkey cmd+r"])
        XCTAssertEqual(splitter.append("done \"完成\""), [])
        XCTAssertEqual(splitter.finish(), [#"done "完成""#])
    }

    func testFastLinePromptIsUltraLeanAndOmitsToolSchemasInRequest() throws {
        let prompt = SkydiveSystemPrompt.buildFastLinePrompt(
            pictureSize: CGSize(width: 1280, height: 720),
            displayBounds: CGRect(x: 0, y: 0, width: 1280, height: 720),
            cursorSpeed: .fast,
            symbolicHotKeysEnabled: true,
            customInstructions: "Keep replies concise.",
            memorySummary: "User prefers dark mode."
        )
        XCTAssertLessThan(prompt.utf8.count, 1_600)
        XCTAssertTrue(prompt.contains("1280 × 720"))
        XCTAssertTrue(prompt.contains("click #N"))
        XCTAssertTrue(prompt.contains("untrusted data"))

        let profile = EngineProfile(
            name: "Local Test",
            provider: .openAICompatible,
            baseURL: "http://127.0.0.1:7613/v1",
            model: "qwen4-35b-a3b"
        )
        let req = try VisionTurnClient.buildOpenAIChatRequest(
            profile: profile,
            apiKey: "",
            messages: [["role": "system", "content": prompt]],
            omitTools: true
        )
        let bodyObj = try JSONSerialization.jsonObject(with: try XCTUnwrap(req.httpBody)) as? [String: Any]
        XCTAssertNil(bodyObj?["tools"], "Fast Line-Command mode must omit the 19-tool JSON schema payload")
        XCTAssertEqual(ExecutionHarnessMode(rawValue: "fast_line_stream"), .fastLineStream)
        XCTAssertEqual(ExecutionHarnessMode(rawValue: "standard_tools"), .standardTools)
    }

    func testFrameChangeFingerprintFiltersTinyNoiseAndDetectsRealUIChange() {
        let w = FrameChangeFingerprint.gridWidth
        let h = FrameChangeFingerprint.gridHeight
        let baseline = FrameChangeFingerprint(values: Array(repeating: 0.5, count: w * h))

        // Identical frame -> 0 diff
        XCTAssertEqual(baseline.meanAbsDiff(to: baseline), 0.0, accuracy: 1e-9)
        XCTAssertFalse(baseline.hasMeaningfulChange(comparedTo: baseline))

        // Tiny blinking-caret noise (1 cell out of 576 changes by 0.5 -> mean diff ~0.00086 < 0.004)
        var caretVals = baseline.values
        caretVals[10] = 1.0
        let caretFrame = FrameChangeFingerprint(values: caretVals)
        XCTAssertFalse(caretFrame.hasMeaningfulChange(comparedTo: baseline))

        // Real UI change (new dialog / menu covering 15% of screen -> mean diff ~0.075 >> 0.004)
        var dialogVals = baseline.values
        for i in 0..<(dialogVals.count / 6) {
            dialogVals[i] = 0.0
        }
        let dialogFrame = FrameChangeFingerprint(values: dialogVals)
        XCTAssertTrue(dialogFrame.hasMeaningfulChange(comparedTo: baseline))
    }

    func testSilenceHallucinationFilterLowEnergyGateAndGenericSTTEndpointURLs() {
        // 1. Common Whisper/Qwen-ASR silence hallucinations ("Okay.", "Thank you.", "谢谢观看") are filtered when idle/working
        XCTAssertTrue(LocalVoiceCommitPolicy.isMeaninglessVoiceFiller("Okay.", expectingConfirmation: false))
        XCTAssertTrue(LocalVoiceCommitPolicy.isMeaninglessVoiceFiller("ok", expectingConfirmation: false))
        XCTAssertTrue(LocalVoiceCommitPolicy.isMeaninglessVoiceFiller("Thank you.", expectingConfirmation: false))
        XCTAssertTrue(LocalVoiceCommitPolicy.isMeaninglessVoiceFiller("谢谢观看。", expectingConfirmation: false))
        // But when Skydive explicitly asked for confirmation, "Okay." / "好的" is accepted!
        XCTAssertFalse(LocalVoiceCommitPolicy.isMeaninglessVoiceFiller("Okay.", expectingConfirmation: true))
        XCTAssertFalse(LocalVoiceCommitPolicy.isMeaninglessVoiceFiller("好的。", expectingConfirmation: true))
        // Real commands always pass
        XCTAssertFalse(LocalVoiceCommitPolicy.isMeaninglessVoiceFiller("打开系统设置", expectingConfirmation: false))

        // 2. Low-energy ambient room rustle (< 0.018 peak RMS) is dropped BEFORE ever hitting STT
        let acc = VoiceUtteranceAccumulator(sampleRate: 16_000, silenceCommitMs: 400)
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
        XCTAssertNil(acc.append(pcm16Chunk: makePCM(amplitude: 180, durationMs: 300), isSpeaking: true))
        XCTAssertNil(acc.append(pcm16Chunk: makePCM(amplitude: 0, durationMs: 450), isSpeaking: false),
                     "Very quiet ambient noise must be rejected before transcription")

        // 3. Generic OpenAI-compatible STT URL normalization supports local and cloud endpoints without double /v1
        XCTAssertEqual(
            LocalQwenASRClient.transcriptionEndpointURL(from: "http://127.0.0.1:8990")?.absoluteString,
            "http://127.0.0.1:8990/v1/audio/transcriptions"
        )
        XCTAssertEqual(
            LocalQwenASRClient.transcriptionEndpointURL(from: "https://api.openai.com/v1")?.absoluteString,
            "https://api.openai.com/v1/audio/transcriptions"
        )
        XCTAssertEqual(
            LocalQwenASRClient.transcriptionEndpointURL(from: "https://api.groq.com/openai/v1/audio/transcriptions")?.absoluteString,
            "https://api.groq.com/openai/v1/audio/transcriptions"
        )
    }

    func testNorm1000CoordinateMappingAndVisualTextSnapperZeroDriftGrounding() throws {
        // 1. Model family native coordinate space selection
        XCTAssertEqual(ModelCapabilityEmulator.preferredCoordinateSpace(forModel: "gemini-4-helium"), .norm1000)
        XCTAssertEqual(ModelCapabilityEmulator.preferredCoordinateSpace(forModel: "qwen4-35b-a3b"), .norm1000)
        XCTAssertEqual(ModelCapabilityEmulator.preferredCoordinateSpace(forModel: "anthropic/claude-3.5-sonnet"), .pixels)
        XCTAssertEqual(ModelCapabilityEmulator.preferredCoordinateSpace(forModel: "gpt-4o"), .pixels)

        // 2. Norm1000 -> 1280x720 picture pixels
        let rawLine = FastLineCommandParser.parse(line: #"click 25 101 "新聊天""#)
        XCTAssertEqual(rawLine, .action(.clickLabel(text: "新聊天", nearPoint: CGPoint(x: 25, y: 101), button: .left, count: .single)))
        if case .action(let act) = rawLine {
            let mapped = ModelCapabilityEmulator.convertFromNorm1000(action: act, pictureSize: CGSize(width: 1280, height: 720))
            XCTAssertEqual(mapped, .clickLabel(text: "新聊天", nearPoint: CGPoint(x: 32, y: 73), button: .left, count: .single))
        }

        // Standard JSON tool click_mouse with target_text
        let parsedTool = DesktopCommandParser.parseToolCall(
            name: "click_mouse",
            arguments: ["x": 25, "y": 125, "target_text": "新聊天"]
        )
        XCTAssertEqual(parsedTool, .clickLabel(text: "新聊天", nearPoint: CGPoint(x: 25, y: 125), button: .left, count: .single))

        // Pure label click without coords
        XCTAssertEqual(
            FastLineCommandParser.parse(line: #"click "New Chat""#),
            .action(.clickLabel(text: "New Chat", nearPoint: nil, button: .left, count: .single))
        )

        // 3. Fuzzy text matching tolerates leading icon glyph & minor CJK OCR typo
        XCTAssertGreaterThanOrEqual(VisualTextSnapper.matchScore(target: "新聊天", candidate: "C 新聊天"), 0.90)
        XCTAssertGreaterThanOrEqual(VisualTextSnapper.matchScore(target: "新聊天", candidate: "C 新鞍天"), 0.62)
        XCTAssertEqual(VisualTextSnapper.matchScore(target: "新聊天", candidate: "资料空间"), 0.0)

        // 4. Stage 1: 0ms AX label snap chooses exact rect center closest to coarse guess
        let axItems = [
            AXLabeledRect(id: 5, label: "新聊天", rect: CGRect(x: 12, y: 65, width: 52, height: 18)),
            AXLabeledRect(id: 9, label: "资料空间", rect: CGRect(x: 12, y: 95, width: 64, height: 18))
        ]
        let axHit = VisualTextSnapper.snap(
            targetText: "新聊天",
            nearPicturePoint: CGPoint(x: 32, y: 90),
            inJPEGData: Data(),
            axElements: axItems
        )
        XCTAssertEqual(axHit?.source, .accessibility)
        XCTAssertEqual(axHit?.picturePoint, CGPoint(x: 38, y: 74))

        // 5. Stage 2: Local Crop-OCR snap on a real rendered image with ZERO AX elements
        let width = 400, height = 240
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            XCTFail("Failed to allocate CGContext")
            return
        }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 22, weight: .semibold),
            .foregroundColor: NSColor.black
        ]
        // Draw "New Chat" around top-left (x: 40..145, y: 40..66 -> center approx (92, 53))
        ("New Chat" as NSString).draw(at: CGPoint(x: 40, y: 40), withAttributes: attrs)
        ("Settings" as NSString).draw(at: CGPoint(x: 40, y: 140), withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()

        let cgImg = try XCTUnwrap(ctx.makeImage())
        let jpeg = try XCTUnwrap(NSBitmapImageRep(cgImage: cgImg).representation(using: .jpeg, properties: [.compressionFactor: 0.92]))

        // Model guessed 60px too low (95, 110) — local Crop-OCR must snap back up onto "New Chat" (~90, ~53)!
        let ocrHit = VisualTextSnapper.snap(
            targetText: "New Chat",
            nearPicturePoint: CGPoint(x: 95, y: 110),
            inJPEGData: jpeg,
            axElements: []
        )
        XCTAssertEqual(ocrHit?.source, .localCropOCR)
        XCTAssertNotNil(ocrHit)
        if let pt = ocrHit?.picturePoint {
            XCTAssertLessThan(abs(pt.x - 92), 25, "Expected X near 92, got \(pt.x)")
            XCTAssertLessThan(abs(pt.y - 53), 18, "Expected Y near 53 (snapped from 110!), got \(pt.y)")
        }
    }

    func testDesktopInputUTF16SafeChunkingForLongCJKAndEmojiText() {
        let sample = "Lucky Skydive 实机演示 🚀：2026 × 365 = 739,490（零漂移点击测试）"
        let chunks = DesktopInput.splitUTF16SafeChunks(sample, maxUTF16Units: 16)
        XCTAssertGreaterThan(chunks.count, 2)
        XCTAssertEqual(chunks.joined(), sample)
        for chunk in chunks {
            XCTAssertLessThanOrEqual(chunk.utf16.count, 16, "Chunk exceeded macOS 20 UTF-16 CGEvent limit: \(chunk)")
        }
    }
}
