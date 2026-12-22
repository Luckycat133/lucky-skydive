import Foundation

/// Pure conversation history maintenance for `VisionTurnClient`:
/// single-live-frame image pruning, dangling tool-call repair, Anthropic role-alternation merging,
/// and user-boundary history trimming.
public enum ConversationHistoryManager {
    /// Strips historical image blocks (`image_url` for OpenAI, `image` for Anthropic) from older
    /// user messages using either sliding retention (`evictDownTo == nil`) or Freefall-style
    /// chunked high-water/low-water rolling pool eviction (e.g., `maxRetainedImageTurns: 8, evictDownTo: 4`).
    ///
    /// Chunked eviction keeps Turns 1..8 100% append-only (0 prefix mutations -> max KV-cache hit rate),
    /// then evicts the oldest batch down to `lowWater` in one step on Turn 9 so Turns 10..13 again enjoy
    /// an immutable prefix — 4x fewer KV-cache & Anthropic thinking-signature invalidations on long runs.
    /// Returns the earliest message index mutated (or `nil` if no message changed).
    @discardableResult
    public static func pruneHistoricalImages(
        in messages: inout [[String: Any]],
        imageBlockType: String,
        maxRetainedImageTurns: Int = 0,
        evictDownTo: Int? = nil
    ) -> Int? {
        var imageUserIndices: [Int] = []
        for idx in messages.indices {
            guard (messages[idx]["role"] as? String) == "user",
                  let blocks = messages[idx]["content"] as? [[String: Any]] else {
                continue
            }
            if blocks.contains(where: { ($0["type"] as? String) == imageBlockType }) {
                imageUserIndices.append(idx)
            }
        }
        let highWater = max(0, maxRetainedImageTurns)
        guard imageUserIndices.count > highWater else { return nil }
        let retain = max(0, min(highWater, evictDownTo ?? highWater))
        var earliestMutated: Int?
        for idx in imageUserIndices.dropLast(retain) {
            if let blocks = messages[idx]["content"] as? [[String: Any]] {
                var stripped = blocks.filter { ($0["type"] as? String) != imageBlockType }
                if !stripped.contains(where: { (($0["text"] as? String) ?? "").contains("[Earlier screenshot omitted") }) {
                    stripped.append(["type": "text", "text": "[Earlier screenshot omitted — refer to latest frame]"])
                }
                messages[idx]["content"] = stripped
                if earliestMutated == nil {
                    earliestMutated = idx
                }
            }
        }
        return earliestMutated
    }

    /// Ensures any trailing OpenAI `assistant` message with `tool_calls` has matching `role: "tool"`
    /// replies before the next user message is appended, preventing HTTP 400 sequence errors.
    public static func repairDanglingOpenAIToolCalls(
        in messages: inout [[String: Any]],
        incomingFeedback: [(callID: String, name: String, result: String)]
    ) {
        var existingToolIDs = Set(incomingFeedback.map(\.callID))
        var idx = messages.count - 1
        while idx >= 0, (messages[idx]["role"] as? String) == "tool" {
            if let cid = messages[idx]["tool_call_id"] as? String {
                existingToolIDs.insert(cid)
            }
            idx -= 1
        }
        guard idx >= 0,
              (messages[idx]["role"] as? String) == "assistant",
              let rawCalls = messages[idx]["tool_calls"] as? [[String: Any]] else {
            return
        }
        for call in rawCalls {
            guard let cid = call["id"] as? String, !existingToolIDs.contains(cid) else { continue }
            messages.append([
                "role": "tool",
                "tool_call_id": cid,
                "content": "Completed."
            ])
        }
    }

    /// Returns any `tool_use` block IDs in a trailing Anthropic `assistant` message that are not
    /// yet answered by `incomingFeedback`.
    public static func missingAnthropicToolUseIDs(
        in messages: [[String: Any]],
        incomingFeedback: [(callID: String, name: String, result: String)]
    ) -> [String] {
        guard let last = messages.last,
              (last["role"] as? String) == "assistant",
              let blocks = last["content"] as? [[String: Any]] else {
            return []
        }
        let provided = Set(incomingFeedback.map(\.callID))
        return blocks.compactMap { block in
            guard (block["type"] as? String) == "tool_use",
                  let cid = block["id"] as? String,
                  !provided.contains(cid) else { return nil }
            return cid
        }
    }

