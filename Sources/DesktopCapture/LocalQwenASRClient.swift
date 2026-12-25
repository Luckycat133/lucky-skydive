import AVFoundation
import Foundation
import SkydiveSupport

public struct LocalVoiceASRSettings: Codable, Hashable, Sendable {
    public static let vadSpeechThresholdRange: ClosedRange<Float> = 0.02...0.35
    public static let silenceCommitMsRange: ClosedRange<Int> = 250...2000
    public static let defaultVadSpeechThreshold: Float = 0.075
    public static let defaultSilenceCommitMs: Int = 450
    public static let defaultAllowAppleOfflineFallback: Bool = true
    public static let defaultEnableVoiceProcessing: Bool = true
    public static let keychainCredentialID = UUID(uuidString: "A4D53E19-6E0C-4A9F-B2A1-57D8F30E1122")!

    public var enabled: Bool
    public var baseURL: String
    public var model: String
    public var language: String
    public var silenceCommitMilliseconds: Int
    public var autoStartLocalServer: Bool
    public var speakReplies: Bool
    public var vadSpeechThreshold: Float
    public var silenceCommitMs: Int
    public var allowAppleOfflineFallback: Bool
    public var enableVoiceProcessing: Bool
    public var wakeWord: String
    public var pushToTalkEnabled: Bool
    /// Optional OpenAI-compatible TTS endpoint (`POST <ttsBaseURL>/v1/audio/speech`, e.g. Kokoro / Qwen3-TTS).
    /// Leave blank to use built-in macOS sentence-streaming `AVSpeechSynthesizer`.
    public var ttsBaseURL: String
    public var ttsModel: String
    public var ttsVoice: String

    public init(
        enabled: Bool = true,
        baseURL: String = "http://127.0.0.1:8990",
        model: String = "0.6b",
        language: String = "auto",
        silenceCommitMilliseconds: Int = 450,
        autoStartLocalServer: Bool = true,
        speakReplies: Bool = true,
        vadSpeechThreshold: Float = Self.defaultVadSpeechThreshold,
        silenceCommitMs: Int = Self.defaultSilenceCommitMs,
        allowAppleOfflineFallback: Bool = Self.defaultAllowAppleOfflineFallback,
        enableVoiceProcessing: Bool = Self.defaultEnableVoiceProcessing,
        wakeWord: String = "",
        pushToTalkEnabled: Bool = false,
        ttsBaseURL: String = "",
        ttsModel: String = "kokoro",
        ttsVoice: String = "alloy"
    ) {
        self.enabled = enabled
        self.baseURL = baseURL
        self.model = model
        self.language = language
        self.silenceCommitMilliseconds = silenceCommitMilliseconds
        self.autoStartLocalServer = autoStartLocalServer
        self.speakReplies = speakReplies
        self.vadSpeechThreshold = Self.clampVadSpeechThreshold(vadSpeechThreshold)
        self.silenceCommitMs = Self.clampSilenceCommitMs(silenceCommitMs)
        self.allowAppleOfflineFallback = allowAppleOfflineFallback
        self.enableVoiceProcessing = enableVoiceProcessing
        self.wakeWord = wakeWord
        self.pushToTalkEnabled = pushToTalkEnabled
        self.ttsBaseURL = ttsBaseURL
        self.ttsModel = ttsModel
        self.ttsVoice = ttsVoice
    }

    public static func clampVadSpeechThreshold(_ value: Float) -> Float {
        guard value.isFinite else { return defaultVadSpeechThreshold }
        return min(vadSpeechThresholdRange.upperBound, max(vadSpeechThresholdRange.lowerBound, value))
    }

    public static func clampSilenceCommitMs(_ value: Int) -> Int {
        min(silenceCommitMsRange.upperBound, max(silenceCommitMsRange.lowerBound, value))
    }

    private enum CodingKeys: String, CodingKey {
        case enabled
        case baseURL
        case model
        case language
        case silenceCommitMilliseconds
        case autoStartLocalServer
        case speakReplies
        case vadSpeechThreshold
        case silenceCommitMs
        case allowAppleOfflineFallback
        case enableVoiceProcessing
        case wakeWord
        case pushToTalkEnabled
        case ttsBaseURL
        case ttsModel
        case ttsVoice
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        self.baseURL = try container.decodeIfPresent(String.self, forKey: .baseURL) ?? "http://127.0.0.1:8990"
        self.model = try container.decodeIfPresent(String.self, forKey: .model) ?? "0.6b"
        self.language = try container.decodeIfPresent(String.self, forKey: .language) ?? "auto"
        self.silenceCommitMilliseconds = try container.decodeIfPresent(Int.self, forKey: .silenceCommitMilliseconds) ?? Self.defaultSilenceCommitMs
        self.autoStartLocalServer = try container.decodeIfPresent(Bool.self, forKey: .autoStartLocalServer) ?? true
        self.speakReplies = try container.decodeIfPresent(Bool.self, forKey: .speakReplies) ?? true
        let rawThreshold = try container.decodeIfPresent(Float.self, forKey: .vadSpeechThreshold) ?? Self.defaultVadSpeechThreshold
        self.vadSpeechThreshold = Self.clampVadSpeechThreshold(rawThreshold)
        let rawSilence = try container.decodeIfPresent(Int.self, forKey: .silenceCommitMs) ?? Self.defaultSilenceCommitMs
        self.silenceCommitMs = Self.clampSilenceCommitMs(rawSilence)
        self.allowAppleOfflineFallback = try container.decodeIfPresent(Bool.self, forKey: .allowAppleOfflineFallback) ?? Self.defaultAllowAppleOfflineFallback
        self.enableVoiceProcessing = try container.decodeIfPresent(Bool.self, forKey: .enableVoiceProcessing) ?? Self.defaultEnableVoiceProcessing
        self.wakeWord = try container.decodeIfPresent(String.self, forKey: .wakeWord) ?? ""
        self.pushToTalkEnabled = try container.decodeIfPresent(Bool.self, forKey: .pushToTalkEnabled) ?? false
        self.ttsBaseURL = try container.decodeIfPresent(String.self, forKey: .ttsBaseURL) ?? ""
        self.ttsModel = try container.decodeIfPresent(String.self, forKey: .ttsModel) ?? "kokoro"
        self.ttsVoice = try container.decodeIfPresent(String.self, forKey: .ttsVoice) ?? "alloy"
    }
}

