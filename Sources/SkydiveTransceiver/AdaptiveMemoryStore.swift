import Foundation

/// Persistent, local-first self-learning memory for Skydive:
/// 1. Custom ASR hotwords & phonetic typo corrections (automatically fed into local Qwen3-ASR)
/// 2. User entity / deictic aliases (e.g. "工作室" -> "Gemini Web Studio (com.gemini.studio)")
/// 3. Reusable desktop workflow recipes distilled automatically from successful multi-step runs
///
/// Stored as clean human-readable JSON (`learned_knowledge.json`) so users can inspect, edit, or prune
/// anything Skydive has learned inside Memory & Notes.
public struct LearnedKnowledgeSnapshot: Codable, Equatable, Sendable {
    public struct HotwordEntry: Codable, Equatable, Sendable, Identifiable {
        public var id: String { term.lowercased() }
        public var term: String
        public var seenCount: Int
        public var updatedAt: Date

        public init(term: String, seenCount: Int = 1, updatedAt: Date = Date()) {
            self.term = term
            self.seenCount = seenCount
            self.updatedAt = updatedAt
        }
    }

    public struct ASRCorrectionEntry: Codable, Equatable, Sendable, Identifiable {
        public var id: String { misheard.lowercased() }
        public var misheard: String
        public var replacement: String
        public var useCount: Int
        public var updatedAt: Date

        public init(misheard: String, replacement: String, useCount: Int = 1, updatedAt: Date = Date()) {
            self.misheard = misheard
            self.replacement = replacement
            self.useCount = useCount
            self.updatedAt = updatedAt
        }
    }

    public struct UserAliasEntry: Codable, Equatable, Sendable, Identifiable {
        public var id: String { phrase.lowercased() }
        public var phrase: String
        public var target: String
        public var note: String
        public var useCount: Int
        public var updatedAt: Date

        public init(
            phrase: String,
            target: String,
            note: String = "",
            useCount: Int = 1,
            updatedAt: Date = Date()
        ) {
            self.phrase = phrase
            self.target = target
            self.note = note
            self.useCount = useCount
            self.updatedAt = updatedAt
        }
    }

    public struct LearnedWorkflowEntry: Codable, Equatable, Sendable, Identifiable {
        public var id: UUID
        public var trigger: String
        public var appContext: String
        public var steps: [String]
        public var successCount: Int
        public var updatedAt: Date

        public init(
            id: UUID = UUID(),
            trigger: String,
            appContext: String,
            steps: [String],
            successCount: Int = 1,
            updatedAt: Date = Date()
        ) {
            self.id = id
            self.trigger = trigger
            self.appContext = appContext
            self.steps = steps
            self.successCount = successCount
            self.updatedAt = updatedAt
        }
    }

    public var hotwords: [HotwordEntry]
    public var asrCorrections: [ASRCorrectionEntry]
    public var aliases: [UserAliasEntry]
    public var workflows: [LearnedWorkflowEntry]

    public init(
        hotwords: [HotwordEntry] = [],
        asrCorrections: [ASRCorrectionEntry] = [],
        aliases: [UserAliasEntry] = [],
        workflows: [LearnedWorkflowEntry] = []
    ) {
        self.hotwords = hotwords
        self.asrCorrections = asrCorrections
        self.aliases = aliases
        self.workflows = workflows
    }
}

