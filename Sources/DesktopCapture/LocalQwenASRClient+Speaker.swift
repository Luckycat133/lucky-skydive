import AVFoundation
import Foundation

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