public struct LocalQwenASRHealth: Sendable, Equatable {
    public let isReachable: Bool
    public let detail: String

    public init(isReachable: Bool, detail: String) {
        self.isReachable = isReachable
        self.detail = detail
    }
}

/// Pure, testable decision rules for local Qwen3-ASR voice mode:
/// - Generation-guarded transcript commit authorization (blocks ghost runs after stop while allowing manual flush)
/// - Explicit short spoken stop-phrase detection while a task is actively running
public enum LocalVoiceCommitPolicy {
    public static func shouldCommitTranscript(
        isVoiceActive: Bool,
        isLocalVoiceMode: Bool,
        currentVoiceGeneration: UInt64,
        capturedVoiceGeneration: UInt64,
        isManualFlush: Bool,
        teardownStillValid: Bool
    ) -> Bool {
        if isManualFlush {
            return teardownStillValid
        }
        return isVoiceActive && isLocalVoiceMode && currentVoiceGeneration == capturedVoiceGeneration
    }

    public static func isVoiceStopCommand(_ raw: String) -> Bool {
        let trimmed = raw
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            .lowercased()
        guard !trimmed.isEmpty, trimmed.count <= 16 else { return false }
        let stopPhrases: Set<String> = [
            "停", "停下", "停一下", "停止", "先停", "先停下", "先停一下", "暂停", "暂停一下", "别动", "取消", "算了",
            "stop", "stop it", "halt", "pause", "cancel", "never mind"
        ]
        return stopPhrases.contains(trimmed)
    }

    /// Detects when the microphone captured Skydive's own recent TTS playback (speaker echo loop)
    /// by checking normalized substring / bigram overlap within a 5-second window.
    public static func isLikelySelfEcho(
        transcript: String,
        lastAssistantSpokenText: String,
        secondsSinceAssistantSpoke: TimeInterval
    ) -> Bool {
        guard secondsSinceAssistantSpoke >= -0.5, secondsSinceAssistantSpoke <= 5.0 else { return false }
        let normUser = normalizeForComparison(transcript)
        let normAssistant = normalizeForComparison(lastAssistantSpokenText)
        guard normUser.count >= 4, normAssistant.count >= 4 else { return false }
        // Never suppress an explicit stop command
        if isVoiceStopCommand(transcript) { return false }
        if normAssistant.contains(normUser) { return true }

        let userChars = Array(normUser)
        if userChars.count >= 5 {
            var matchedBigrams = 0
            let totalBigrams = userChars.count - 1
            for i in 0..<totalBigrams {
                let bigram = String(userChars[i...i + 1])
                if normAssistant.contains(bigram) {
                    matchedBigrams += 1
                }
            }
            return Double(matchedBigrams) / Double(totalBigrams) >= 0.58
        }
        return false
    }

