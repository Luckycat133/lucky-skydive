import Foundation

/// Pure conversation history maintenance for `VisionTurnClient`:
/// single-live-frame image pruning, dangling tool-call repair, Anthropic role-alternation merging,
/// and user-boundary history trimming.
public enum ConversationHistoryManager {
    /// Strips historical image blocks (`image_url` for OpenAI, `image` for Anthropic) from older
    /// user messages, keeping at most `maxRetainedImageTurns` most recent image-bearing user messages.
    public static func pruneHistoricalImages(
        in messages: inout [[String: Any]],
        imageBlockType: String,
        maxRetainedImageTurns: Int = 0
    ) {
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
        let retain = max(0, maxRetainedImageTurns)
        guard imageUserIndices.count > retain else { return }
        for idx in imageUserIndices.dropLast(retain) {
            if let blocks = messages[idx]["content"] as? [[String: Any]] {
                var stripped = blocks.filter { ($0["type"] as? String) != imageBlockType }
                if !stripped.contains(where: { (($0["text"] as? String) ?? "").contains("[Earlier screenshot omitted") }) {
                    stripped.append(["type": "text", "text": "[Earlier screenshot omitted — refer to latest frame]"])
                }
                messages[idx]["content"] = stripped
            }
        }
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
    public static func trimAnthropicHistory(_ messages: inout [[String: Any]], maxMessages: Int = 26) {
        guard messages.count > maxMessages else { return }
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
        }
    }
}
