import Foundation

/// Incrementally parses OpenAI-compatible Server-Sent Events (`text/event-stream`) chunks,
/// emitting visible non-`<think>` text deltas in real time while reconstructing the complete
/// Chat Completions JSON response (`content`, `reasoning_content`, `tool_calls`, `usage`).
public struct OpenAISSEStreamAccumulator: Sendable {
    private struct ToolCallDraft: Sendable {
        var id: String = ""
        var name: String = ""
        var arguments: String = ""
    }

    public private(set) var sawSSEEvent: Bool = false
    private var model: String = ""
    private var content: String = ""
    private var reasoning: String = ""
    private var toolCallsByIndex: [Int: ToolCallDraft] = [:]
    private var promptTokens: Int = 0
    private var completionTokens: Int = 0
    private var cachedTokens: Int = 0

    // Live `<think>...</think>` state machine so streamed thinking tokens never leak into TTS
    private var inThinkTag: Bool = false
    private var tagCarry: String = ""

    public init() {}

    /// Processes a single SSE line (e.g. `data: {...}` or `data: [DONE]`).
    /// Returns any newly visible assistant text delta suitable for live UI & TTS streaming.
    public mutating func ingest(line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("data:") else { return nil }
        sawSSEEvent = true
        let payload = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !payload.isEmpty, payload != "[DONE]" else { return nil }

        guard let data = payload.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        if let m = json["model"] as? String, !m.isEmpty {
            model = m
        }
        if let usage = json["usage"] as? [String: Any] {
            if let pt = usage["prompt_tokens"] as? Int { promptTokens = pt }
            if let ct = usage["completion_tokens"] as? Int { completionTokens = ct }
            if let details = usage["prompt_tokens_details"] as? [String: Any],
               let cached = details["cached_tokens"] as? Int {
                cachedTokens = cached
            } else if let cached = usage["cached_tokens"] as? Int {
                cachedTokens = cached
            }
        }

        guard let choices = json["choices"] as? [[String: Any]],
              let first = choices.first,
              let delta = first["delta"] as? [String: Any] else {
            return nil
        }

        if let rc = (delta["reasoning_content"] as? String) ?? (delta["reasoning"] as? String), !rc.isEmpty {
            reasoning += rc
        }

        if let rawToolCalls = delta["tool_calls"] as? [[String: Any]] {
            for tc in rawToolCalls {
                let idx = (tc["index"] as? Int) ?? toolCallsByIndex.count
                var draft = toolCallsByIndex[idx] ?? ToolCallDraft()
                if let id = tc["id"] as? String, !id.isEmpty {
                    draft.id = id
                }
                if let fn = tc["function"] as? [String: Any] {
                    if let name = fn["name"] as? String, !name.isEmpty {
                        draft.name += name
                    }
                    if let args = fn["arguments"] as? String, !args.isEmpty {
                        draft.arguments += args
                    }
                }
                toolCallsByIndex[idx] = draft
            }
        }

        if let textDelta = delta["content"] as? String, !textDelta.isEmpty {
            content += textDelta
            let visible = filterVisibleTextDelta(textDelta)
            return visible.isEmpty ? nil : visible
        }

        return nil
    }

    private mutating func filterVisibleTextDelta(_ incoming: String) -> String {
        var buffer = tagCarry + incoming
        tagCarry = ""
        var visible = ""

        while !buffer.isEmpty {
            if inThinkTag {
                if let closeRange = buffer.range(of: "</think>", options: .caseInsensitive) {
                    buffer = String(buffer[closeRange.upperBound...])
                    inThinkTag = false
                } else {
                    // Preserve up to 7 trailing chars in case `</think>` splits across chunks
                    if buffer.count > 7 {
                        buffer = String(buffer.suffix(7))
                    }
                    tagCarry = buffer
                    break
                }
            } else {
                if let openRange = buffer.range(of: "<think>", options: .caseInsensitive) {
                    visible += String(buffer[..<openRange.lowerBound])
                    buffer = String(buffer[openRange.upperBound...])
                    inThinkTag = true
                } else if let ltIdx = buffer.lastIndex(of: "<") {
                    let tail = String(buffer[ltIdx...])
                    if "<think>".hasPrefix(tail.lowercased()) {
                        visible += String(buffer[..<ltIdx])
                        tagCarry = tail
                        break
                    } else {
                        visible += buffer
                        break
                    }
                } else {
                    visible += buffer
                    break
                }
            }
        }
        return visible
    }