    /// Optional wake-word / prefix gate for shared or noisy rooms.
    /// When `wakeWord` is empty, all transcripts pass through untouched.
    /// When `wakeWord` is set (comma-separated aliases supported, e.g. `"小天, Sky"`),
    /// only utterances starting with a wake word (or explicit stop commands while working) pass.
    public static func applyWakeWordFilter(
        transcript: String,
        wakeWord: String,
        isWorking: Bool
    ) -> String? {
        let trimmedTranscript = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTranscript.isEmpty else { return nil }

        let aliases = wakeWord
            .split(whereSeparator: { $0 == "," || $0 == "，" || $0 == ";" || $0 == "；" || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !aliases.isEmpty else { return trimmedTranscript }

        if isWorking && isVoiceStopCommand(trimmedTranscript) {
            return trimmedTranscript
        }

        // Strip common leading interjections/punctuation before checking wake word prefix
        var candidate = trimmedTranscript.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
        let leadingFillers = ["哎", "诶", "喂", "嗯", "啊", "hey ", "hi ", "ok ", "okay "]
        let lowerCand = candidate.lowercased()
        for filler in leadingFillers {
            if lowerCand.hasPrefix(filler) {
                let dropped = String(candidate.dropFirst(filler.count))
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
                if !dropped.isEmpty {
                    candidate = dropped
                    break
                }
            }
        }

        let lowerCandidate = candidate.lowercased()
        for alias in aliases {
            let lowerAlias = alias.lowercased()
            if lowerCandidate.hasPrefix(lowerAlias) {
                let remainder = String(candidate.dropFirst(alias.count))
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
                return remainder.isEmpty ? nil : remainder
            }
        }
        return nil
    }

    /// Rejects meaningless 1-2 character noise hallucinations AND common Whisper/Qwen-ASR silence
    /// hallucinations ("Okay.", "Thank you.", "谢谢观看", etc.), while ALWAYS preserving explicit
    /// stop commands ("停") and short confirmation replies when `expectingConfirmation == true`.
    public static func isMeaninglessVoiceFiller(_ raw: String, expectingConfirmation: Bool = false) -> Bool {
        let trimmed = raw
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            .lowercased()
        guard !trimmed.isEmpty else { return true }
        if isVoiceStopCommand(trimmed) { return false }
        let fillers: Set<String> = [
            "一", "嗯", "啊", "哦", "呃", "哎", "诶", "唔", "嘿", "喂", "呵", "哈",
            "嗯嗯", "啊啊", "哦哦", "uh", "um", "ah", "oh", "eh", "hm", "hmm", "mm", "mhm"
        ]
        if fillers.contains(trimmed) { return true }
        if !expectingConfirmation {
            let silenceHallucinations: Set<String> = [
                "ok", "okay", "thank you", "thanks", "thanks for watching", "thank you for watching",
                "bye", "bye bye", "you're welcome", "subtitles by", "amara.org",
                "好", "好的", "谢谢", "谢谢大家", "谢谢观看", "感谢观看", "请订阅", "字幕", "再见"
            ]
            if silenceHallucinations.contains(trimmed) {
                return true
            }
        }
        return false
    }

    /// Recognizes explicit spoken approval/denial phrases when a Safety Guardian card is waiting.
    /// Classifies mid-run voice utterances while a desktop task is actively executing so Skydive can
    /// listen and talk concurrently WITHOUT blindly killing background work on every spoken word.
    public enum MidRunVoiceIntent: Equatable, Sendable {
        case hardStop
        case statusQuestion
        case redirectCorrection
        case additiveFollowUp
    }

    public static func classifyMidRunVoiceIntent(_ raw: String) -> MidRunVoiceIntent {
        let trimmed = raw
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            .lowercased()
        if isVoiceStopCommand(trimmed) {
            return .hardStop
        }
        let statusMarkers = [
            "你在干嘛", "在干嘛", "在做什么", "好了吗", "弄好了吗", "完了吗", "完成了吗",
            "进度怎么样", "到哪一步了", "做到哪了", "到哪了", "现在怎么样", "怎么样了",
            "看到了吗", "能看到吗", "听得到吗", "还在听吗",
            "what are you doing", "are you done", "how is it going", "can you see", "status"
        ]
        if statusMarkers.contains(where: { trimmed.contains($0) }) && trimmed.count <= 24 {
            return .statusQuestion
        }
        let redirectMarkers = [
            "别点", "不要点", "点错了", "错了", "不是这个", "不是那个", "你在点什么", "点什么",
            "先别", "别这么", "不要这样", "刚才都点完了", "已经点完了", "不用点", "改成", "换成",
            "wrong", "not that", "don't click", "dont click", "stop clicking", "instead"
        ]
        if redirectMarkers.contains(where: { trimmed.contains($0) }) {
            return .redirectCorrection
        }
        return .additiveFollowUp
    }

    public static func isVoiceApprovalCommand(_ raw: String) -> Bool {
        let trimmed = raw
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            .lowercased()
        guard !trimmed.isEmpty, trimmed.count <= 16 else { return false }
        let phrases: Set<String> = [
            "确认", "允许", "同意", "可以", "好", "好的", "行", "继续", "批准", "执行", "点允许",
            "yes", "ok", "okay", "approve", "allow", "confirm", "proceed", "go ahead"
        ]
        return phrases.contains(trimmed)
    }

    public static func isVoiceDenialCommand(_ raw: String) -> Bool {
        let trimmed = raw
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            .lowercased()
        guard !trimmed.isEmpty, trimmed.count <= 16 else { return false }
        let phrases: Set<String> = [
            "拒绝", "不允许", "不同意", "不行", "别点", "不要", "取消", "算了",
            "no", "deny", "reject", "cancel", "don't", "dont", "stop"
        ]
        return phrases.contains(trimmed)
    }

    /// Builds a compact domain-vocabulary hint for local Qwen3-ASR so macOS app names,
    /// active window titles, learned user hotwords, and AI model names transcribe accurately.
    public static func buildASRContextPrompt(
        runningAppsSummary: String,
        activeWindowTitle: String?,
        activeModelName: String,
        learnedHotwords: [String] = []
    ) -> String {
        var terms: [String] = [
            "Skydive", "Antigravity", "Gemini", "Gemini Web Studio", "Claude", "Qwen", "OpenRouter"
        ]
        for hw in learnedHotwords.prefix(18) {
            let trimmed = hw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !terms.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                terms.append(trimmed)
            }
        }
        if !activeModelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            terms.append(activeModelName.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if let win = activeWindowTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !win.isEmpty {
            terms.append(String(win.prefix(48)))
        }
        // Extract clean display names from runningAppsSummary (strip bundle IDs in parentheses)
        for piece in runningAppsSummary.split(separator: ",").prefix(12) {
            let cleaned = piece
                .replacingOccurrences(of: "[frontmost]", with: "")
                .split(separator: "(").first.map(String.init) ?? ""
            let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !terms.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                terms.append(trimmed)
            }
        }
        return String(terms.joined(separator: ", ").prefix(420))
    }

    private static func normalizeForComparison(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics
        return String(raw.lowercased().unicodeScalars.filter { allowed.contains($0) })
    }
}

/// Encodes mono 16-bit signed little-endian PCM into standard RIFF/WAVE bytes in memory.
public enum WAVAudioEncoder {
    public static func encodePCM16Mono(_ pcmData: Data, sampleRate: Int = 16_000) -> Data {
        let numChannels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let byteRate = UInt32(sampleRate) * UInt32(numChannels) * UInt32(bitsPerSample / 8)
        let blockAlign = numChannels * (bitsPerSample / 8)
        let dataSize = UInt32(pcmData.count)
        let riffChunkSize = UInt32(36) + dataSize

        var wav = Data(capacity: 44 + pcmData.count)
        wav.append(contentsOf: [0x52, 0x49, 0x46, 0x46]) // "RIFF"
        appendLE(&wav, riffChunkSize)
        wav.append(contentsOf: [0x57, 0x41, 0x56, 0x45]) // "WAVE"
        wav.append(contentsOf: [0x66, 0x6D, 0x74, 0x20]) // "fmt "
        appendLE(&wav, UInt32(16))                        // Subchunk1Size (PCM)
        appendLE(&wav, UInt16(1))                         // AudioFormat (1 = PCM)
        appendLE(&wav, numChannels)
        appendLE(&wav, UInt32(sampleRate))
        appendLE(&wav, byteRate)
        appendLE(&wav, blockAlign)
        appendLE(&wav, bitsPerSample)
        wav.append(contentsOf: [0x64, 0x61, 0x74, 0x61]) // "data"
        appendLE(&wav, dataSize)
        wav.append(pcmData)
        return wav
    }

