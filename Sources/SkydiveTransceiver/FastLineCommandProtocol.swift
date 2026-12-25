import CoreGraphics
import DesktopControl
import Foundation

/// Opt-in execution harness mode for vision/desktop turns.
public enum ExecutionHarnessMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case standardTools = "standard_tools"
    case fastLineStream = "fast_line_stream"

    public var id: String { rawValue }
}

/// Parsed representation of a single line in Fast Line-Command Streaming mode.
public enum ParsedFastLine: Equatable, Sendable {
    case say(String)
    case action(DesktopAction)
    case done(String)
    case plainText(String)
}

/// Incremental UTF-8/token line splitter that yields completed visible lines as soon as `\n` arrives,
/// while stripping `<think>...</think>` blocks across chunk boundaries and ignoring code fences.
public struct StreamingLineSplitter: Sendable {
    private var buffer: String = ""
    private var inThinkTag: Bool = false
    private var tagCarry: String = ""

    public init() {}

    /// Feeds a visible (already SSE-unwrapped) text delta and returns completed lines.
    public mutating func append(_ delta: String) -> [String] {
        guard !delta.isEmpty else { return [] }
        let filtered = filterThinkTags(delta)
        guard !filtered.isEmpty else { return [] }
        buffer += filtered

        var lines: [String] = []
        while let newlineIdx = buffer.firstIndex(of: "\n") {
            let rawLine = String(buffer[..<newlineIdx])
            buffer = String(buffer[buffer.index(after: newlineIdx)...])
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            if trimmed.hasPrefix("```") { continue }
            lines.append(contentsOf: Self.splitGluedCommands(trimmed))
        }
        return lines
    }

    /// Flushes any trailing partial line at stream end.
    public mutating func finish() -> [String] {
        let flushedThink = filterThinkTags("")
        if !flushedThink.isEmpty {
            buffer += flushedThink
        }
        tagCarry = ""
        let trimmed = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        buffer = ""
        guard !trimmed.isEmpty, !trimmed.hasPrefix("```") else { return [] }
        return Self.splitGluedCommands(trimmed)
    }

    /// Recovers commands when a streaming provider drops the newline immediately after
    /// `wait <ms>` (e.g. `wait 3000focus "Safari"` -> `["wait 3000", "focus \"Safari\""]`).
    static func splitGluedCommands(_ line: String) -> [String] {
        let knownVerbs = [
            "say", "done", "click", "double", "right", "move", "drag", "stroke", "scroll",
            "type_into", "type", "menu", "press", "hotkey", "focus", "relaunch",
            "quit", "open", "tile", "clip", "list_windows", "select_window",
            "scope", "list_menus", "set_value", "window_frame", "wait", "annotate",
            "clear_annotations"
        ]
        var remaining = line
        var result: [String] = []
        while remaining.lowercased().hasPrefix("wait ") {
            let afterWait = remaining.dropFirst(5).drop(while: { $0 == " " || $0 == "\t" })
            let digits = afterWait.prefix(while: { $0.isNumber })
            guard !digits.isEmpty else { break }
            let tail = afterWait.dropFirst(digits.count)
            guard !tail.isEmpty else { break }
            let tailTrimmed = String(tail).trimmingCharacters(in: .whitespaces)
            let tailLower = tailTrimmed.lowercased()
            let matchesVerb = knownVerbs.contains { v in
                tailLower == v || tailLower.hasPrefix(v + " ") || tailLower.hasPrefix(v + "\"")
            }
            if matchesVerb {
                result.append("wait \(digits)")
                remaining = tailTrimmed
            } else {
                break
            }
        }
        if !remaining.isEmpty {
            result.append(remaining)
        }
        return result
    }

