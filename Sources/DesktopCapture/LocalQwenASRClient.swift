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

