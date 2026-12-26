import CoreGraphics
import DesktopControl
import Foundation

extension VisionTurnClient {
// MARK: - Tool & Inline DSL Parsing Helpers
public static func retryDelayMilliseconds(from response: HTTPURLResponse?, defaultMs: Int) -> Int {
    guard let raw = response?.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespacesAndNewlines),
          !raw.isEmpty,
          let seconds = Double(raw),
          seconds.isFinite,
          seconds > 0 else {
        return defaultMs
    }
    let ms = Int((seconds * 1000.0).rounded())
    return min(max(ms, 1_000), 8_000)
}

public static func parseToolCallCompatible(
    name: String,
    arguments: [String: Any],
    pictureSize: CGSize
) -> DesktopAction? {
    let normalizedName = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

    if normalizedName == "list_windows" {
        return .listWindows
    }

    if normalizedName == "select_window" {
        if let wid = (arguments["window_id"] as? Int) ?? (arguments["window_id"] as? NSNumber)?.intValue, wid > 0 {
            return .selectWindow(windowID: UInt32(wid))
        }
        return nil
    }

    if normalizedName == "capture_scope" {
        let scope = ((arguments["scope"] as? String) ?? "window").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return .captureScope(desktop: scope == "desktop" || scope == "full" || scope == "screen")
    }

    if normalizedName == "list_menus" {
        return .listMenus
    }

    if normalizedName == "set_value" {
        if let eid = (arguments["element_id"] as? Int) ?? (arguments["element_id"] as? NSNumber)?.intValue,
           let val = arguments["value"] as? String {
            return .setValue(elementID: eid, value: val)
        }
        return nil
    }

    if normalizedName == "set_window_frame" {
        if let x = num(arguments["x"]), let y = num(arguments["y"]),
           let w = num(arguments["width"]), let h = num(arguments["height"]) {
            return .setWindowFrame(x: x, y: y, width: w, height: h)
        }
        return nil
    }

    if normalizedName == "click_mouse", (arguments["from_zoom"] as? Bool) == true,
       let x = num(arguments["x"]), let y = num(arguments["y"]) {
        let btnRaw = (arguments["button"] as? String)?.lowercased() ?? "left"
        let btn: MouseButtonKind = btnRaw == "right" ? .right : (btnRaw == "middle" ? .middle : .left)
        let cntRaw = (arguments["click_type"] as? String)?.lowercased() ?? "single"
        let cnt: ClickCountKind = cntRaw == "double" ? .double : (cntRaw == "triple" ? .triple : .single)
        return .clickZoom(button: btn, count: cnt, point: CGPoint(x: x, y: y))
    }

    if normalizedName == "task_complete" || normalizedName == "complete_task" {
        let summary = (arguments["summary"] as? String)
            ?? (arguments["message"] as? String)
            ?? (arguments["result"] as? String)
        return .stop(summary: summary)
    }

    if normalizedName == "draw_on_screen" || normalizedName == "annotate_screen" || normalizedName == "draw" {
        let rawKind = ((arguments["kind"] as? String) ?? (arguments["shape"] as? String) ?? (arguments["type"] as? String) ?? "box")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        if rawKind == "freehand" || rawKind == "pen" {
            var inkArgs = arguments
            inkArgs["tool"] = "pen"
            if let action = DesktopCommandParser.parseToolCall(name: "ink_stroke", arguments: inkArgs, pictureSize: pictureSize) {
                return action
            }
        }

        if rawKind == "arrow" {
            if let x1 = num(arguments["x1"] ?? arguments["x"] ?? arguments["from_x"]),
               let y1 = num(arguments["y1"] ?? arguments["y"] ?? arguments["from_y"]),
               let x2 = num(arguments["x2"] ?? arguments["to_x"]),
               let y2 = num(arguments["y2"] ?? arguments["to_y"]) {
                let dx = x2 - x1
                let dy = y2 - y1
                let len = hypot(dx, dy)
                var pts = [CGPoint(x: x1, y: y1), CGPoint(x: x2, y: y2)]
                if len > 8 {
                    let ux = dx / len
                    let uy = dy / len
                    let headLen = min(18.0, max(10.0, len * 0.24))
                    let wing = headLen * 0.52
                    let pLeft = CGPoint(x: x2 - ux * headLen - uy * wing, y: y2 - uy * headLen + ux * wing)
                    let pRight = CGPoint(x: x2 - ux * headLen + uy * wing, y: y2 - uy * headLen - ux * wing)
                    pts.append(contentsOf: [pLeft, CGPoint(x: x2, y: y2), pRight])
                }
                return .draw(DesktopDrawing(
                    id: (arguments["id"] as? String) ?? UUID().uuidString,
                    kind: .polyline,
                    points: pts,
                    color: arguments["color"] as? String,
                    fillColor: arguments["fill"] as? String,
                    strokeColor: arguments["stroke"] as? String,
                    width: num(arguments["width"]) ?? 3.5,
                    text: arguments["text"] as? String,
                    pictureSize: pictureSize
                ))
            }
        }

        // Normalize draw_on_screen shape/x/y/width/height into annotate_screen schema
        var adapted = arguments
        adapted["kind"] = rawKind
        if adapted["x1"] == nil, let x = num(adapted["x"]) {
            adapted["x1"] = x
        }
        if adapted["y1"] == nil, let y = num(adapted["y"]) {
            adapted["y1"] = y
        }
        if rawKind == "circle" {
            if adapted["radius"] == nil, let w = num(adapted["width"]) {
                adapted["radius"] = max(8.0, w * 0.5)
            }
        } else if adapted["x2"] == nil || adapted["y2"] == nil,
                  let x1 = num(adapted["x1"]),
                  let y1 = num(adapted["y1"]),
                  let w = num(adapted["width"]),
                  let h = num(adapted["height"]) {
            adapted["x2"] = x1 + w
            adapted["y2"] = y1 + h
        }
        return DesktopCommandParser.parseToolCall(name: "annotate_screen", arguments: adapted, pictureSize: pictureSize)
    }

    return DesktopCommandParser.parseToolCall(name: normalizedName, arguments: arguments, pictureSize: pictureSize)
}