public actor AdaptiveMemoryStore {
    private let fileURL: URL
    private var snapshot: LearnedKnowledgeSnapshot

    private static let maxHotwords = 80
    private static let maxCorrections = 80
    private static let maxAliases = 60
    private static let maxWorkflows = 60

    public init(directory: URL? = nil) {
        let baseDir: URL
        if let directory {
            baseDir = directory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            baseDir = appSupport.appendingPathComponent("Skydive", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        self.fileURL = baseDir.appendingPathComponent("learned_knowledge.json")
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode(LearnedKnowledgeSnapshot.self, from: data) {
            self.snapshot = decoded
        } else {
            self.snapshot = LearnedKnowledgeSnapshot()
        }
    }

    public func currentSnapshot() -> LearnedKnowledgeSnapshot {
        snapshot
    }

    // MARK: - 1. ASR Hotwords & Phonetic Corrections

    public func learnHotword(_ rawTerm: String) {
        let term = rawTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        guard term.count >= 2, term.count <= 48 else { return }
        if let idx = snapshot.hotwords.firstIndex(where: { $0.term.caseInsensitiveCompare(term) == .orderedSame }) {
            snapshot.hotwords[idx].seenCount += 1
            snapshot.hotwords[idx].updatedAt = Date()
        } else {
            snapshot.hotwords.append(.init(term: term))
        }
        snapshot.hotwords.sort {
            if $0.seenCount != $1.seenCount { return $0.seenCount > $1.seenCount }
            return $0.updatedAt > $1.updatedAt
        }
        if snapshot.hotwords.count > Self.maxHotwords {
            snapshot.hotwords = Array(snapshot.hotwords.prefix(Self.maxHotwords))
        }
        persist()
    }

    /// Automatically harvests domain/English/mixed-case terms (e.g. `Gemini Web Studio`, `Antigravity`,
    /// `GEMINI-4-NEON`, `Xcode`) from typed prompts and successful task summaries into ASR hotwords.
    public func harvestHotwords(from text: String) {
        let extracted = Self.extractCandidateHotwords(from: text)
        guard !extracted.isEmpty else { return }
        for term in extracted {
            if let idx = snapshot.hotwords.firstIndex(where: { $0.term.caseInsensitiveCompare(term) == .orderedSame }) {
                snapshot.hotwords[idx].seenCount += 1
                snapshot.hotwords[idx].updatedAt = Date()
            } else {
                snapshot.hotwords.append(.init(term: term))
            }
        }
        snapshot.hotwords.sort {
            if $0.seenCount != $1.seenCount { return $0.seenCount > $1.seenCount }
            return $0.updatedAt > $1.updatedAt
        }
        if snapshot.hotwords.count > Self.maxHotwords {
            snapshot.hotwords = Array(snapshot.hotwords.prefix(Self.maxHotwords))
        }
        persist()
    }

    public func learnASRCorrection(misheard rawMisheard: String, replacement rawReplacement: String) {
        let misheard = rawMisheard.trimmingCharacters(in: .whitespacesAndNewlines)
        let replacement = rawReplacement.trimmingCharacters(in: .whitespacesAndNewlines)
        guard misheard.count >= 2, replacement.count >= 2,
              misheard.caseInsensitiveCompare(replacement) != .orderedSame else { return }
        if let idx = snapshot.asrCorrections.firstIndex(where: { $0.misheard.caseInsensitiveCompare(misheard) == .orderedSame }) {
            snapshot.asrCorrections[idx].replacement = replacement
            snapshot.asrCorrections[idx].useCount += 1
            snapshot.asrCorrections[idx].updatedAt = Date()
        } else {
            snapshot.asrCorrections.append(.init(misheard: misheard, replacement: replacement))
        }
        if snapshot.asrCorrections.count > Self.maxCorrections {
            snapshot.asrCorrections.sort { $0.useCount > $1.useCount }
            snapshot.asrCorrections = Array(snapshot.asrCorrections.prefix(Self.maxCorrections))
        }
        learnHotword(replacement)
        persist()
    }

    public func removeHotword(term: String) {
        snapshot.hotwords.removeAll { $0.term.caseInsensitiveCompare(term) == .orderedSame }
        persist()
    }

    public func removeASRCorrection(misheard: String) {
        snapshot.asrCorrections.removeAll { $0.misheard.caseInsensitiveCompare(misheard) == .orderedSame }
        persist()
    }

    public func topHotwords(limit: Int = 24) -> [String] {
        Array(snapshot.hotwords.prefix(max(0, limit)).map(\.term))
    }

    /// Applies all learned phonetic ASR corrections to an incoming voice transcript.
    public func applyASRCorrections(to transcript: String) -> String {
        guard !snapshot.asrCorrections.isEmpty, !transcript.isEmpty else { return transcript }
        var out = transcript
        let sorted = snapshot.asrCorrections.sorted { $0.misheard.count > $1.misheard.count }
        for rule in sorted {
            if out.range(of: rule.misheard, options: .caseInsensitive) != nil {
                out = out.replacingOccurrences(of: rule.misheard, with: rule.replacement, options: .caseInsensitive)
            }
        }
        return out
    }

    // MARK: - 2. User Reference Aliases ("用户指代")

    public func learnAlias(phrase rawPhrase: String, target rawTarget: String, note: String = "") {
        let phrase = rawPhrase.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = rawTarget.trimmingCharacters(in: .whitespacesAndNewlines)
        guard phrase.count >= 2, target.count >= 2 else { return }
        if let idx = snapshot.aliases.firstIndex(where: { $0.phrase.caseInsensitiveCompare(phrase) == .orderedSame }) {
            snapshot.aliases[idx].target = target
            if !note.isEmpty { snapshot.aliases[idx].note = note }
            snapshot.aliases[idx].useCount += 1
            snapshot.aliases[idx].updatedAt = Date()
        } else {
            snapshot.aliases.append(.init(phrase: phrase, target: target, note: note))
        }
        if snapshot.aliases.count > Self.maxAliases {
            snapshot.aliases.sort { $0.useCount > $1.useCount }
            snapshot.aliases = Array(snapshot.aliases.prefix(Self.maxAliases))
        }
        learnHotword(phrase)
        learnHotword(target)
        persist()
    }

    public func removeAlias(phrase: String) {
        snapshot.aliases.removeAll { $0.phrase.caseInsensitiveCompare(phrase) == .orderedSame }
        persist()
    }

    /// Automatically detects explicit user alias/reference statements in natural Chinese or English
    /// (e.g. "以后我说工作室就是指 Gemini Web Studio", "记住，主编辑器指的是 Antigravity",
    /// "when I say studio I mean Gemini Web Studio") and persists them immediately.
    @discardableResult
    public func learnImplicitAliases(from userText: String) -> [(phrase: String, target: String)] {
        let extracted = Self.extractExplicitAliases(from: userText)
        for pair in extracted {
            learnAlias(phrase: pair.phrase, target: pair.target, note: "Auto-learned from user instruction")
        }
        return extracted
    }

    // MARK: - 3. Reusable Fixed Workflows ("固定操作方法")

    public func recordWorkflow(trigger rawTrigger: String, appContext rawApp: String, steps rawSteps: [String]) {
        let trigger = rawTrigger.trimmingCharacters(in: .whitespacesAndNewlines)
        let appContext = rawApp.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSteps = rawSteps
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard trigger.count >= 4, !cleanSteps.isEmpty else { return }
        let cappedTrigger = String(trigger.prefix(88))
        let cappedSteps = Array(cleanSteps.prefix(8))

        // Merge with an existing workflow when similarity is high (>= 0.65)
        if let idx = snapshot.workflows.firstIndex(where: {
            Self.similarityScore(cappedTrigger, $0.trigger) >= 0.65
        }) {
            snapshot.workflows[idx].steps = cappedSteps
            if !appContext.isEmpty { snapshot.workflows[idx].appContext = appContext }
            snapshot.workflows[idx].successCount += 1
            snapshot.workflows[idx].updatedAt = Date()
        } else {
            snapshot.workflows.append(.init(
                trigger: cappedTrigger,
                appContext: appContext,
                steps: cappedSteps
            ))
        }
        snapshot.workflows.sort {
            if $0.successCount != $1.successCount { return $0.successCount > $1.successCount }
            return $0.updatedAt > $1.updatedAt
        }
        if snapshot.workflows.count > Self.maxWorkflows {
            snapshot.workflows = Array(snapshot.workflows.prefix(Self.maxWorkflows))
        }
        persist()
    }

    public func removeWorkflow(id: UUID) {
        snapshot.workflows.removeAll { $0.id == id }
        persist()
    }

    // MARK: - 4. Zero-Latency Per-Turn Context Retrieval

    /// Builds a compact, high-signal block of matching user aliases and learned workflows for the
    /// CURRENT `user` turn (keeping `systemPrompt` static for KV-cache prefix reuse).
    public func matchingPromptContext(for userPrompt: String, maxAliases: Int = 8, maxWorkflows: Int = 3) -> String {
        var sections: [String] = []

        // Relevant aliases (direct mention first, then top recently used)
        if !snapshot.aliases.isEmpty {
            let lowerPrompt = userPrompt.lowercased()
            let direct = snapshot.aliases.filter { lowerPrompt.contains($0.phrase.lowercased()) }
            let others = snapshot.aliases.filter { a in !direct.contains(where: { $0.id == a.id }) }
            let chosen = Array((direct + others).prefix(maxAliases))
            if !chosen.isEmpty {
                let lines = chosen.map { "- \"\($0.phrase)\" → \($0.target)" + ($0.note.isEmpty ? "" : " (\($0.note))") }
                sections.append("Learned User References & Aliases:\n" + lines.joined(separator: "\n"))
            }
        }

        // Top matching learned workflows for this request
        if !snapshot.workflows.isEmpty && !userPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let scored = snapshot.workflows
                .map { ($0, Self.similarityScore(userPrompt, "\($0.trigger) \($0.appContext)")) }
                .filter { $0.1 >= 0.22 }
                .sorted { lhs, rhs in
                    if abs(lhs.1 - rhs.1) > 0.08 { return lhs.1 > rhs.1 }
                    return lhs.0.successCount > rhs.0.successCount
                }
                .prefix(maxWorkflows)
            if !scored.isEmpty {
                let lines = scored.map { wf, _ in
                    let appTag = wf.appContext.isEmpty ? "" : " [\(wf.appContext)]"
                    return "- When asked \"\(wf.trigger)\"\(appTag): \(wf.steps.joined(separator: " → "))"
                }
                sections.append("Learned User Procedures (reuse these proven methods when applicable):\n" + lines.joined(separator: "\n"))
            }
        }

        return sections.joined(separator: "\n\n")
    }

    // MARK: - Pure Testable Extractors & Similarity

    public nonisolated static func extractCandidateHotwords(from text: String) -> [String] {
        // Capture technical/English/mixed tokens like "Gemini Web Studio", "Antigravity", "GEMINI-4-NEON", "Qwen3-ASR"
        let pattern = #"[A-Za-z][A-Za-z0-9._-]{2,}(?:\s+[A-Z][A-Za-z0-9._-]{1,}){0,2}"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)
        let stopWords: Set<String> = [
            "the", "and", "for", "with", "that", "this", "from", "have", "will", "app", "url",
            "http", "https", "com", "org", "net", "click", "open", "close", "quit", "focus",
            "done", "error", "warning", "window", "button", "text", "true", "false"
        ]
        var seen = Set<String>()
        var results: [String] = []
        for match in regex.matches(in: text, range: range) {
            let token = ns.substring(with: match.range).trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = token.lowercased()
            guard token.count >= 3, token.count <= 40, !stopWords.contains(lower), !seen.contains(lower) else {
                continue
            }
            seen.insert(lower)
            results.append(token)
        }
        return results
    }

    public nonisolated static func extractExplicitAliases(from text: String) -> [(phrase: String, target: String)] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 6 else { return [] }
        let patterns: [String] = [
            #"(?:(?:记住|以后|平时|每次)[，,\s]*)*(?:我说|我提到|说|提到)\s*[“\"「]?([^”\"」，。,.]{2,20}?)[”\"」]?\s*(?:就是指|指的是|是指|就是)\s*[“\"「]?([^”\"」，。,.]{2,48})[”\"」]?"#,
            #"(?:记住|以后|平时)[，,\s]*[“\"「]?([^”\"」，。,.]{2,20}?)[”\"」]?\s*(?:就是指|指的是|是指)\s*[“\"「]?([^”\"」，。,.]{2,48})[”\"」]?"#,
            #"(?:when i say|by)\s+[\"\'“]?([^\"\'”.,]{2,24}?)[\"\'”]?\s+(?:i mean|means|refers to)\s+[\"\'“]?([^\"\'”.,]{2,48})[\"\'”]?"#
        ]
        var out: [(String, String)] = []
        let ns = trimmed as NSString
        let range = NSRange(location: 0, length: ns.length)
        var seenPhrases = Set<String>()
        for pat in patterns {
            guard let regex = try? NSRegularExpression(pattern: pat, options: [.caseInsensitive]) else { continue }
            for match in regex.matches(in: trimmed, range: range) where match.numberOfRanges >= 3 {
                let p = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                let t = ns.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
                let key = p.lowercased()
                if p.count >= 2, t.count >= 2, p.caseInsensitiveCompare(t) != .orderedSame, !seenPhrases.contains(key) {
                    seenPhrases.insert(key)
                    out.append((p, t))
                }
            }
            if !out.isEmpty { break }
        }
        return out
    }

    public nonisolated static func similarityScore(_ a: String, _ b: String) -> Double {
        let gramsA = characterBigrams(a)
        let gramsB = characterBigrams(b)
        guard !gramsA.isEmpty, !gramsB.isEmpty else { return 0 }
        let inter = gramsA.intersection(gramsB).count
        return Double(inter) / Double(min(gramsA.count, gramsB.count))
    }

    private nonisolated static func characterBigrams(_ raw: String) -> Set<String> {
        let cleaned = Array(raw.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
        guard cleaned.count >= 2 else {
            return cleaned.isEmpty ? [] : [String(cleaned)]
        }
        var set = Set<String>()
        for i in 0..<(cleaned.count - 1) {
            set.insert(String(cleaned[i...i + 1]))
        }
        return set
    }

    private func persist() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(snapshot) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
