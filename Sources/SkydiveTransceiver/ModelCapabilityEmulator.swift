import CoreGraphics
import DesktopControl
import Foundation
import SkydiveSupport

/// Software emulation layer bringing OpenAI-native / Skydive-native capabilities to ANY model
/// (local MLX/Ollama/Qwen-4, Gemini Web, OpenRouter `:free`, Anthropic Claude, DeepSeek, Llama/Gemma):
/// 1. Automatic Prompt-Injected Tool Calling fallback when a provider rejects native `tools` (400/404/422)
/// 2. Prompt-level Reasoning Effort emulation when a model lacks wire `reasoning_effort` / `thinking`
/// 3. Automatic unit-normalized `[0..1]` coordinate adaptation into picture pixel space
/// 4. Safe conversion of `role: "tool"` feedback into user-turn context for non-tool endpoints
public enum ModelCapabilityEmulator {
    /// Detects HTTP 400/404/422 responses indicating the provider or model does not support
    /// OpenAI-style `tools` / function calling, triggering automatic prompt-emulated tool fallback.
    public static func shouldFallbackToPromptTools(statusCode: Int, responseBody: Data) -> Bool {
        guard statusCode == 400 || statusCode == 404 || statusCode == 422 else { return false }
        let lower = (String(data: responseBody, encoding: .utf8) ?? "").lowercased()
        let markers = [
            "does not support tools",
            "tool use is not supported",
            "tools are not supported",
            "tools is not supported",
            "function calling is not supported",
            "function_call",
            "no endpoints found that support tool use",
            "tool_choice",
            "unsupported parameter: 'tools'",
            "unrecognized request argument supplied: tools"
        ]
        return markers.contains { lower.contains($0) }
    }

    /// Detects HTTP 400/404/422 responses indicating the target model does not accept image/vision
    /// inputs (e.g. text-only DeepSeek, Llama, Qwen-Coder), enabling automatic Accessibility-only fallback.
    public static func shouldFallbackToTextOnlyVision(statusCode: Int, responseBody: Data) -> Bool {
        guard statusCode == 400 || statusCode == 404 || statusCode == 422 else { return false }
        let lower = (String(data: responseBody, encoding: .utf8) ?? "").lowercased()
        let markers = [
            "does not support image",
            "does not support vision",
            "image input is not supported",
            "no endpoints found that support image input",
            "vision is not supported",
            "multimodal is not supported",
            "invalid content type: image_url",
            "cannot process images",
            "image_url is not supported",
            "model does not support multimodal"
        ]
        return markers.contains { lower.contains($0) }
    }

    /// Prompt instructions appended when operating in automatic text-only Accessibility fallback mode.
    public static func textOnlyAccessibilityGuidance() -> String {
        """
        ## Accessibility-Only Mode (Text-Only Model)
        This model endpoint does not accept image inputs, so live screenshots are omitted.
        Rely on the macOS Accessibility tree, Running macOS Apps list, `focus_app`, `hotkey`, `press_key`, `type_text`, and explicit UI element coordinates reported in the Accessibility context.
        """
    }

    /// Converts multimodal OpenAI `content` arrays in `messages` into plain strings with `image_url`
    /// blocks removed so text-only LLM endpoints accept the conversation cleanly.
    public static func stripOpenAIImagesForTextOnlyModel(_ messages: inout [[String: Any]]) {
        for idx in messages.indices {
            guard let parts = messages[idx]["content"] as? [[String: Any]] else { continue }
            var textPieces: [String] = []
            var hadImage = false
            for part in parts {
                let kind = (part["type"] as? String) ?? ""
                if kind == "text", let t = part["text"] as? String, !t.isEmpty {
                    textPieces.append(t)
                } else if kind == "image_url" {
                    hadImage = true
                }
            }
            if hadImage {
                textPieces.append("[Desktop screenshot omitted — text-only Accessibility mode]")
            }
            messages[idx]["content"] = textPieces.joined(separator: "\n\n")
        }
    }