    private static func appendLE<T: FixedWidthInteger>(_ data: inout Data, _ value: T) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
}

/// Voice Activity Detection utterance accumulator with 250ms pre-roll, real voiced-speech gating,
/// and trailing-silence trimming so Qwen3-ASR receives crisp audio immediately after speech ends.
public final class VoiceUtteranceAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private let sampleRate: Int
    private let bytesPerMillisecond: Int
    private var silenceCommitMs: Int
    private let preRollLimitBytes: Int
    private let minVoicedDurationMs: Double
    private let minPeakSpeechRMS: Float
    private let trailingKeepBytes: Int
    private let maxUtteranceBytes: Int

    private var preRoll = Data()
    private var activeBuffer = Data()
    private var inSpeech = false
    private var silenceAccumulatedMs: Double = 0
    private var voicedDurationMs: Double = 0
    private var lastVoicedEndByteOffset: Int = 0
    /// Peak chunk RMS observed during the current utterance (for Freefall-style noise-escape endpointing).
    private var peakSpeechRMS: Float = 0
    /// Consecutive ms where audio stayed well below `peakSpeechRMS` (e.g. fan/AC hum keeping raw VAD true).
    private var noiseEscapeAccumulatedMs: Double = 0
    /// Speech ms seen since a trailing-silence countdown started but not yet confirmed as real speech.
    private var pendingResumedSpeechMs: Double = 0
    /// Peak RMS of the pending (not yet confirmed) resumed speech; merged in once speech is confirmed.
    private var pendingResumedPeakRMS: Float = 0
    /// Once trailing silence reaches this length, speech must last `resumeSpeechConfirmMs`
    /// before the countdown resets, so a stray key click or breath can't keep an utterance open.
    private static let trailingSilenceGuardMs: Double = 150
    private static let resumeSpeechConfirmMs: Double = 80

    public init(sampleRate: Int = 16_000, silenceCommitMs: Int = LocalVoiceASRSettings.defaultSilenceCommitMs) {
        self.sampleRate = sampleRate
        self.bytesPerMillisecond = max(1, (sampleRate * 2) / 1000)
        self.silenceCommitMs = LocalVoiceASRSettings.clampSilenceCommitMs(silenceCommitMs)
        self.preRollLimitBytes = self.bytesPerMillisecond * 250
        self.minVoicedDurationMs = 200
        self.minPeakSpeechRMS = 0.018
        self.trailingKeepBytes = self.bytesPerMillisecond * 150
        self.maxUtteranceBytes = self.bytesPerMillisecond * 30_000
    }

    public func updateSilenceCommitMs(_ ms: Int) {
        lock.withLock {
            silenceCommitMs = LocalVoiceASRSettings.clampSilenceCommitMs(ms)
        }
    }

    public var isCurrentlyInSpeech: Bool {
        lock.withLock { inSpeech }
    }

    public func reset() {
        lock.withLock {
            preRoll.removeAll(keepingCapacity: true)
            activeBuffer.removeAll(keepingCapacity: true)
            inSpeech = false
            silenceAccumulatedMs = 0
            voicedDurationMs = 0
            lastVoicedEndByteOffset = 0
            peakSpeechRMS = 0
            noiseEscapeAccumulatedMs = 0
            pendingResumedSpeechMs = 0
            pendingResumedPeakRMS = 0
        }
    }

    private static func pcm16RMS(_ chunk: Data) -> Float {
        let sampleCount = chunk.count / 2
        guard sampleCount > 0 else { return 0 }
        var sumSq: Double = 0
        chunk.withUnsafeBytes { raw in
            let ptr = raw.bindMemory(to: Int16.self)
            for i in 0..<sampleCount {
                let s = Double(ptr[i]) / 32768.0
                sumSq += s * s
            }
        }
        return Float(sqrt(sumSq / Double(sampleCount)))
    }