    private mutating func filterThinkTags(_ incoming: String) -> String {
        var working = tagCarry + incoming
        tagCarry = ""
        var output = ""

        while !working.isEmpty {
            if inThinkTag {
                if let closeRange = working.range(of: "</think>", options: .caseInsensitive) {
                    working = String(working[closeRange.upperBound...])
                    inThinkTag = false
                } else {
                    if working.count > 7 {
                        working = String(working.suffix(7))
                    }
                    tagCarry = working
                    break
                }
            } else {
                if let openRange = working.range(of: "<think>", options: .caseInsensitive) {
                    output += String(working[..<openRange.lowerBound])
                    working = String(working[openRange.upperBound...])
                    inThinkTag = true
                } else if let ltIdx = working.lastIndex(of: "<") {
                    let tail = String(working[ltIdx...])
                    if "<think>".hasPrefix(tail.lowercased()) {
                        output += String(working[..<ltIdx])
                        tagCarry = tail
                        break
                    } else {
                        output += working
                        break
                    }
                } else {
                    output += working
                    break
                }
            }
        }
        return output
    }
}

/// Parses a single visible line from Fast Line-Command Streaming mode into a `ParsedFastLine`.
public enum FastLineCommandParser {
    public static func parse(line: String) -> ParsedFastLine? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("```") else { return nil }

        let (verbRaw, rest) = splitVerb(from: trimmed)
        let verb = verbRaw.lowercased()