/// Extracts inline desktop actions from `message.content` when native `tool_calls` were not emitted:
/// 1. ` ```skydive ... ``` ` fenced DSL blocks (supporting both Skydive line syntax & function calls)
/// 2. Generic/unlabeled fenced blocks (` ``` ... ``` `, ` ```dsl ... ``` `) containing valid commands
/// 3. ` ```json ... ``` ` fenced blocks containing `{"name":..., "arguments":...}` or tool arrays
/// 4. Unambiguous function-call lines (`draw_on_screen(...)`, `click(...)`, `task_complete(...)`)
///    or coordinate-bearing DSL lines in mixed prose (without false-matching English sentences).
/// Separates inline `<think>...</think>` blocks emitted by Qwen/DeepSeek local models
/// so reasoning appears in Session Inspector rather than polluting the visible reply.
public static func splitInlineThinkBlocks(from raw: String) -> (visible: String, thinking: String?) {
    guard raw.contains("<think>") else { return (raw, nil) }
    var remaining = raw
    var thinkParts: [String] = []
    while let open = remaining.range(of: "<think>") {
        if let close = remaining.range(of: "</think>", range: open.upperBound..<remaining.endIndex) {
            let inner = String(remaining[open.upperBound..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !inner.isEmpty { thinkParts.append(inner) }
            remaining.removeSubrange(open.lowerBound..<close.upperBound)
        } else {
            let inner = String(remaining[open.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !inner.isEmpty { thinkParts.append(inner) }
            remaining.removeSubrange(open.lowerBound..<remaining.endIndex)
        }
    }
    let cleaned = remaining.trimmingCharacters(in: .whitespacesAndNewlines)
    return (cleaned, thinkParts.isEmpty ? nil : thinkParts.joined(separator: "\n"))
}

public static func extractInlineActions(from text: String, pictureSize: CGSize) -> [DesktopAction] {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return [] }

    var positionedBlocks: [(location: String.Index, actions: [DesktopAction])] = []
    var excludedRanges: [Range<String.Index>] = []

    // 1. Scan all tagged blocks (`<tool_call>`, `<function_call>`, `[TOOL_CALL]`) using linear
    // case-insensitive `String.range(of:)` and record their exact ranges in `excludedRanges`.
    let taggedBlocks = ModelCapabilityEmulator.scanTaggedBlocks(in: trimmed)
    let taggedRanges = taggedBlocks.map(\.fullRange)
    excludedRanges.append(contentsOf: taggedRanges)

    for block in taggedBlocks {
        let taggedSlice = String(trimmed[block.fullRange])
        let payloads = ModelCapabilityEmulator.extractEmulatedToolCallPayloads(from: taggedSlice)
        var blockActions: [DesktopAction] = []
        if !payloads.isEmpty {
            for payload in payloads {
                if let action = parseToolCallCompatible(name: payload.name, arguments: payload.arguments, pictureSize: pictureSize) {
                    blockActions.append(action)
                }
            }
        } else if !block.innerPayload.isEmpty {
            blockActions.append(contentsOf: parseJSONToolCallsBlock(block.innerPayload, pictureSize: pictureSize))
        }
        if !blockActions.isEmpty {
            positionedBlocks.append((block.fullRange.lowerBound, blockActions))
        }
    }

    // 2. Scan fenced code blocks, skipping any fence that overlaps or falls inside a tagged block.
    var searchStart = trimmed.startIndex
    while let openRange = trimmed.range(of: "```", range: searchStart..<trimmed.endIndex) {
        if let containingTag = taggedRanges.first(where: { $0.contains(openRange.lowerBound) }) {
            searchStart = containingTag.upperBound
            continue
        }
        guard let closeRange = trimmed.range(of: "```", range: openRange.upperBound..<trimmed.endIndex) else {
            break
        }
        let fenceRange = openRange.lowerBound..<closeRange.upperBound
        searchStart = closeRange.upperBound
        excludedRanges.append(fenceRange)

        if taggedRanges.contains(where: { $0.overlaps(fenceRange) }) {
            continue
        }

        let inner = String(trimmed[openRange.upperBound..<closeRange.lowerBound])
        let firstNewline = inner.firstIndex(of: "\n")
        let langTag = firstNewline.map { String(inner[..<$0]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased() } ?? ""
        let body = firstNewline.map { String(inner[inner.index(after: $0)...]) } ?? inner

        var fenceActions: [DesktopAction] = []
        if langTag == "json" {
            fenceActions.append(contentsOf: parseJSONToolCallsBlock(body, pictureSize: pictureSize))
        } else if langTag == "skydive" || langTag == "dsl" || langTag.isEmpty || langTag == "text" || langTag == "plaintext" {
            for rawLine in body.components(separatedBy: .newlines) {
                let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !line.isEmpty, !line.hasPrefix("#"), !line.hasPrefix("//") else { continue }
                if let fnAction = parseFunctionStyleCall(line, pictureSize: pictureSize) {
                    fenceActions.append(fnAction)
                } else if let lineAction = DesktopCommandParser.parseSingleLine(line, pictureSize: pictureSize) {
                    fenceActions.append(lineAction)
                }
            }
        }
        if !fenceActions.isEmpty {
            positionedBlocks.append((fenceRange.lowerBound, fenceActions))
        }
    }

    positionedBlocks.sort { $0.location < $1.location }
    var actions = positionedBlocks.flatMap(\.actions)

    // 3. Sort and merge `excludedRanges` before building `outsideText` so cursor never rewinds.
    excludedRanges.sort { $0.lowerBound < $1.lowerBound }
    var mergedExcluded: [Range<String.Index>] = []
    for range in excludedRanges {
        if let last = mergedExcluded.last, range.lowerBound <= last.upperBound {
            mergedExcluded[mergedExcluded.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
        } else {
            mergedExcluded.append(range)
        }
    }

    var outsideText = ""
    var cursor = trimmed.startIndex
    for range in mergedExcluded {
        if cursor < range.lowerBound {
            outsideText.append(contentsOf: trimmed[cursor..<range.lowerBound])
            outsideText.append("\n")
        }
        cursor = max(cursor, range.upperBound)
    }
    if cursor < trimmed.endIndex {
        outsideText.append(contentsOf: trimmed[cursor..<trimmed.endIndex])
    }

    for rawLine in outsideText.components(separatedBy: .newlines) {
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { continue }
        if let fnAction = parseFunctionStyleCall(line, pictureSize: pictureSize) {
            actions.append(fnAction)
        } else if isUnambiguousStandaloneDSLLine(line),
                  let lineAction = DesktopCommandParser.parseSingleLine(line, pictureSize: pictureSize) {
            actions.append(lineAction)
        }
    }

    return actions
}

private static func isUnambiguousStandaloneDSLLine(_ line: String) -> Bool {
    let lower = line.lowercased()
    if lower.hasPrefix("move") || lower.hasPrefix("scroll") || lower.hasPrefix("drag ") {
        return line.contains(",")
    }
    if lower.hasPrefix("click ") || lower.hasPrefix("doubleclick ") || lower.hasPrefix("tripleclick ") || lower.hasPrefix("rightclick ") {
        return line.contains(",")
    }
    if lower.hasPrefix("circle ") || lower.hasPrefix("box ") || lower.hasPrefix("rect ") || lower.hasPrefix("fill ") || lower.hasPrefix("platter ") || lower.hasPrefix("polyline ") {
        return line.contains(",")
    }
    if lower.hasPrefix("label ") {
        return line.contains(",") && line.contains(":")
    }
    if lower.hasPrefix("hotkey ") || lower.hasPrefix("symbolic_hotkey ") || lower.hasPrefix("clearannotations") || lower.hasPrefix("clear_annotations") {
        return true
    }
    return false
}

static func parseJSONToolCallsBlock(_ raw: String, pictureSize: CGSize) -> [DesktopAction] {
    let cleaned = extractBalancedJSON(from: raw)
    guard let data = cleaned.data(using: .utf8),
          let parsed = try? JSONSerialization.jsonObject(with: data) else {
        return []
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
        return []
    }

    var out: [DesktopAction] = []
    for item in items {
        if let fn = item["function"] as? [String: Any], let name = fn["name"] as? String {
            let (args, _) = decodeToolArguments(fn["arguments"])
            if let action = parseToolCallCompatible(name: name, arguments: args, pictureSize: pictureSize) {
                out.append(action)
            }
        } else if let name = (item["name"] as? String) ?? (item["tool"] as? String) {
            let rawArgs = item["arguments"] ?? item["args"] ?? item["input"] ?? item
            let (args, _) = decodeToolArguments(rawArgs)
            if let action = parseToolCallCompatible(name: name, arguments: args, pictureSize: pictureSize) {
                out.append(action)
            }
        }
    }
    return out
}

private static let functionStyleCallRegex = try? NSRegularExpression(
    pattern: #"([A-Za-z_][A-Za-z0-9_]*)\(([^()\n]*)\)"#
)

static func parseFunctionStyleCall(_ line: String, pictureSize: CGSize) -> DesktopAction? {
    // Match `tool_name(key=value, ...)` either alone on a line or embedded after prose
    guard let regex = functionStyleCallRegex,
          let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
          let nameRange = Range(match.range(at: 1), in: line),
          let argsRange = Range(match.range(at: 2), in: line) else {
        return nil
    }

    let name = String(line[nameRange])
    let supportedNames: Set<String> = [
        "draw_on_screen", "annotate_screen", "draw",
        "click", "click_mouse", "move", "move_mouse",
        "drag", "drag_mouse", "scroll", "scroll_screen",
        "type_text", "text", "press_key", "press", "hotkey",
        "wait", "sleep", "clear_annotations", "switch_display",
        "memory_note", "task_complete", "complete_task", "finish_task", "stop"
    ]
    guard supportedNames.contains(name.lowercased()) else { return nil }

    let argsRaw = String(line[argsRange]).trimmingCharacters(in: .whitespacesAndNewlines)
    var dict: [String: Any] = [:]

    if argsRaw.hasPrefix("{") && argsRaw.hasSuffix("}"),
       let data = argsRaw.data(using: .utf8),
       let jsonDict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
        dict = jsonDict
    } else if !argsRaw.isEmpty {
        let parts = splitKeyValueArguments(argsRaw)
        var positional: [String] = []
        for part in parts {
            if let eq = part.firstIndex(of: "=") {
                let k = String(part[..<eq]).trimmingCharacters(in: .whitespacesAndNewlines)
                let vRaw = String(part[part.index(after: eq)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                dict[k] = parseScalarLiteral(vRaw)
            } else {
                positional.append(part.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
        if !positional.isEmpty {
            let lowerName = name.lowercased()
            if (lowerName == "click" || lowerName == "click_mouse" || lowerName == "move" || lowerName == "move_mouse"),
               positional.count >= 2 {
                dict["x"] = parseScalarLiteral(positional[0])
                dict["y"] = parseScalarLiteral(positional[1])
            } else if (lowerName == "task_complete" || lowerName == "complete_task" || lowerName == "finish_task" || lowerName == "stop"),
                      let first = positional.first {
                dict["summary"] = parseScalarLiteral(first)
            } else if (lowerName == "type_text" || lowerName == "text"), let first = positional.first {
                dict["text"] = parseScalarLiteral(first)
            }
        }
    }

    return parseToolCallCompatible(name: name, arguments: dict, pictureSize: pictureSize)
}

private static func splitKeyValueArguments(_ raw: String) -> [String] {
    var parts: [String] = []
    var current = ""
    var quoteChar: Character?
    var escaped = false
    var bracketDepth = 0

    for ch in raw {
        if escaped {
            current.append(ch)
            escaped = false
            continue
        }
        if ch == "\\" && quoteChar != nil {
            current.append(ch)
            escaped = true
            continue
        }
        if let q = quoteChar {
            current.append(ch)
            if ch == q { quoteChar = nil }
            continue
        }
        if ch == "\"" || ch == "'" {
            quoteChar = ch
            current.append(ch)
        } else if ch == "[" || ch == "{" {
            bracketDepth += 1
            current.append(ch)
        } else if ch == "]" || ch == "}" {
            bracketDepth = max(0, bracketDepth - 1)
            current.append(ch)
        } else if ch == "," && bracketDepth == 0 {
            parts.append(current)
            current = ""
        } else {
            current.append(ch)
        }
    }
    if !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        parts.append(current)
    }
    return parts
}

private static func parseScalarLiteral(_ raw: String) -> Any {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if (trimmed.hasPrefix("\"") && trimmed.hasSuffix("\"")) || (trimmed.hasPrefix("'") && trimmed.hasSuffix("'")),
       trimmed.count >= 2 {
        return String(trimmed.dropFirst().dropLast())
    }
    if trimmed.lowercased() == "true" { return true }
    if trimmed.lowercased() == "false" { return false }
    if let i = Int(trimmed) { return i }
    if let d = Double(trimmed) { return d }
    if (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")) || (trimmed.hasPrefix("{") && trimmed.hasSuffix("}")),
       let data = trimmed.data(using: .utf8),
       let obj = try? JSONSerialization.jsonObject(with: data) {
        return obj
    }
    return trimmed
}

static func decodeToolArguments(_ raw: Any?) -> ([String: Any], String) {
    if let dict = raw as? [String: Any] {
        let data = try? JSONSerialization.data(withJSONObject: dict)
        let str = data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return (dict, str)
    }
    if let str = raw as? String {
        let cleaned = extractBalancedJSON(from: str)
        if let data = cleaned.data(using: .utf8),
           let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            return (dict, cleaned)
        }
        return ([:], str)
    }
    return ([:], "{}")
}

static func extractMessageText(from content: Any?) -> String {
    if let s = content as? String {
        return s
    }
    if let blocks = content as? [[String: Any]] {
        return blocks.compactMap { block in
            if let text = block["text"] as? String { return text }
            return nil
        }.joined(separator: "\n")
    }
    return ""
}

private static func extractBalancedJSON(from text: String) -> String {
    var candidate = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if let open = candidate.range(of: "```"),
       let close = candidate.range(of: "```", range: open.upperBound..<candidate.endIndex) {
        let inner = String(candidate[open.upperBound..<close.lowerBound])
        if let nl = inner.firstIndex(of: "\n") {
            let firstLine = String(inner[..<nl]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if firstLine.isEmpty || firstLine == "json" {
                candidate = String(inner[inner.index(after: nl)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
    }
    guard let start = candidate.firstIndex(where: { $0 == "{" || $0 == "[" }) else {
        return candidate
    }
    let openChar = candidate[start]
    let closeChar: Character = openChar == "{" ? "}" : "]"
    var depth = 0
    var inString = false
    var escaped = false
    var idx = start
    while idx < candidate.endIndex {
        let ch = candidate[idx]
        if inString {
            if escaped {
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == "\"" {
                inString = false
            }
        } else {
            if ch == "\"" {
                inString = true
            } else if ch == openChar {
                depth += 1
            } else if ch == closeChar {
                depth -= 1
                if depth == 0 {
                    return String(candidate[start...idx])
                }
            }
        }
        idx = candidate.index(after: idx)
    }
    return candidate
}

private static func num(_ any: Any?) -> Double? {
    if let d = any as? Double { return d }
    if let i = any as? Int { return Double(i) }
    if let n = any as? NSNumber { return n.doubleValue }
    if let s = any as? String { return Double(s) }
    return nil
}
}