    /// Feeds one PCM16 chunk and the current VAD speaking state.
    /// Returns a completed PCM16 utterance when trailing silence exceeds `silenceCommitMs`,
    /// when steady background noise drops well below the utterance peak (Freefall noise-escape),
    /// or when max duration is reached.
    public func append(pcm16Chunk: Data, isSpeaking: Bool) -> Data? {
        guard !pcm16Chunk.isEmpty else { return nil }
        return lock.withLock {
            let chunkMs = Double(pcm16Chunk.count) / Double(bytesPerMillisecond)
            let chunkRMS = Self.pcm16RMS(pcm16Chunk)

            if isSpeaking {
                if inSpeech,
                   silenceAccumulatedMs >= Self.trailingSilenceGuardMs,
                   pendingResumedSpeechMs + chunkMs < Self.resumeSpeechConfirmMs {
                    // Possible blip during the trailing-silence countdown: keep the audio but don't reset the countdown yet.
                    activeBuffer.append(pcm16Chunk)
                    pendingResumedSpeechMs += chunkMs
                    pendingResumedPeakRMS = max(pendingResumedPeakRMS, chunkRMS)
                    return nil
                }
                // Speech confirmed: the held-back chunks were real speech, so count them too.
                let confirmedResumeMs = pendingResumedSpeechMs
                let confirmedResumePeak = pendingResumedPeakRMS
                pendingResumedSpeechMs = 0
                pendingResumedPeakRMS = 0
                if !inSpeech {
                    inSpeech = true
                    silenceAccumulatedMs = 0
                    voicedDurationMs = 0
                    peakSpeechRMS = chunkRMS
                    noiseEscapeAccumulatedMs = 0
                    activeBuffer.removeAll(keepingCapacity: true)
                    activeBuffer.append(preRoll)
                    preRoll.removeAll(keepingCapacity: true)
                } else {
                    silenceAccumulatedMs = 0
                    peakSpeechRMS = max(peakSpeechRMS, chunkRMS, confirmedResumePeak)
                    // The held-back resumed chunks (already in activeBuffer) are real speech: count them and
                    // advance the trim point past them now, before the current chunk is judged on its own.
                    // Otherwise a confirming chunk on the VAD release tail would let the commit trim cut the
                    // resumed word off entirely.
                    if confirmedResumeMs > 0, confirmedResumePeak >= peakSpeechRMS * 0.28 {
                        voicedDurationMs += confirmedResumeMs
                        lastVoicedEndByteOffset = activeBuffer.count
                    }
                }
                activeBuffer.append(pcm16Chunk)

                // Freefall-style noise-escape endpointing: if real speech occurred and energy then drops
                // well below the utterance's speech peak (e.g. constant fan/AC hum keeping static VAD pinned),
                // finalize cleanly instead of hanging until the 30s hard cap.
                let isRelativeNoiseFloor = voicedDurationMs >= minVoicedDurationMs
                    && peakSpeechRMS > 0.015
                    && chunkRMS < peakSpeechRMS * 0.28
                if isRelativeNoiseFloor {
                    noiseEscapeAccumulatedMs += chunkMs
                    let escapeThresholdMs = max(Double(silenceCommitMs) + 300.0, 750.0)
                    if noiseEscapeAccumulatedMs >= escapeThresholdMs {
                        let keepEnd = min(activeBuffer.count, max(lastVoicedEndByteOffset + trailingKeepBytes, 0))
                        let completed = Data(activeBuffer.prefix(keepEnd))
                        activeBuffer.removeAll(keepingCapacity: true)
                        inSpeech = false
                        silenceAccumulatedMs = 0
                        voicedDurationMs = 0
                        lastVoicedEndByteOffset = 0
                        peakSpeechRMS = 0
                        noiseEscapeAccumulatedMs = 0
                        return completed
                    }
                } else {
                    noiseEscapeAccumulatedMs = 0
                    voicedDurationMs += chunkMs
                    lastVoicedEndByteOffset = activeBuffer.count
                }

                if activeBuffer.count >= maxUtteranceBytes {
                    let completed = activeBuffer
                    activeBuffer.removeAll(keepingCapacity: true)
                    inSpeech = false
                    silenceAccumulatedMs = 0
                    voicedDurationMs = 0
                    lastVoicedEndByteOffset = 0
                    peakSpeechRMS = 0
                    noiseEscapeAccumulatedMs = 0
                    return completed
                }
                return nil
            }

            if inSpeech {
                activeBuffer.append(pcm16Chunk)
                pendingResumedSpeechMs = 0
                pendingResumedPeakRMS = 0
                silenceAccumulatedMs += chunkMs
                if silenceAccumulatedMs >= Double(silenceCommitMs) {
                    let hadEnoughSpeech = voicedDurationMs >= minVoicedDurationMs && peakSpeechRMS >= minPeakSpeechRMS
                    let keepEnd = min(activeBuffer.count, max(lastVoicedEndByteOffset + trailingKeepBytes, 0))
                    let completed = hadEnoughSpeech ? Data(activeBuffer.prefix(keepEnd)) : nil
                    activeBuffer.removeAll(keepingCapacity: true)
                    inSpeech = false
                    silenceAccumulatedMs = 0
                    voicedDurationMs = 0
                    lastVoicedEndByteOffset = 0
                    peakSpeechRMS = 0
                    noiseEscapeAccumulatedMs = 0
                    return completed
                }
                return nil
            } else {
                preRoll.append(pcm16Chunk)
                if preRoll.count > preRollLimitBytes {
                    preRoll.removeFirst(preRoll.count - preRollLimitBytes)
                }
                return nil
            }
        }
    }

    /// Immediately commits any buffered speech (e.g., when user taps the mic button to stop speaking).
    public func flushIfSpeech() -> Data? {
        lock.withLock {
            defer {
                activeBuffer.removeAll(keepingCapacity: true)
                preRoll.removeAll(keepingCapacity: true)
                inSpeech = false
                silenceAccumulatedMs = 0
                voicedDurationMs = 0
                lastVoicedEndByteOffset = 0
                peakSpeechRMS = 0
                noiseEscapeAccumulatedMs = 0
                pendingResumedSpeechMs = 0
                pendingResumedPeakRMS = 0
            }
            guard inSpeech, voicedDurationMs >= 160, peakSpeechRMS >= minPeakSpeechRMS else { return nil }
            let keepEnd = min(activeBuffer.count, max(lastVoicedEndByteOffset + trailingKeepBytes, 0))
            return Data(activeBuffer.prefix(keepEnd))
        }
    }
}