    /// Detects account-wide daily/billing quota exhaustion (e.g. OpenRouter `free-models-per-day`,
    /// `insufficient_quota`, `credits exhausted`) where retrying or failing over to sibling `:free`
    /// models on the same account would immediately fail again with 429/402.
    public static func isAccountWideQuotaExhausted(statusCode: Int, responseBody: Data) -> Bool {
        guard statusCode == 402 || statusCode == 429 else { return false }
        let lower = (String(data: responseBody, encoding: .utf8) ?? "").lowercased()
        let markers = [
            "free-models-per-day",
            "daily limit",
            "insufficient_quota",
            "exceeded your current quota",
            "out of credits",
            "credit limit",
            "\"x-ratelimit-remaining\":\"0\""
        ]
        return markers.contains { lower.contains($0) }
    }

    private static let quotaResetFormatterLock = NSLock()
    private static var quotaResetFormatters: [String: DateFormatter] = [:]

    private static func formatQuotaResetTimestamp(_ date: Date, timeZone: TimeZone) -> String {
        let key = "\(timeZone.identifier)_\(timeZone.secondsFromGMT())"
        quotaResetFormatterLock.lock()
        defer { quotaResetFormatterLock.unlock() }
        let formatter: DateFormatter
        if let existing = quotaResetFormatters[key] {
            formatter = existing
        } else {
            let created = DateFormatter()
            created.locale = Locale(identifier: "en_US_POSIX")
            created.timeZone = timeZone
            created.dateFormat = "HH:mm"
            quotaResetFormatters[key] = created
            formatter = created
        }
        return formatter.string(from: date)
    }