    /// Merges deferred Anthropic `tool_result` feedback with the incoming step's `toolFeedback`
    /// (deduplicating by `callID`) and synthesizes replies for any remaining dangling `tool_use` IDs,
    /// guaranteeing strict `user` / `assistant` alternation with no consecutive `role: "user"` messages.
    public static func resolvedAnthropicToolFeedback(
        in messages: [[String: Any]],
        deferredFeedback: [(callID: String, name: String, result: String)],
        incomingFeedback: [(callID: String, name: String, result: String)]
    ) -> [(callID: String, name: String, result: String)] {
        var combined: [(callID: String, name: String, result: String)] = []
        var seen: Set<String> = []
        for fb in deferredFeedback + incomingFeedback {
            if seen.insert(fb.callID).inserted {
                combined.append(fb)
            }
        }
        for cid in missingAnthropicToolUseIDs(in: messages, incomingFeedback: combined) {
            if seen.insert(cid).inserted {
                combined.append((callID: cid, name: "tool", result: "Completed."))
            }
        }
        return combined
    }

    /// Caps retained OpenAI conversation history at a clean `user` turn boundary so multi-turn
    /// sessions preserve recent context without growing unboundedly or orphaning `tool` messages.
    public static func trimOpenAIHistory(_ messages: inout [[String: Any]], maxNonSystemMessages: Int = 26) {
        guard messages.count > maxNonSystemMessages + 1 else { return }
        let startSearch = max(1, messages.count - maxNonSystemMessages)
        var cutIndex = startSearch
        while cutIndex < messages.count {
            if (messages[cutIndex]["role"] as? String) == "user" {
                break
            }
            cutIndex += 1
        }
        if cutIndex > 1 && cutIndex < messages.count {
            messages.removeSubrange(1..<cutIndex)
        }
    }

    /// Caps retained Anthropic conversation history at a clean non-`tool_result` `user` turn boundary.
    /// Returns `true` when leading messages were dropped (invalidating any prefix-bound thinking blocks).
    @discardableResult
    public static func trimAnthropicHistory(_ messages: inout [[String: Any]], maxMessages: Int = 26) -> Bool {
        guard messages.count > maxMessages else { return false }
        var cutIndex = max(0, messages.count - maxMessages)
        while cutIndex < messages.count {
            if (messages[cutIndex]["role"] as? String) == "user",
               let blocks = messages[cutIndex]["content"] as? [[String: Any]],
               !blocks.contains(where: { ($0["type"] as? String) == "tool_result" }) {
                break
            }
            cutIndex += 1
        }
        if cutIndex > 0 && cutIndex < messages.count {
            messages.removeSubrange(0..<cutIndex)
            return true
        }
        return false
    }

    /// Removes `thinking` and `redacted_thinking` content blocks from Anthropic `assistant` messages
    /// starting at `fromIndex`, preserving `text`, `tool_use`, and all other blocks intact.
    ///
    /// Required on Claude 5.x models with preserved-thinking prefix binding whenever an earlier prefix
    /// (`system`, `tools`, or a preceding message via image pruning / history trimming) changed, and
    /// as recovery for HTTP 400 `Invalid 'signature' in 'thinking'` errors. Returns the total count
    /// of removed blocks.
    @discardableResult
    public static func stripAnthropicThinkingBlocks(
        in messages: inout [[String: Any]],
        fromIndex: Int = 0
    ) -> Int {
        guard !messages.isEmpty else { return 0 }
        let start = max(0, fromIndex)
        guard start < messages.count else { return 0 }
        var removedCount = 0
        for idx in start..<messages.count {
            guard (messages[idx]["role"] as? String) == "assistant",
                  let blocks = messages[idx]["content"] as? [[String: Any]] else {
                continue
            }
            var filtered: [[String: Any]] = []
            filtered.reserveCapacity(blocks.count)
            for block in blocks {
                let bType = block["type"] as? String
                if bType == "thinking" || bType == "redacted_thinking" {
                    removedCount += 1
                    continue
                }
                filtered.append(block)
            }
            if filtered.count != blocks.count {
                if filtered.isEmpty {
                    filtered.append(["type": "text", "text": "..."])
                }
                messages[idx]["content"] = filtered
            }
        }
        return removedCount
    }

    /// Sanitizes an Anthropic `assistant` `content` block array before storing it into conversation
    /// history: valid signed `thinking` blocks (including empty `thinking: ""` returned under
    /// `display: "omitted"`) and `redacted_thinking` blocks with non-empty `data` are preserved
    /// verbatim; malformed thinking blocks missing a `signature` or `data` are dropped so they can
    /// never poison subsequent turns with HTTP 400 `Invalid 'signature' in 'thinking'`.
    public static func sanitizeStoredAnthropicAssistantBlocks(_ content: [[String: Any]]) -> [[String: Any]] {
        var result: [[String: Any]] = []
        result.reserveCapacity(content.count)
        for block in content {
            let bType = block["type"] as? String
            if bType == "thinking" {
                if let sig = block["signature"] as? String, !sig.isEmpty {
                    result.append(block)
                }
                continue
            }
            if bType == "redacted_thinking" {
                if let data = block["data"] as? String, !data.isEmpty {
                    result.append(block)
                }
                continue
            }
            result.append(block)
        }
        if result.isEmpty {
            return [["type": "text", "text": "..."]]
        }
        return result
    }
}