/// Client for local Qwen3-ASR HTTP transcription server (`POST /v1/audio/transcriptions`),
/// enabling 100% local & free voice control paired with any text/vision LLM.
public actor LocalQwenASRClient {
    private let session: URLSession
    private let requestTimeoutSeconds: TimeInterval
    private var inFlightStartup: Task<Bool, Never>?

    public init(timeoutSeconds: TimeInterval = 45) {
        self.requestTimeoutSeconds = timeoutSeconds
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = timeoutSeconds
        cfg.timeoutIntervalForResource = timeoutSeconds
        self.session = URLSession(configuration: cfg)
    }

    public static func buildMultipartBody(
        wavData: Data,
        model: String,
        language: String,
        prompt: String,
        boundary: String
    ) -> Data {
        var body = Data()
        func appendField(name: String, value: String) {
            body.append(Data("--\(boundary)\r\n".utf8))
            body.append(Data("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8))
            body.append(Data("\(value)\r\n".utf8))
        }

        appendField(name: "model", value: model)
        appendField(name: "language", value: language.isEmpty ? "auto" : language)
        appendField(name: "response_format", value: "json")
        if !prompt.isEmpty {
            appendField(name: "prompt", value: prompt)
        }

        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"utterance.wav\"\r\n".utf8))
        body.append(Data("Content-Type: audio/wav\r\n\r\n".utf8))
        body.append(wavData)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return body
    }

    public func checkHealth(baseURL: String) async -> LocalQwenASRHealth {
        let trimmed = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let baseRoot = trimmed.hasSuffix("/v1") ? String(trimmed.dropLast(3)) : trimmed
        let probePaths = [
            "\(baseRoot)/api/dictation/status",
            "\(baseRoot)/health",
            "\(baseRoot)/v1/models",
            "\(trimmed)/models"
        ]
        var validURL = false
        for candidate in probePaths {
            guard let url = URL(string: candidate) else { continue }
            validURL = true
            var req = URLRequest(url: url)
            req.timeoutInterval = 1.8
            if let (_, resp) = try? await session.data(for: req),
               let http = resp as? HTTPURLResponse,
               (200..<300).contains(http.statusCode) {
                return LocalQwenASRHealth(isReachable: true, detail: "Speech service online (\(trimmed))")
            }
        }
        guard validURL else {
            return LocalQwenASRHealth(isReachable: false, detail: "Invalid Speech-to-Text URL")
        }
        return LocalQwenASRHealth(isReachable: false, detail: "Speech service offline at \(trimmed)")
    }

    /// Checks whether the speech server is online, and if a local loopback server is offline +
    /// `autoStartLocalServer` is enabled, attempts to launch a local STT server on demand.
    public func ensureServerReady(settings: LocalVoiceASRSettings) async -> LocalQwenASRHealth {
        let initial = await checkHealth(baseURL: settings.baseURL)
        if initial.isReachable || !settings.autoStartLocalServer {
            return initial
        }
        let started = await tryStartLocalServer(baseURL: settings.baseURL)
        if started {
            return await checkHealth(baseURL: settings.baseURL)
        }
        return LocalQwenASRHealth(
            isReachable: false,
            detail: "Speech server offline at \(settings.baseURL)."
        )
    }

    public static func transcriptionEndpointURL(from baseURL: String) -> URL? {
        let trimmed = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard !trimmed.isEmpty else { return nil }
        let endpoint: String
        if trimmed.hasSuffix("/audio/transcriptions") {
            endpoint = trimmed
        } else if trimmed.hasSuffix("/v1") {
            endpoint = "\(trimmed)/audio/transcriptions"
        } else {
            endpoint = "\(trimmed)/v1/audio/transcriptions"
        }
        return URL(string: endpoint)
    }

    public func transcribe(
        pcm16Data: Data,
        sampleRate: Int = 16_000,
        settings: LocalVoiceASRSettings,
        contextPrompt: String = "",
        apiKey: String = ""
    ) async throws -> String {
        let wavData = WAVAudioEncoder.encodePCM16Mono(pcm16Data, sampleRate: sampleRate)
        do {
            return try await uploadWAV(wavData: wavData, settings: settings, contextPrompt: contextPrompt, apiKey: apiKey)
        } catch {
            if settings.autoStartLocalServer, await tryStartLocalServer(baseURL: settings.baseURL) {
                return try await uploadWAV(wavData: wavData, settings: settings, contextPrompt: contextPrompt, apiKey: apiKey)
            }
            throw error
        }
    }

    private func uploadWAV(
        wavData: Data,
        settings: LocalVoiceASRSettings,
        contextPrompt: String,
        apiKey: String
    ) async throws -> String {
        let trimmed = settings.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = Self.transcriptionEndpointURL(from: trimmed) else {
            throw SkydiveError.invalidCommand("Invalid Speech-to-Text URL: \(settings.baseURL)")
        }

        let boundary = "SkydiveSTT-\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = requestTimeoutSeconds
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKey.isEmpty {
            req.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        }
        req.httpBody = Self.buildMultipartBody(
            wavData: wavData,
            model: settings.model,
            language: settings.language,
            prompt: contextPrompt,
            boundary: boundary
        )

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: req)
        } catch {
            throw SkydiveError.providerError("Speech-to-Text endpoint is not reachable at \(trimmed).")
        }

        guard let http = response as? HTTPURLResponse else {
            throw SkydiveError.providerError("Non-HTTP response from Speech-to-Text endpoint")
        }
        guard (200..<300).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw SkydiveError.providerError("Speech-to-Text HTTP \(http.statusCode): \(body.prefix(240))")
        }

        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let text = json["text"] as? String {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return (String(data: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func tryStartLocalServer(baseURL: String) async -> Bool {
        if let existing = inFlightStartup {
            return await existing.value
        }
        let task = Task<Bool, Never> { [weak self] in
            guard let self else { return false }
            let home = FileManager.default.homeDirectoryForCurrentUser
            let candidates = [
                home.appendingPathComponent(".local/bin/qwen-asr").path,
                home.appendingPathComponent(".local/share/qwen-asr/bin/qwen-asr").path,
                "/opt/homebrew/bin/qwen-asr",
                "/usr/local/bin/qwen-asr"
            ]
            guard let bin = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
                return false
            }

            let port = URL(string: baseURL)?.port ?? 8990
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: bin)
            proc.arguments = ["serve", "--port", "\(port)", "--idle-unload-minutes", "10"]

            // GUI apps launched from Finder/Dock receive a minimal PATH; prepend user & Homebrew bins
            // so `qwen-asr` can locate `ffmpeg` and helper tools reliably.
            var env = ProcessInfo.processInfo.environment
            let extraPaths = [
                home.appendingPathComponent(".local/bin").path,
                "/opt/homebrew/bin",
                "/usr/local/bin",
                "/usr/bin",
                "/bin"
            ]
            let existingPath = env["PATH"] ?? ""
            env["PATH"] = (extraPaths + (existingPath.isEmpty ? [] : [existingPath])).joined(separator: ":")
            proc.environment = env
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            guard (try? proc.run()) != nil else { return false }

            // Poll for HTTP readiness (cold Python/MLX startup can take several seconds)
            for _ in 0..<24 {
                try? await Task.sleep(for: .milliseconds(500))
                let health = await self.checkHealth(baseURL: baseURL)
                if health.isReachable { return true }
                if !proc.isRunning { return false }
            }
            return false
        }
        inFlightStartup = task
        let result = await task.value
        inFlightStartup = nil
        return result
    }
}