        switch verb {
        case "say":
            let text = unquoteOrTrim(rest)
            return .say(text)

        case "done":
            let summary = unquoteOrTrim(rest)
            return .done(summary)

        case "click":
            return parseClick(rest: rest, forcedClickCount: nil, forcedButton: nil)

        case "double":
            return parseClick(rest: rest, forcedClickCount: .double, forcedButton: .left)

        case "right":
            return parseClick(rest: rest, forcedClickCount: .single, forcedButton: .right)

        case "move":
            let tokens = tokenize(rest)
            guard tokens.count >= 2,
                  let x = Double(tokens[0]),
                  let y = Double(tokens[1]) else {
                return .plainText(trimmed)
            }
            return .action(.move(point: CGPoint(x: x, y: y), speed: nil))

        case "drag", "stroke":
            let nums = parseCoordinateNumbers(rest)
            guard nums.count >= 4, nums.count % 2 == 0 else {
                return .plainText(trimmed)
            }
            var pts: [CGPoint] = []
            pts.reserveCapacity(nums.count / 2)
            for i in stride(from: 0, to: nums.count, by: 2) {
                pts.append(CGPoint(x: nums[i], y: nums[i + 1]))
            }
            guard let first = pts.first, let last = pts.last else {
                return .plainText(trimmed)
            }
            let mids = pts.count > 2 ? Array(pts[1..<(pts.count - 1)]) : []
            return .action(.drag(
                from: first,
                to: last,
                waypoints: mids,
                button: .left,
                speed: nil
            ))

        case "scroll":
            let tokens = tokenize(rest)
            guard tokens.count >= 1, let dy = Int32(tokens[0]) else {
                return .plainText(trimmed)
            }
            var dx: Int32 = 0
            var point: CGPoint? = nil
            if tokens.count >= 2, let parsedDX = Int32(tokens[1]) {
                dx = parsedDX
                if tokens.count >= 4, let px = Double(tokens[2]), let py = Double(tokens[3]) {
                    point = CGPoint(x: px, y: py)
                }
            } else if tokens.count >= 3, let px = Double(tokens[1]), let py = Double(tokens[2]) {
                point = CGPoint(x: px, y: py)
            }
            return .action(.scroll(deltaY: dy, deltaX: dx, at: point))

        case "type":
            let text = unquoteOrTrim(rest)
            return .action(.text(text))

        case "type_into":
            return parseTypeInto(rest: rest, originalLine: trimmed)

        case "menu":
            let pathStr = unquoteOrTrim(rest).trimmingCharacters(in: .whitespacesAndNewlines)
            let parts = splitMenuPath(pathStr)
            guard !parts.isEmpty else { return .plainText(trimmed) }
            return .action(.invokeMenu(path: parts))

        case "press":
            let key = unquoteOrTrim(rest).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { return .plainText(trimmed) }
            return .action(.press(key: key))

        case "hotkey":
            let keys = parseHotkeyKeys(rest)
            guard !keys.isEmpty else { return .plainText(trimmed) }
            return .action(.hotkey(keys: keys))

        case "focus":
            let app = unquoteOrTrim(rest)
            guard !app.isEmpty else { return .plainText(trimmed) }
            return .action(.focusApp(name: app))

        case "relaunch":
            let app = unquoteOrTrim(rest)
            guard !app.isEmpty else { return .plainText(trimmed) }
            return .action(.manageApp(name: app, operation: .relaunch))

        case "quit":
            let app = unquoteOrTrim(rest)
            guard !app.isEmpty else { return .plainText(trimmed) }
            return .action(.manageApp(name: app, operation: .quit))

        case "open":
            let tokens = tokenize(rest)
            guard let url = tokens.first, !url.isEmpty else { return .plainText(trimmed) }
            let app = tokens.count >= 2 ? tokens[1] : nil
            return .action(.openURL(url: url, app: app))

        case "tile":
            let layout = unquoteOrTrim(rest).lowercased()
            guard !layout.isEmpty, let op = WindowTileOperation(rawValue: layout) else {
                return .plainText(trimmed)
            }
            return .action(.manageWindow(op))

        case "clip":
            let tokens = tokenize(rest)
            guard let sub = tokens.first?.lowercased() else { return .plainText(trimmed) }
            if sub == "read" {
                return .action(.clipboard(.read))
            } else if sub == "write" {
                let text = tokens.count >= 2 ? tokens[1] : unquoteOrTrim(dropFirstToken(rest))
                return .action(.clipboard(.write(text: text)))
            }
            return .plainText(trimmed)

        case "list_windows":
            return .action(.listWindows)

        case "select_window":
            let tokens = tokenize(rest)
            guard let first = tokens.first, let wid = UInt32(first) else {
                return .plainText(trimmed)
            }
            return .action(.selectWindow(windowID: wid))

        case "scope":
            let sub = unquoteOrTrim(rest).lowercased()
            if sub == "desktop" {
                return .action(.captureScope(desktop: true))
            } else if sub == "window" {
                return .action(.captureScope(desktop: false))
            }
            return .plainText(trimmed)

        case "list_menus":
            return .action(.listMenus)

        case "set_value":
            return parseSetValue(rest: rest, originalLine: trimmed)

        case "window_frame":
            let tokens = tokenize(rest)
            guard tokens.count >= 4,
                  let x = Double(tokens[0]),
                  let y = Double(tokens[1]),
                  let w = Double(tokens[2]),
                  let h = Double(tokens[3]) else {
                return .plainText(trimmed)
            }
            return .action(.setWindowFrame(x: x, y: y, width: w, height: h))

        case "wait":
            let tokens = tokenize(rest)
            guard let first = tokens.first, let ms = Int(first) else { return .plainText(trimmed) }
            return .action(.sleep(milliseconds: ms))

        case "annotate":
            let tokens = tokenize(rest)
            guard let kindRaw = tokens.first?.lowercased() else { return .plainText(trimmed) }
            let kind = DesktopDrawing.Kind(rawValue: kindRaw) ?? .box
            let id = "ann_\(UUID().uuidString.prefix(6))"
            let x1 = tokens.count > 1 ? Double(tokens[1]) : nil
            let y1 = tokens.count > 2 ? Double(tokens[2]) : nil
            let x2 = tokens.count > 3 ? Double(tokens[3]) : nil
            let y2 = tokens.count > 4 ? Double(tokens[4]) : nil
            let label = tokens.count > 5 ? tokens[5...].joined(separator: " ") : nil
            var points: [CGPoint] = []
            if let x1, let y1 {
                points.append(CGPoint(x: x1, y: y1))
                if let x2, let y2 {
                    points.append(CGPoint(x: x2, y: y2))
                }
            }
            let drawing = DesktopDrawing(
                id: id,
                kind: kind,
                points: points,
                text: label
            )
            return .action(.draw(drawing))

        case "clear_annotations":
            let id = unquoteOrTrim(rest)
            return .action(.clearAnnotations(id: id.isEmpty ? nil : id))

        default:
            return .plainText(trimmed)
        }
    }

    private static func parseClick(rest: String, forcedClickCount: ClickCountKind?, forcedButton: MouseButtonKind?) -> ParsedFastLine {
        let tokens = tokenize(rest)
        guard let first = tokens.first else { return .plainText("click \(rest)") }

        var elementId: Int? = nil
        var point: CGPoint? = nil
        var label: String? = nil
        var zoomMode = false
        var idx = 0

        if first.lowercased() == "zoom", tokens.count >= 3,
           let px = Double(tokens[1]), let py = Double(tokens[2]) {
            zoomMode = true
            point = CGPoint(x: px, y: py)
            idx = 3
        } else if first.hasPrefix("#"), let parsedID = Int(first.dropFirst()) {
            elementId = parsedID
            idx = 1
        } else if let px = Double(first), tokens.count >= 2, let py = Double(tokens[1]) {
            point = CGPoint(x: px, y: py)
            idx = 2
        } else if !first.isEmpty {
            // Pure label click: `click "新聊天"`
            label = first
            idx = 1
        } else {
            return .plainText("click \(rest)")
        }

        var button: MouseButtonKind = forcedButton ?? .left
        var count: ClickCountKind = forcedClickCount ?? .single

        while idx < tokens.count {
            let raw = tokens[idx]
            let t = raw.lowercased()
            switch t {
            case "zoom": zoomMode = true
            case "left": button = .left
            case "right": button = .right; if forcedClickCount == nil { count = .single }
            case "middle": button = .middle
            case "x1", "single": count = .single
            case "x2", "double": count = .double
            case "x3", "triple": count = .triple
            default:
                // Optional visible target label after coordinates: `click 25 125 "新聊天"`
                if label == nil && !raw.isEmpty {
                    label = raw
                }
            }
            idx += 1
        }

        if let elementId {
            return .action(.clickElement(id: elementId, button: button, count: count))
        }
        if zoomMode, let point {
            return .action(.clickZoom(button: button, count: count, point: point))
        }
        if let label, !label.isEmpty {
            return .action(.clickLabel(text: label, nearPoint: point, button: button, count: count))
        }
        return .action(.click(button: button, count: count, point: point))
    }

    private static func parseSetValue(rest: String, originalLine: String) -> ParsedFastLine {
        let tokens = tokenize(rest)
        guard tokens.count >= 2 else { return .plainText(originalLine) }
        let rawID = tokens[0].hasPrefix("#") ? String(tokens[0].dropFirst()) : tokens[0]
        guard let elementID = Int(rawID) else { return .plainText(originalLine) }
        let value = tokens[1...].joined(separator: " ")
        return .action(.setValue(elementID: elementID, value: value))
    }

    private static func parseTypeInto(rest: String, originalLine: String) -> ParsedFastLine {
        let tokens = tokenize(rest)
        guard !tokens.isEmpty else { return .plainText(originalLine) }

        var point: CGPoint? = nil
        var idx = 0
        if tokens.count >= 4, let x = Double(tokens[0]), let y = Double(tokens[1]) {
            point = CGPoint(x: x, y: y)
            idx = 2
        }

        guard idx < tokens.count else { return .plainText(originalLine) }
        let label: String
        let text: String
        if tokens.count - idx >= 2 {
            label = tokens[idx]
            text = tokens[idx + 1]
            idx += 2
        } else {
            label = ""
            text = tokens[idx]
            idx += 1
        }

        var submit = false
        while idx < tokens.count {
            let flag = tokens[idx].lowercased()
            if flag == "submit" || flag == "enter" || flag == "return" {
                submit = true
            }
            idx += 1
        }

        return .action(.typeInto(targetText: label, nearPoint: point, text: text, submit: submit))
    }

    private static func splitMenuPath(_ raw: String) -> [String] {
        guard !raw.isEmpty else { return [] }
        var parts: [String] = []
        var current = ""
        var i = raw.startIndex
        while i < raw.endIndex {
            if raw[i...].hasPrefix("->") {
                let part = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !part.isEmpty { parts.append(part) }
                current = ""
                i = raw.index(i, offsetBy: 2)
                continue
            }
            if raw[i] == ">" || raw[i] == "/" {
                let part = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !part.isEmpty { parts.append(part) }
                current = ""
                i = raw.index(after: i)
                continue
            }
            current.append(raw[i])
            i = raw.index(after: i)
        }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { parts.append(tail) }
        return parts
    }

    private static func parseHotkeyKeys(_ rest: String) -> [String] {
        let cleaned = unquoteOrTrim(rest).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return [] }
        let parts = cleaned.split { ch in ch == "+" || ch == "," || ch.isWhitespace }
        return parts.map { String($0).trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty }
    }

    private static func splitVerb(from line: String) -> (String, String) {
        if let spaceIdx = line.firstIndex(where: { $0.isWhitespace }) {
            let verb = String(line[..<spaceIdx])
            let rest = String(line[spaceIdx...]).trimmingCharacters(in: .whitespaces)
            return (verb, rest)
        }
        return (line, "")
    }

    private static func dropFirstToken(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard let idx = t.firstIndex(where: { $0.isWhitespace }) else { return "" }
        return String(t[idx...]).trimmingCharacters(in: .whitespaces)
    }

    private static func unquoteOrTrim(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.count >= 2, t.first == "\"", t.last == "\"" {
            return unescape(String(t.dropFirst().dropLast()))
        }
        return unescape(t)
    }

    private static func unescape(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        var it = s.makeIterator()
        while let ch = it.next() {
            if ch == "\\", let next = it.next() {
                switch next {
                case "\"": out.append("\"")
                case "\\": out.append("\\")
                case "n": out.append("\n")
                case "t": out.append("\t")
                case "r": out.append("\r")
                default:
                    out.append("\\")
                    out.append(next)
                }
            } else {
                out.append(ch)
            }
        }
        return out
    }

    private static func parseCoordinateNumbers(_ rest: String) -> [Double] {
        let tokens = tokenize(rest)
        var nums: [Double] = []
        nums.reserveCapacity(tokens.count)
        for token in tokens {
            let cleaned = token.trimmingCharacters(in: CharacterSet(charactersIn: "(),[]"))
            guard !cleaned.isEmpty else { continue }
            let parts = cleaned.split(separator: ",", omittingEmptySubsequences: false)
            for part in parts {
                let piece = part.trimmingCharacters(in: CharacterSet(charactersIn: "(),[] "))
                guard let val = Double(piece), val.isFinite else {
                    return []
                }
                nums.append(val)
            }
        }
        return nums
    }

    private static func tokenize(_ s: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var inQuotes = false
        var escaping = false

        for ch in s {
            if escaping {
                switch ch {
                case "\"": current.append("\"")
                case "\\": current.append("\\")
                case "n": current.append("\n")
                case "t": current.append("\t")
                case "r": current.append("\r")
                default:
                    current.append("\\")
                    current.append(ch)
                }
                escaping = false
                continue
            }
            if ch == "\\" && inQuotes {
                escaping = true
                continue
            }
            if ch == "\"" {
                inQuotes.toggle()
                continue
            }
            if ch.isWhitespace && !inQuotes {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
                continue
            }
            current.append(ch)
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }
}