    /// Reconstructs a standard OpenAI Chat Completions JSON payload so downstream parsing,
    /// coordinate adaptation, inline DSL fallback, and history storage remain unified.
    public func synthesizeChatCompletionJSONData() throws -> Data {
        var message: [String: Any] = [
            "role": "assistant",
            "content": content
        ]
        if !reasoning.isEmpty {
            message["reasoning_content"] = reasoning
        }
        if !toolCallsByIndex.isEmpty {
            let ordered = toolCallsByIndex.keys.sorted().compactMap { idx -> [String: Any]? in
                guard let draft = toolCallsByIndex[idx], !draft.name.isEmpty else { return nil }
                return [
                    "id": draft.id.isEmpty ? "call_\(idx)_\(UUID().uuidString.prefix(8))" : draft.id,
                    "type": "function",
                    "function": [
                        "name": draft.name,
                        "arguments": draft.arguments.isEmpty ? "{}" : draft.arguments
                    ]
                ]
            }
            if !ordered.isEmpty {
                message["tool_calls"] = ordered
            }
        }

        var root: [String: Any] = [
            "model": model,
            "choices": [
                [
                    "index": 0,
                    "message": message,
                    "finish_reason": "stop"
                ]
            ]
        ]
        if promptTokens > 0 || completionTokens > 0 || cachedTokens > 0 {
            var usage: [String: Any] = [
                "prompt_tokens": promptTokens,
                "completion_tokens": completionTokens
            ]
            if cachedTokens > 0 {
                usage["prompt_tokens_details"] = ["cached_tokens": cachedTokens]
            }
            root["usage"] = usage
        }
        return try JSONSerialization.data(withJSONObject: root)
    }
}

/// Thread-safe sentence splitter for live SSE-to-TTS talkback: emits each complete sentence
/// immediately as tokens stream in, and tracks the un-emitted remainder so the turn finisher
/// never double-speaks sentences already spoken aloud.
public final class StreamingSpeechClauseBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var fullText = ""
    private var pendingClause = ""
    private var emittedSentenceCount = 0

    public init() {}

    public var accumulatedText: String {
        lock.withLock { fullText }
    }

    public var didEmitAnySentence: Bool {
        lock.withLock { emittedSentenceCount > 0 }
    }

    /// Appends a streamed text delta and returns any newly completed speakable sentences.
    public func append(_ delta: String) -> [String] {
        guard !delta.isEmpty else { return [] }
        return lock.withLock {
            fullText += delta
            pendingClause += delta
            // Avoid prematurely speaking inline DSL / JSON tool payloads if a model streams raw JSON
            let trimmedPending = pendingClause.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedPending.hasPrefix("{") || trimmedPending.hasPrefix("```") {
                return []
            }

            let delimiters: Set<Character> = ["。", "！", "？", "；", "!", "?", "\n"]
            var ready: [String] = []
            var current = ""
            let chars = Array(pendingClause)
            var lastSplitIdx = -1

            for (i, ch) in chars.enumerated() {
                current.append(ch)
                let isPeriodEnd = ch == "." && (i + 1 < chars.count && (chars[i + 1] == " " || chars[i + 1] == "\n"))
                if delimiters.contains(ch) || isPeriodEnd {
                    let s = current.trimmingCharacters(in: .whitespacesAndNewlines)
                    if s.count >= 2 {
                        ready.append(s)
                        emittedSentenceCount += 1
                    }
                    current = ""
                    lastSplitIdx = i
                }
            }
            if lastSplitIdx >= 0 {
                let restStart = lastSplitIdx + 1
                pendingClause = restStart < chars.count ? String(chars[restStart...]) : ""
            }
            return ready
        }
    }

    /// Returns any trailing unfinished fragment after the SSE stream closes.
    public func flushRemainder() -> String {
        lock.withLock {
            let tail = pendingClause.trimmingCharacters(in: .whitespacesAndNewlines)
            pendingClause = ""
            return tail
        }
    }
}