/// Language-aware local spoken reply engine supporting:
/// 1. Sentence-level streaming via macOS `AVSpeechSynthesizer` (instant first-clause start + barge-in)
/// 2. Optional OpenAI-compatible neural TTS endpoint (`POST /v1/audio/speech`, e.g. Kokoro / Qwen3-TTS)
///    with seamless automatic fallback to `AVSpeechSynthesizer` when offline.
@MainActor
public final class LocalVoiceSpeaker: NSObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var activeUtteranceIDs: Set<ObjectIdentifier> = []
    private var audioPlayer: AVAudioPlayer?
    private var audioPlayerContinuation: CheckedContinuation<Void, Never>?
    private var neuralQueueTask: Task<Void, Never>?
    private var pendingNeuralSentences: [String] = []
    private var neuralGeneration: UInt64 = 0
    private var ttsBaseURL: String = ""
    private var ttsModel: String = "kokoro"
    private var ttsVoice: String = "alloy"
    private let urlSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 25
        return URLSession(configuration: cfg)
    }()

    public private(set) var isSpeaking: Bool = false
    public var onSpeakingStateChanged: ((Bool) -> Void)?
    /// Return `true` while the user is actively speaking so Skydive NEVER talks over the user.
    public var shouldDeferSpeaking: (() -> Bool)?
    private var deferredSpeechText: String?

    public override init() {
        super.init()
        synthesizer.delegate = self
    }

    /// Cancels any deferred spoken reply (e.g. when the user submits a newer utterance).
    public func clearDeferredSpeech() {
        deferredSpeechText = nil
    }

    /// Flushes a deferred reply once the user has gone silent (if it was not superseded).
    public func flushDeferredIfUserSilent() {
        guard shouldDeferSpeaking?() != true, let pending = deferredSpeechText else { return }
        deferredSpeechText = nil
        enqueue(pending)
    }

    public func configureNeuralTTS(baseURL: String, model: String, voice: String) {
        self.ttsBaseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        self.ttsModel = model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "kokoro" : model
        self.ttsVoice = voice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "alloy" : voice
    }

    /// Splits a reply into short speakable clauses/sentences for low-latency sentence-streaming playback.
    nonisolated public static func splitIntoSpeakableSentences(_ text: String, maxChars: Int = 420) -> [String] {
        let clipped = String(text.prefix(maxChars)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clipped.isEmpty else { return [] }
        let delimiters: Set<Character> = ["。", "！", "？", "；", "!", "?", "\n"]
        var sentences: [String] = []
        var current = ""
        let chars = Array(clipped)
        for (i, ch) in chars.enumerated() {
            current.append(ch)
            let isPeriodEnd = ch == "." && (i + 1 >= chars.count || chars[i + 1] == " " || chars[i + 1] == "\n")
            if delimiters.contains(ch) || isPeriodEnd {
                let s = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !s.isEmpty {
                    sentences.append(s)
                }
                current = ""
            }
        }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty {
            sentences.append(tail)
        }
        return sentences
    }

    /// Builds the OpenAI-compatible `/v1/audio/speech` JSON payload for local/cloud neural TTS servers.
    nonisolated public static func buildNeuralSpeechRequestBody(
        text: String,
        model: String,
        voice: String
    ) throws -> Data {
        let payload: [String: Any] = [
            "model": model.isEmpty ? "kokoro" : model,
            "input": text,
            "voice": voice.isEmpty ? "alloy" : voice,
            "response_format": "wav"
        ]
        return try JSONSerialization.data(withJSONObject: payload)
    }

    /// Pure utterance-ID tracker helper (testable without invoking system audio playback).
    nonisolated public static func applyUtteranceCompletion(
        completedID: ObjectIdentifier,
        activeIDs: inout Set<ObjectIdentifier>
    ) -> Bool {
        activeIDs.remove(completedID)
        return !activeIDs.isEmpty
    }

    /// Detects the primary script of `text` so Chinese/Japanese/Korean replies are spoken by a
    /// matching macOS voice instead of an English voice attempting to read CJK characters.
    nonisolated public static func preferredLanguageCode(for text: String) -> String {
        var cjkCount = 0
        var kanaCount = 0
        var hangulCount = 0
        var latinCount = 0
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (0x3040...0x30FF).contains(v) {
                kanaCount += 1
            } else if (0xAC00...0xD7AF).contains(v) {
                hangulCount += 1
            } else if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) {
                cjkCount += 1
            } else if (0x0041...0x007A).contains(v) {
                latinCount += 1
            }
        }
        if kanaCount >= 2 { return "ja-JP" }
        if hangulCount >= 2 { return "ko-KR" }
        if cjkCount >= 2 || (cjkCount > 0 && cjkCount >= latinCount) { return "zh-CN" }
        return "en-US"
    }

    /// Picks the highest-quality installed voice matching `languageCode` (`.premium` > `.enhanced` > default).
    private static func bestInstalledVoice(for languageCode: String) -> AVSpeechSynthesisVoice? {
        let prefix = languageCode.prefix(2).lowercased()
        let candidates = AVSpeechSynthesisVoice.speechVoices().filter {
            $0.language.lowercased() == languageCode.lowercased() ||
            $0.language.lowercased().hasPrefix("\(prefix)-")
        }
        if let best = candidates.max(by: { lhs, rhs in
            if lhs.quality.rawValue != rhs.quality.rawValue {
                return lhs.quality.rawValue < rhs.quality.rawValue
            }
            let lExact = lhs.language.caseInsensitiveCompare(languageCode) == .orderedSame
            let rExact = rhs.language.caseInsensitiveCompare(languageCode) == .orderedSame
            return !lExact && rExact
        }) {
            return best
        }
        return AVSpeechSynthesisVoice(language: languageCode)
    }

    /// Tracks recently spoken assistant text and timestamp for speaker-echo rejection.
    public private(set) var lastSpokenText: String = ""
    public private(set) var lastSpokeAt: Date = .distantPast

    /// Speaks immediately (cancelling any prior utterance) with sentence-level streaming.
    /// Never interrupts the user if `shouldDeferSpeaking?() == true`.
    public func speak(_ text: String) {
        let trimmed = sanitizeForSpeech(text)
        guard !trimmed.isEmpty else { return }
        if shouldDeferSpeaking?() == true {
            deferredSpeechText = trimmed
            return
        }
        deferredSpeechText = nil
        stop()
        enqueue(trimmed)
    }

    /// Queues sentence-split reply clauses without cutting off an in-progress phrase.
    /// Defers cleanly if the user is currently speaking so Skydive never talks over them.
    public func enqueue(_ text: String) {
        let trimmed = sanitizeForSpeech(text)
        guard !trimmed.isEmpty else { return }
        if shouldDeferSpeaking?() == true {
            deferredSpeechText = trimmed
            return
        }
        let clauses = Self.splitIntoSpeakableSentences(trimmed)
        guard !clauses.isEmpty else { return }
        lastSpokenText = trimmed
        lastSpokeAt = Date()

        if !ttsBaseURL.isEmpty {
            pendingNeuralSentences.append(contentsOf: clauses)
            startNeuralQueueIfNeeded()
            return
        }

        for clause in clauses {
            let utterance = makeUtterance(for: clause)
            activeUtteranceIDs.insert(ObjectIdentifier(utterance))
            setSpeakingState(true)
            synthesizer.speak(utterance)
        }
    }

    public func stop() {
        deferredSpeechText = nil
        neuralGeneration &+= 1
        neuralQueueTask?.cancel()
        neuralQueueTask = nil
        pendingNeuralSentences.removeAll()
        audioPlayer?.stop()
        audioPlayer = nil
        if let cont = audioPlayerContinuation {
            audioPlayerContinuation = nil
            cont.resume()
        }
        activeUtteranceIDs.removeAll()
        if synthesizer.isSpeaking || isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
            setSpeakingState(false)
        }
    }

    private func startNeuralQueueIfNeeded() {
        guard neuralQueueTask == nil else { return }
        let gen = neuralGeneration
        neuralQueueTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.neuralGeneration == gen {
                    self.neuralQueueTask = nil
                    if self.activeUtteranceIDs.isEmpty && self.audioPlayer == nil {
                        self.setSpeakingState(false)
                    }
                }
            }
            while !self.pendingNeuralSentences.isEmpty, self.neuralGeneration == gen, !Task.isCancelled {
                let sentence = self.pendingNeuralSentences.removeFirst()
                let played = await self.speakSentenceViaNeuralEndpoint(sentence, generation: gen)
                guard self.neuralGeneration == gen, !Task.isCancelled else { return }
                if !played {
                    // Seamless automatic fallback to macOS system voice when neural TTS is offline
                    let utterance = self.makeUtterance(for: sentence)
                    self.activeUtteranceIDs.insert(ObjectIdentifier(utterance))
                    self.setSpeakingState(true)
                    self.synthesizer.speak(utterance)
                }
            }
        }
    }

    private func speakSentenceViaNeuralEndpoint(_ sentence: String, generation: UInt64) async -> Bool {
        let base = ttsBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let endpointString = base.hasSuffix("/v1/audio/speech")
            ? base
            : (base.hasSuffix("/v1") ? "\(base)/audio/speech" : "\(base)/v1/audio/speech")
        guard let url = URL(string: endpointString),
              let body = try? Self.buildNeuralSpeechRequestBody(text: sentence, model: ttsModel, voice: ttsVoice) else {
            return false
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = body

        guard let (data, resp) = try? await urlSession.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              !data.isEmpty,
              neuralGeneration == generation,
              !Task.isCancelled else {
            return false
        }

        do {
            let player = try AVAudioPlayer(data: data)
            player.delegate = self
            player.prepareToPlay()
            self.audioPlayer = player
            self.setSpeakingState(true)
            self.lastSpokeAt = Date()
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                self.audioPlayerContinuation = cont
                if !player.play() {
                    self.audioPlayerContinuation = nil
                    cont.resume()
                }
            }
            if self.audioPlayer === player {
                self.audioPlayer = nil
            }
            return true
        } catch {
            return false
        }
    }

    public nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.lastSpokeAt = Date()
            if let cont = self.audioPlayerContinuation {
                self.audioPlayerContinuation = nil
                cont.resume()
            }
        }
    }

    private func makeUtterance(for text: String) -> AVSpeechUtterance {
        let lang = Self.preferredLanguageCode(for: text)
        let utterance = AVSpeechUtterance(string: String(text.prefix(400)))
        utterance.voice = Self.bestInstalledVoice(for: lang)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * (lang == "zh-CN" ? 1.04 : 1.06)
        utterance.preUtteranceDelay = 0.02
        return utterance
    }

    private func sanitizeForSpeech(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "**", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func setSpeakingState(_ speaking: Bool) {
        guard isSpeaking != speaking else { return }
        isSpeaking = speaking
        if !speaking {
            lastSpokeAt = Date()
        }
        onSpeakingStateChanged?(speaking)
    }

    public nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        let uid = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self, self.activeUtteranceIDs.contains(uid) else { return }
            self.setSpeakingState(true)
        }
    }

    public nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let uid = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self else { return }
            var stillActive = Self.applyUtteranceCompletion(completedID: uid, activeIDs: &self.activeUtteranceIDs)
            // Safety net: if AVSpeechSynthesizer finished all queued utterances, never leave `isSpeaking` stuck true
            if stillActive && !synthesizer.isSpeaking && self.audioPlayer == nil {
                self.activeUtteranceIDs.removeAll()
                stillActive = false
            }
            self.setSpeakingState(stillActive)
        }
    }

    public nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let uid = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self else { return }
            var stillActive = Self.applyUtteranceCompletion(completedID: uid, activeIDs: &self.activeUtteranceIDs)
            if stillActive && !synthesizer.isSpeaking && self.audioPlayer == nil {
                self.activeUtteranceIDs.removeAll()
                stillActive = false
            }
            self.setSpeakingState(stillActive)
        }
    }
}