    /// Extracts a human-readable rate-limit reset hint from OpenRouter / OpenAI error metadata
    /// headers (e.g. `X-RateLimit-Reset` in epoch milliseconds or seconds).
    public static func formatQuotaResetHint(from responseBody: Data, timeZone: TimeZone = .current) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: responseBody) as? [String: Any],
              let errObj = json["error"] as? [String: Any],
              let meta = errObj["metadata"] as? [String: Any],
              let headers = meta["headers"] as? [String: Any] else {
            return nil
        }
        let rawReset: Double? = {
            for (k, v) in headers where k.caseInsensitiveCompare("X-RateLimit-Reset") == .orderedSame {
                if let s = v as? String, let d = Double(s) { return d }
                if let n = v as? NSNumber { return n.doubleValue }
            }
            return nil
        }()
        guard let rawReset, rawReset > 1_000_000_000 else { return nil }
        let epochSeconds = rawReset > 10_000_000_000 ? (rawReset / 1000.0) : rawReset
        let resetDate = Date(timeIntervalSince1970: epochSeconds)
        return "resets at \(formatQuotaResetTimestamp(resetDate, timeZone: timeZone))"
    }

    /// Optimal capture-resolution tuning for different model deployment classes so local MLX/Ollama
    /// models stay fast without degrading cloud flagship legibility.
    public static func recommendedLocalCaptureDimension(
        baseURL: String,
        model: String,
        userConfiguredMaxDimension: Int
    ) -> (maxDimension: Int, jpegQuality: Double) {
        let lowerURL = baseURL.lowercased()
        let lowerModel = model.lowercased()
        let isLocalInference = (lowerURL.contains("127.0.0.1") || lowerURL.contains("localhost"))
            && !lowerModel.hasPrefix("gemini-")
            && !lowerModel.hasPrefix("claude-")
            && !lowerModel.hasPrefix("gpt-")
        if isLocalInference {
            return (min(userConfiguredMaxDimension, 1024), 0.62)
        }
        return (userConfiguredMaxDimension, 0.68)
    }

    /// Compact system-prompt contract injected when a model runs in prompt-emulated tool mode
    /// (without wire `tools` JSON schema), ensuring any vision LLM can still drive the Mac cleanly.
    public static func promptToolEmulationInstructions() -> String {
        """
        ## Tool-Call Emulation Mode (No Native Function-Calling Schema)
        This model endpoint does not accept native JSON `tools`. Emit actions using `<tool_call>` JSON blocks (one per action; batch deterministic steps together):
        - Focus/open app: `<tool_call>{"name":"focus_app","arguments":{"name":"AppName"}}</tool_call>`
        - Zoom/inspect small UI region: `<tool_call>{"name":"inspect_region","arguments":{"x":0,"y":0,"width":400,"height":160}}</tool_call>`
        - Click: `<tool_call>{"name":"click_mouse","arguments":{"x":640,"y":360,"button":"left","click_type":"single"}}</tool_call>`
        - Move: `<tool_call>{"name":"move_mouse","arguments":{"x":640,"y":360}}</tool_call>`
        - Drag: `<tool_call>{"name":"drag_mouse","arguments":{"from_x":100,"from_y":200,"to_x":400,"to_y":200}}</tool_call>`
        - Scroll: `<tool_call>{"name":"scroll_screen","arguments":{"dy":-240}}</tool_call>`
        - Type text: `<tool_call>{"name":"type_text","arguments":{"text":"hello"}}</tool_call>`
        - Press key / hotkey: `<tool_call>{"name":"press_key","arguments":{"key":"return"}}</tool_call>` or `<tool_call>{"name":"hotkey","arguments":{"keys":["cmd","c"]}}</tool_call>`
        - Annotate / clear: `<tool_call>{"name":"annotate_screen","arguments":{"kind":"circle","x1":640,"y1":360,"radius":48,"color":"#3566F0"}}</tool_call>` / `<tool_call>{"name":"clear_annotations","arguments":{}}</tool_call>`
        - Switch display: `<tool_call>{"name":"switch_display","arguments":{"display":"1"}}</tool_call>`
        - Finish task: `<tool_call>{"name":"finish_task","arguments":{"summary":"Concise 1-sentence summary"}}</tool_call>`
        Always emit valid JSON inside `<tool_call>...</tool_call>` (or a ` ```skydive ` line block) and never describe actions in prose alone when action is requested.
        """
    }

    /// Software-emulated reasoning depth guidance for models that do not accept native
    /// `reasoning_effort` or Anthropic `thinking` parameters.
    public static func reasoningEffortGuidance(for effort: ReasoningEffort, wireSupported: Bool) -> String? {
        guard !wireSupported else { return nil }
        switch effort {
        case .none:
            return "## Reasoning Mode (Instant)\nRespond directly and act immediately without verbose deliberation."
        case .low:
            return "## Reasoning Mode (Low)\nThink briefly in a concise `<think>...</think>` block (1–2 sentences) before emitting tool calls."
        case .medium:
            return "## Reasoning Mode (Medium)\nVerify target coordinates and window focus briefly inside `<think>...</think>` before acting."
        case .high, .extraHigh, .max, .pro:
            return "## Reasoning Mode (\(effort.displayName))\nCarefully verify UI state, element coordinates, potential side effects, and multi-step plan inside `<think>...</think>` before emitting decisive tool calls."
        }
    }

    /// Formats prior tool outputs as a readable user-turn prefix when operating in prompt-emulated
    /// tool mode (where `role: "tool"` messages would be rejected by the upstream server).
    public static func formatToolFeedbackAsUserText(
        _ feedback: [(callID: String, name: String, result: String)]
    ) -> String {
        guard !feedback.isEmpty else { return "" }
        let lines = feedback.map { "- \($0.name) → \($0.result)" }
        return "Previous action results:\n" + lines.joined(separator: "\n")
    }

    /// Adapts unit-normalized `[0..1]` fractional coordinates (emitted by some open vision models)
    /// into picture pixel coordinates without ever altering genuine integer pixel coordinates.
    public static func adaptNormalizedCoordinates(
        action: DesktopAction,
        pictureSize: CGSize
    ) -> DesktopAction {
        guard pictureSize.width >= 100, pictureSize.height >= 100 else { return action }

        func isUnitFractional(_ pt: CGPoint) -> Bool {
            guard pt.x >= 0, pt.x <= 1.0, pt.y >= 0, pt.y <= 1.0 else { return false }
            let xHasFraction = pt.x > 0 && pt.x < 1.0
            let yHasFraction = pt.y > 0 && pt.y < 1.0
            return xHasFraction || yHasFraction
        }

        func scale(_ pt: CGPoint) -> CGPoint {
            guard isUnitFractional(pt) else { return pt }
            return CGPoint(x: pt.x * pictureSize.width, y: pt.y * pictureSize.height)
        }

        func allUnitNormalized(_ points: [CGPoint]) -> Bool {
            guard !points.isEmpty else { return false }
            let allInUnitBox = points.allSatisfy { $0.x >= 0 && $0.x <= 1.0 && $0.y >= 0 && $0.y <= 1.0 }
            let anyFractional = points.contains { ($0.x > 0 && $0.x < 1.0) || ($0.y > 0 && $0.y < 1.0) }
            return allInUnitBox && anyFractional
        }

        func scaleUnchecked(_ pt: CGPoint) -> CGPoint {
            CGPoint(x: pt.x * pictureSize.width, y: pt.y * pictureSize.height)
        }

        switch action {
        case .move(let pt, let speed):
            return .move(point: scale(pt), speed: speed)
        case .click(let btn, let count, let maybePt):
            return .click(button: btn, count: count, point: maybePt.map(scale))
        case .clickLabel(let text, let maybePt, let btn, let count):
            return .clickLabel(text: text, nearPoint: maybePt.map(scale), button: btn, count: count)
        case .typeInto(let target, let maybePt, let text, let submit):
            return .typeInto(targetText: target, nearPoint: maybePt.map(scale), text: text, submit: submit)
        case .drag(let from, let to, let waypoints, let btn, let speed):
            let allPts = [from, to] + waypoints
            guard allUnitNormalized(allPts) else { return action }
            return .drag(
                from: scaleUnchecked(from),
                to: scaleUnchecked(to),
                waypoints: waypoints.map(scaleUnchecked),
                button: btn,
                speed: speed
            )
        case .scroll(let dy, let dx, let maybeAt):
            return .scroll(deltaY: dy, deltaX: dx, at: maybeAt.map(scale))
        case .confirm(let ms, let pt, let desc):
            return .confirm(milliseconds: ms, point: scale(pt), description: desc)
        case .draw(var drawing):
            if allUnitNormalized(drawing.points) {
                drawing.points = drawing.points.map(scaleUnchecked)
                if let r = drawing.radius, r > 0, r < 1.0 {
                    drawing.radius = r * min(pictureSize.width, pictureSize.height)
                }
            }
            return .draw(drawing)
        case .inspectRegion(let x, let y, let w, let h):
            let inUnit = x >= 0 && x <= 1.0 && y >= 0 && y <= 1.0 && w > 0 && w <= 1.0 && h > 0 && h <= 1.0
            let anyFrac = (x > 0 && x < 1.0) || (y > 0 && y < 1.0) || (w > 0 && w < 1.0) || (h > 0 && h < 1.0)
            if inUnit && anyFrac {
                return .inspectRegion(
                    x: x * pictureSize.width,
                    y: y * pictureSize.height,
                    width: max(24, w * pictureSize.width),
                    height: max(24, h * pictureSize.height)
                )
            }
            return action
        default:
            return action
        }
    }

    /// Coordinate space spoken by the vision model:
    /// - `.norm1000` (`0..1000` normalized grid, Freefall / Gemini / Qwen-VL native post-training space)
    /// - `.pixels` (raw picture pixels, default for Claude / GPT)
    public enum ModelCoordinateSpace: String, Equatable, Sendable {
        case pixels
        case norm1000
    }

    /// Auto-selects the model's native grounding coordinate space so Gemini & Qwen-VL models
    /// never suffer 16:9 vertical stretch drift when estimating coordinates.
    public static func preferredCoordinateSpace(forModel model: String) -> ModelCoordinateSpace {
        let lower = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.contains("gemini") || lower.contains("qwen") {
            return .norm1000
        }
        return .pixels
    }

    /// Converts coordinates emitted in the `0..1000` normalized grid (`[0, 999]` → `[0, size-1]`)
    /// into exact picture pixels before passing to `DesktopInput` or `VisualTextSnapper`.
    public static func convertFromNorm1000(
        action: DesktopAction,
        pictureSize: CGSize
    ) -> DesktopAction {
        guard pictureSize.width >= 100, pictureSize.height >= 100 else { return action }
        func mapPt(_ pt: CGPoint) -> CGPoint {
            // If model emitted 0..1 fractional coords, adapt those too
            if pt.x >= 0 && pt.x <= 1.0 && pt.y >= 0 && pt.y <= 1.0 && ((pt.x > 0 && pt.x < 1.0) || (pt.y > 0 && pt.y < 1.0)) {
                return CGPoint(x: (pt.x * pictureSize.width).rounded(), y: (pt.y * pictureSize.height).rounded())
            }
            let cx = min(999.0, max(0.0, pt.x)) / 1000.0 * pictureSize.width
            let cy = min(999.0, max(0.0, pt.y)) / 1000.0 * pictureSize.height
            return CGPoint(x: min(pictureSize.width - 1, max(0, cx)).rounded(),
                           y: min(pictureSize.height - 1, max(0, cy)).rounded())
        }
        switch action {
        case .move(let pt, let speed):
            return .move(point: mapPt(pt), speed: speed)
        case .click(let btn, let count, let maybePt):
            return .click(button: btn, count: count, point: maybePt.map(mapPt))
        case .clickLabel(let text, let maybePt, let btn, let count):
            return .clickLabel(text: text, nearPoint: maybePt.map(mapPt), button: btn, count: count)
        case .typeInto(let target, let maybePt, let text, let submit):
            return .typeInto(targetText: target, nearPoint: maybePt.map(mapPt), text: text, submit: submit)
        case .drag(let from, let to, let waypoints, let btn, let speed):
            return .drag(from: mapPt(from), to: mapPt(to), waypoints: waypoints.map(mapPt), button: btn, speed: speed)
        case .scroll(let dy, let dx, let maybeAt):
            return .scroll(deltaY: dy, deltaX: dx, at: maybeAt.map(mapPt))
        case .confirm(let ms, let pt, let desc):
            return .confirm(milliseconds: ms, point: mapPt(pt), description: desc)
        case .draw(var drawing):
            drawing.points = drawing.points.map(mapPt)
            if let r = drawing.radius, r > 0 {
                drawing.radius = (min(1000.0, r) / 1000.0 * min(pictureSize.width, pictureSize.height)).rounded()
            }
            return .draw(drawing)
        case .ink(var stroke):
            stroke.points = stroke.points.map(mapPt)
            return .ink(stroke)
        case .inspectRegion(let x, let y, let w, let h):
            let p = mapPt(CGPoint(x: x, y: y))
            let pw = max(24, (min(1000.0, max(0, w)) / 1000.0 * pictureSize.width).rounded())
            let ph = max(24, (min(1000.0, max(0, h)) / 1000.0 * pictureSize.height).rounded())
            return .inspectRegion(x: p.x, y: p.y, width: pw, height: ph)
        default:
            return action
        }
    }

    /// Strips stray web-gateway citation markers (e.g. `[cite: 1]`, `[cite: 1, 2]`) from assistant
    /// replies before HUD rendering and TTS playback while keeping Markdown links and code indices intact.
    public static func sanitizeDisplayReply(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var working = text
        var didModify = false
        let tagged = scanTaggedBlocks(in: working)
        if !tagged.isEmpty {
            didModify = true
            for block in tagged.reversed() {
                working.removeSubrange(block.fullRange)
            }
        }
        if let regex = try? NSRegularExpression(pattern: #"\s*\[\s*cite\s*:\s*[0-9,\s-]+\]"#, options: [.caseInsensitive]) {
            let range = NSRange(working.startIndex..<working.endIndex, in: working)
            if regex.firstMatch(in: working, options: [], range: range) != nil {
                didModify = true
                working = regex.stringByReplacingMatches(in: working, options: [], range: range, withTemplate: "")
            }
        }
        guard didModify else { return text }
        return working
            .replacingOccurrences(of: " .", with: ".")
            .replacingOccurrences(of: " 。", with: "。")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Formats attachments for text-only Accessibility fallback mode so image attachments are
    /// explicitly marked as omitted while text/file attachments remain preserved.
    public static func formatAttachmentsForTextOnlyModel(_ attachments: [ComposerAttachment]) -> String {
        guard !attachments.isEmpty else { return "" }
        return attachments.map { attachment in
            if attachment.kind == .image {
                return "[Attached image: \(attachment.displayName) (\(attachment.formattedByteCount)) — omitted in text-only Accessibility mode]"
            }
            return VisionTurnClient.formatAttachedFileBlock(for: attachment)
        }.joined(separator: "\n\n")
    }

    /// Extracts emulated tool-call payloads from OSS model text outputs, tolerating
    /// `<tool_call>`, `<function_call>`, `[TOOL_CALL]` tags, nested fenced JSON, trailing
    /// commas, stringified `arguments`, and `parameters` aliases.
    public static func extractEmulatedToolCallPayloads(from text: String) -> [(name: String, arguments: [String: Any])] {
        guard !text.isEmpty else { return [] }
        let blocks = extractTaggedPayloads(from: text)
        guard !blocks.isEmpty else { return [] }

        var results: [(name: String, arguments: [String: Any])] = []
        for rawBlock in blocks {
            // Support Qwen3 / Qwen4 native XML tool-call syntax:
            // `<function=click><parameter=X>600</parameter><parameter=Y>850</parameter></function>`
            let xmlCalls = parseXMLFunctionToolCalls(from: rawBlock)
            if !xmlCalls.isEmpty {
                results.append(contentsOf: xmlCalls)
                continue
            }

            let normalized = stripFencesAndTrailingCommas(rawBlock)
            guard let data = normalized.data(using: .utf8),
                  let parsed = try? JSONSerialization.jsonObject(with: data) else {
                continue
            }
            let items: [[String: Any]]
            if let dict = parsed as? [String: Any] {
                if let list = dict["tool_calls"] as? [[String: Any]] {
                    items = list
                } else {
                    items = [dict]
                }
            } else if let arr = parsed as? [[String: Any]] {
                items = arr
            } else {
                continue
            }

            for item in items {
                if let fn = item["function"] as? [String: Any],
                   let rawName = fn["name"] as? String {
                    let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !name.isEmpty else { continue }
                    let rawArgs = fn["arguments"] ?? fn["parameters"] ?? [:]
                    results.append((name: name, arguments: decodeEmulatedArguments(rawArgs)))
                } else if let rawName = (item["name"] as? String) ?? (item["tool"] as? String) {
                    let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !name.isEmpty else { continue }
                    let rawArgs = item["arguments"] ?? item["parameters"] ?? item["args"] ?? item["input"] ?? [:]
                    results.append((name: name, arguments: decodeEmulatedArguments(rawArgs)))
                }
            }
        }
        return results
    }

    public struct TaggedBlock: Sendable {
        public let fullRange: Range<String.Index>
        public let innerPayload: String

        public init(fullRange: Range<String.Index>, innerPayload: String) {
            self.fullRange = fullRange
            self.innerPayload = innerPayload
        }
    }

    /// Scans `<tool_call>...</tool_call>`, `<function_call>...</function_call>`, and
    /// `[TOOL_CALL]...[/TOOL_CALL]` blocks in document order using linear case-insensitive
    /// `String.range(of:)` without backtracking regexes.
    public static func scanTaggedBlocks(in text: String) -> [TaggedBlock] {
        let tagPairs: [(open: String, close: String)] = [
            ("<tool_call>", "</tool_call>"),
            ("<function_call>", "</function_call>"),
            ("[TOOL_CALL]", "[/TOOL_CALL]")
        ]

        var blocks: [TaggedBlock] = []
        var cursor = text.startIndex
        while cursor < text.endIndex {
            var earliestMatch: (openRange: Range<String.Index>, closeTag: String)?
            for pair in tagPairs {
                guard let foundOpen = text.range(of: pair.open, options: .caseInsensitive, range: cursor..<text.endIndex) else {
                    continue
                }
                if earliestMatch == nil || foundOpen.lowerBound < earliestMatch!.openRange.lowerBound {
                    earliestMatch = (foundOpen, pair.close)
                }
            }

            guard let match = earliestMatch else { break }
            if let closeRange = text.range(of: match.closeTag, options: .caseInsensitive, range: match.openRange.upperBound..<text.endIndex) {
                let payload = String(text[match.openRange.upperBound..<closeRange.lowerBound])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                blocks.append(TaggedBlock(
                    fullRange: match.openRange.lowerBound..<closeRange.upperBound,
                    innerPayload: payload
                ))
                cursor = closeRange.upperBound
            } else {
                cursor = match.openRange.upperBound
            }
        }
        return blocks
    }

    private static func extractTaggedPayloads(from text: String) -> [String] {
        scanTaggedBlocks(in: text)
            .map(\.innerPayload)
            .filter { !$0.isEmpty }
    }

    private static func stripFencesAndTrailingCommas(_ raw: String) -> String {
        var candidate = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let open = candidate.range(of: "```") {
            let afterOpen = open.upperBound
            let bodyStart: String.Index
            if let nl = candidate[afterOpen...].firstIndex(of: "\n") {
                bodyStart = candidate.index(after: nl)
            } else {
                bodyStart = afterOpen
            }
            if let close = candidate.range(of: "```", range: bodyStart..<candidate.endIndex) {
                candidate = String(candidate[bodyStart..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        if let start = candidate.firstIndex(where: { $0 == "{" || $0 == "[" }),
           let end = candidate.lastIndex(where: { $0 == "}" || $0 == "]" }),
           start <= end {
            candidate = String(candidate[start...end])
        }
        return removeTrailingCommasOutsideStrings(candidate)
    }

    private static func removeTrailingCommasOutsideStrings(_ json: String) -> String {
        var out = ""
        out.reserveCapacity(json.count)
        var inString = false
        var escaped = false
        var idx = json.startIndex
        while idx < json.endIndex {
            let ch = json[idx]
            if inString {
                out.append(ch)
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inString = false
                }
            } else if ch == "\"" {
                inString = true
                out.append(ch)
            } else if ch == "," {
                var lookahead = json.index(after: idx)
                while lookahead < json.endIndex && json[lookahead].isWhitespace {
                    lookahead = json.index(after: lookahead)
                }
                if lookahead < json.endIndex && (json[lookahead] == "}" || json[lookahead] == "]") {
                    // Omit trailing comma before closing brace/bracket.
                } else {
                    out.append(ch)
                }
            } else {
                out.append(ch)
            }
            idx = json.index(after: idx)
        }
        return out
    }

    private static func decodeEmulatedArguments(_ raw: Any) -> [String: Any] {
        if let dict = raw as? [String: Any] {
            return dict
        }
        if let str = raw as? String {
            let cleaned = stripFencesAndTrailingCommas(str)
            if let data = cleaned.data(using: .utf8),
               let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                return dict
            }
        }
        return [:]
    }

    /// Parses Qwen3 / Qwen4 XML tool calls inside `<tool_call>...</tool_call>`:
    /// `<function=click_mouse><parameter=x>600</parameter><parameter=y>850</parameter></function>`
    /// Normalizes parameter keys to lowercase so uppercase aliases like `X`/`Y` match desktop parsers.
    private static func parseXMLFunctionToolCalls(from rawBlock: String) -> [(name: String, arguments: [String: Any])] {
        guard rawBlock.range(of: "<function=", options: .caseInsensitive) != nil else { return [] }
        var results: [(name: String, arguments: [String: Any])] = []
        var cursor = rawBlock.startIndex

        while let fnOpen = rawBlock.range(of: "<function=", options: .caseInsensitive, range: cursor..<rawBlock.endIndex) {
            guard let nameEnd = rawBlock[fnOpen.upperBound...].firstIndex(of: ">") else { break }
            let fnName = String(rawBlock[fnOpen.upperBound..<nameEnd])
                .trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n\"'"))
            let bodyStart = rawBlock.index(after: nameEnd)
            let bodyEnd: String.Index
            if let fnClose = rawBlock.range(of: "</function>", options: .caseInsensitive, range: bodyStart..<rawBlock.endIndex) {
                bodyEnd = fnClose.lowerBound
                cursor = fnClose.upperBound
            } else {
                bodyEnd = rawBlock.endIndex
                cursor = rawBlock.endIndex
            }

            guard !fnName.isEmpty else { continue }
            let body = String(rawBlock[bodyStart..<bodyEnd])
            var args: [String: Any] = [:]
            var pCursor = body.startIndex
            while let pOpen = body.range(of: "<parameter=", options: .caseInsensitive, range: pCursor..<body.endIndex) {
                guard let keyEnd = body[pOpen.upperBound...].firstIndex(of: ">") else { break }
                let rawKey = String(body[pOpen.upperBound..<keyEnd])
                    .trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n\"'"))
                let valStart = body.index(after: keyEnd)
                guard let pClose = body.range(of: "</parameter>", options: .caseInsensitive, range: valStart..<body.endIndex) else {
                    break
                }
                let rawVal = String(body[valStart..<pClose.lowerBound])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                pCursor = pClose.upperBound
                guard !rawKey.isEmpty else { continue }
                let key = rawKey.lowercased()
                args[key] = parseXMLParameterValue(rawVal)
            }
            results.append((name: fnName, arguments: args))
        }
        return results
    }

    private static func parseXMLParameterValue(_ raw: String) -> Any {
        let lower = raw.lowercased()
        if lower == "true" { return true }
        if lower == "false" { return false }
        if let intVal = Int(raw) { return intVal }
        if let dblVal = Double(raw), dblVal.isFinite { return dblVal }
        if (raw.hasPrefix("[") && raw.hasSuffix("]")) || (raw.hasPrefix("{") && raw.hasSuffix("}")),
           let data = raw.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) {
            return json
        }
        return raw
    }
}
