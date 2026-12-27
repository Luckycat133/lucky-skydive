import AppKit
import CoreGraphics
import Foundation
import SkydiveSupport

public enum DesktopCommandParser {
    public static func parseLines(_ text: String, pictureSize: CGSize? = nil) -> [DesktopAction] {
        var actions: [DesktopAction] = []
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("//") || line.hasPrefix("```") {
                continue
            }
            if let action = parseSingleLine(line, pictureSize: pictureSize) {
                actions.append(action)
            }
        }
        return actions
    }

    public static func parseSingleLine(_ line: String, pictureSize: CGSize? = nil) -> DesktopAction? {
        // Support compact forms like `move420,300` or `scroll-120` as well as space-separated tokens
        let normalized = normalizeCompactCommand(line)
        let parts = normalized.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard let head = parts.first else { return nil }
        let cmd = head.lowercased()
        let rest = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespaces) : ""

        switch cmd {
        case "move":
            let tokens = rest.split(separator: " ")
            guard let first = tokens.first, let pt = parsePoint(String(first)) else { return nil }
            let speed = tokens.count > 1 ? Double(tokens[1]) : nil
            return .move(point: pt, speed: speed)

        case "click", "doubleclick", "tripleclick", "rightclick":
            var button: MouseButtonKind = cmd == "rightclick" ? .right : .left
            var count: ClickCountKind = cmd == "doubleclick" ? .double : (cmd == "tripleclick" ? .triple : .single)
            var pt: CGPoint?
            for tok in rest.split(separator: " ").map(String.init) {
                switch tok.lowercased() {
                case "left": button = .left
                case "right": button = .right
                case "middle": button = .middle
                case "double": count = .double
                case "triple": count = .triple
                default:
                    if let parsed = parsePoint(tok) { pt = parsed }
                }
            }
            return .click(button: button, count: count, point: pt)

        case "drag":
            let tokens = rest.split(separator: " ").map(String.init)
            let pts = tokens.compactMap { parsePoint($0) }
            guard pts.count >= 2 else { return nil }
            let mid = pts.count > 2 ? Array(pts[1..<(pts.count - 1)]) : []
            return .drag(from: pts[0], to: pts[pts.count - 1], waypoints: mid, button: .left, speed: nil)

        case "scroll":
            let tokens = rest.split(separator: " ").map(String.init)
            guard let first = tokens.first else { return nil }
            let coords = first.split(separator: ",")
            guard let dy = Int32(coords[0]) else { return nil }
            let dx = coords.count > 1 ? (Int32(coords[1]) ?? 0) : 0
            let at = tokens.count > 1 ? parsePoint(tokens[1]) : nil
            return .scroll(deltaY: dy, deltaX: dx, at: at)

        case "press":
            guard !rest.isEmpty else { return nil }
            if rest.contains("+") {
                return .hotkey(keys: rest.split(separator: "+").map { String($0).trimmingCharacters(in: .whitespaces) })
            }
            return .press(key: rest)

        case "hold":
            let lower = rest.lowercased()
            if lower == "left" || lower == "mouse" { return .holdMouse(button: .left) }
            if lower == "right" { return .holdMouse(button: .right) }
            if lower == "middle" { return .holdMouse(button: .middle) }
            guard !rest.isEmpty else { return nil }
            return .holdKey(key: rest)

        case "hotkey":
            let keys = rest
                .replacingOccurrences(of: " ", with: "+")
                .split(separator: "+")
                .map { String($0).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard !keys.isEmpty else { return nil }
            return .hotkey(keys: keys)

        case "symbolichotkey", "symbolic_hotkey":
            guard let sym = SymbolicHotKey(rawValue: rest.lowercased()) else { return nil }
            return .symbolicHotKey(sym)

        case "text", "type":
            return .text(rest)

        case "sleep", "wait":
            let ms = Int(rest) ?? 250
            return .sleep(milliseconds: max(10, min(ms, 30_000)))

        case "confirm":
            if rest.lowercased() == "cancel" {
                return .cancelConfirmation
            }
            let tokens = rest.split(separator: " ", maxSplits: 2).map(String.init)
            guard tokens.count >= 2, let ms = Int(tokens[0]), let pt = parsePoint(tokens[1]) else { return nil }
            let desc = tokens.count > 2 ? tokens[2] : nil
            return .confirm(milliseconds: max(300, min(ms, 15_000)), point: pt, description: desc)

        case "release":
            return .release

        case "clear", "clearannotations", "clear_annotations":
            return .clearAnnotations(id: rest.isEmpty ? nil : rest)

        case "display", "switchdisplay", "switch_display":
            guard !rest.isEmpty else { return nil }
            return .switchDisplay(identifier: rest)

        case "focus_app", "focusapp", "activate_app", "open_app", "switch_app":
            guard !rest.isEmpty else { return nil }
            return .focusApp(name: rest)

        case "inspect_region", "inspectregion", "zoom_region", "crop_region":
            let nums = rest
                .replacingOccurrences(of: ",", with: " ")
                .split(whereSeparator: { $0.isWhitespace })
                .compactMap { Double($0) }
            guard nums.count >= 4 else { return nil }
            return Self.makeInspectRegion(x: nums[0], y: nums[1], width: nums[2], height: nums[3])

        case "stop", "done":
            return .stop(summary: rest.isEmpty ? nil : rest)

        case "box", "rect", "fill", "platter":
            return parseRectDrawing(kind: DesktopDrawing.Kind(rawValue: cmd) ?? .rect, args: rest, pictureSize: pictureSize)

        case "circle":
            return parseCircleDrawing(args: rest, pictureSize: pictureSize)

        case "line", "polyline":
            return parsePolylineDrawing(kind: cmd == "line" ? .line : .polyline, args: rest, pictureSize: pictureSize)

        case "label":
            return parseLabelDrawing(args: rest, pictureSize: pictureSize)

        default:
            return nil
        }
    }

    public static func parseToolCall(name: String, arguments: [String: Any], pictureSize: CGSize? = nil) -> DesktopAction? {
        switch name {
        case "move_mouse", "move":
            guard let x = doubleVal(arguments["x"]), let y = doubleVal(arguments["y"]) else { return nil }
            return .move(point: CGPoint(x: x, y: y), speed: doubleVal(arguments["speed"]))

        case "click_mouse", "click", "click_element":
            let btn = MouseButtonKind(rawValue: (arguments["button"] as? String)?.lowercased() ?? "left") ?? .left
            let cnt = ClickCountKind(rawValue: (arguments["click_type"] as? String)?.lowercased() ?? "single") ?? .single
            if let eid = doubleVal(arguments["element_id"] ?? arguments["ax_id"] ?? (name == "click_element" ? arguments["id"] : nil)) {
                let intID = Int(eid.rounded())
                if intID > 0 {
                    return .clickElement(id: intID, button: btn, count: cnt)
                }
            }
            let hasX = arguments["x"] != nil && !(arguments["x"] is NSNull)
            let hasY = arguments["y"] != nil && !(arguments["y"] is NSNull)
            let pt: CGPoint?
            if hasX || hasY {
                guard let x = doubleVal(arguments["x"]), let y = doubleVal(arguments["y"]) else { return nil }
                pt = CGPoint(x: x, y: y)
            } else {
                pt = nil
            }
            if let rawLabel = (arguments["target_text"] as? String) ?? (arguments["label"] as? String) {
                let trimmed = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    return .clickLabel(text: trimmed, nearPoint: pt, button: btn, count: cnt)
                }
            }
            return .click(button: btn, count: cnt, point: pt)

        case "drag_mouse", "drag", "stroke":
            let btn = MouseButtonKind(rawValue: (arguments["button"] as? String)?.lowercased() ?? "left") ?? .left
            let speed = doubleVal(arguments["speed"])
            var parsedWaypoints: [CGPoint] = []
            if let rawPts = (arguments["waypoints"] as? [Any]) ?? (arguments["points"] as? [Any]) {
                for item in rawPts {
                    if let pair = item as? [Any], pair.count >= 2,
                       let px = doubleVal(pair[0]), let py = doubleVal(pair[1]) {
                        parsedWaypoints.append(CGPoint(x: px, y: py))
                    } else if let obj = item as? [String: Any],
                              let px = doubleVal(obj["x"]), let py = doubleVal(obj["y"]) {
                        parsedWaypoints.append(CGPoint(x: px, y: py))
                    }
                }
            }
            if let x1 = doubleVal(arguments["from_x"] ?? arguments["start_x"]),
               let y1 = doubleVal(arguments["from_y"] ?? arguments["start_y"]),
               let x2 = doubleVal(arguments["to_x"] ?? arguments["end_x"]),
               let y2 = doubleVal(arguments["to_y"] ?? arguments["end_y"]) {
                return .drag(
                    from: CGPoint(x: x1, y: y1),
                    to: CGPoint(x: x2, y: y2),
                    waypoints: parsedWaypoints,
                    button: btn,
                    speed: speed
                )
            }
            if parsedWaypoints.count >= 2, let first = parsedWaypoints.first, let last = parsedWaypoints.last {
                let mids = parsedWaypoints.count > 2 ? Array(parsedWaypoints[1..<(parsedWaypoints.count - 1)]) : []
                return .drag(from: first, to: last, waypoints: mids, button: btn, speed: speed)
            }
            return nil

        case "scroll_screen", "scroll":
            let dy = Int32(doubleVal(arguments["dy"] ?? arguments["delta_y"]) ?? 0)
            let dx = Int32(doubleVal(arguments["dx"] ?? arguments["delta_x"]) ?? 0)
            let at: CGPoint?
            if let x = doubleVal(arguments["x"]), let y = doubleVal(arguments["y"]) {
                at = CGPoint(x: x, y: y)
            } else {
                at = nil
            }
            return .scroll(deltaY: dy, deltaX: dx, at: at)

        case "type_text", "text":
            guard let s = arguments["text"] as? String else { return nil }
            return .text(s)

        case "press_key", "press":
            guard let key = arguments["key"] as? String else { return nil }
            if key.contains("+") {
                return .hotkey(keys: key.split(separator: "+").map(String.init))
            }
            return .press(key: key)

        case "hotkey":
            if let arr = arguments["keys"] as? [String], !arr.isEmpty {
                return .hotkey(keys: arr)
            }
            if let str = arguments["keys"] as? String {
                return .hotkey(keys: str.split(separator: "+").map(String.init))
            }
            return nil

        case "wait", "sleep":
            let ms = Int(doubleVal(arguments["milliseconds"] ?? arguments["ms"]) ?? 500)
            return .sleep(milliseconds: max(10, min(ms, 30_000)))

        case "release_inputs", "release":
            return .release

        case "annotate_screen", "draw":
            let kindStr = (arguments["kind"] as? String)?.lowercased() ?? "box"
            let kind = DesktopDrawing.Kind(rawValue: kindStr) ?? .box
            var points: [CGPoint] = []
            if let pts = arguments["points"] as? [[String: Any]] {
                for p in pts {
                    if let x = doubleVal(p["x"]), let y = doubleVal(p["y"]) {
                        points.append(CGPoint(x: x, y: y))
                    }
                }
            } else if let x1 = doubleVal(arguments["x1"] ?? arguments["x"]),
                      let y1 = doubleVal(arguments["y1"] ?? arguments["y"]) {
                points.append(CGPoint(x: x1, y: y1))
                if let x2 = doubleVal(arguments["x2"]), let y2 = doubleVal(arguments["y2"]) {
                    points.append(CGPoint(x: x2, y: y2))
                }
            }
            let drawing = DesktopDrawing(
                id: (arguments["id"] as? String) ?? UUID().uuidString,
                kind: kind,
                points: points,
                color: arguments["color"] as? String,
                fillColor: arguments["fill"] as? String,
                strokeColor: arguments["stroke"] as? String,
                width: doubleVal(arguments["width"]),
                radius: doubleVal(arguments["radius"]),
                text: arguments["text"] as? String,
                fontSize: doubleVal(arguments["font_size"]),
                textStyle: (arguments["text_style"] as? String).flatMap(DesktopDrawingTextStyle.init(rawValue:)),
                emphasized: (arguments["emphasized"] as? Bool) ?? false,
                pictureSize: pictureSize
            )
            return .draw(drawing)

        case "clear_annotations":
            return .clearAnnotations(id: arguments["id"] as? String)

        case "ink_stroke":
            let tool = (arguments["tool"] as? String).flatMap(InkTool.init(rawValue:)) ?? .pen
            var points: [CGPoint] = []
            if let pts = arguments["points"] as? [[String: Any]] {
                for p in pts {
                    if let x = doubleVal(p["x"]), let y = doubleVal(p["y"]) {
                        points.append(CGPoint(x: x, y: y))
                    }
                }
            }
            let selOp = (arguments["selection_op"] as? String).flatMap(InkSelectionOperation.init(rawValue:))
            var pasteOff: CGPoint?
            if let px = doubleVal(arguments["paste_x"]), let py = doubleVal(arguments["paste_y"]) {
                pasteOff = CGPoint(x: px, y: py)
            }
            return .ink(InkStrokeCommand(
                tool: tool,
                phase: .single,
                points: points,
                color: arguments["color"] as? String,
                size: doubleVal(arguments["size"]),
                speed: doubleVal(arguments["speed"]),
                text: arguments["text"] as? String,
                instant: (arguments["instant"] as? Bool) ?? false,
                selectionOperation: selOp,
                pasteOffset: pasteOff
            ))

        case "switch_display":
            guard let id = (arguments["display"] as? String) ?? (arguments["uuid"] as? String), !id.isEmpty else {
                return nil
            }
            return .switchDisplay(identifier: id)

        case "focus_app", "activate_app", "open_app", "switch_app", "relaunch_app", "quit_app":
            let appName = (arguments["app"] as? String)
                ?? (arguments["name"] as? String)
                ?? (arguments["app_name"] as? String)
                ?? (arguments["application"] as? String)
                ?? (arguments["bundle_id"] as? String)
                ?? ""
            let trimmed = appName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let rawOp = (arguments["action"] as? String)?.lowercased()
            if name == "relaunch_app" || rawOp == "relaunch" || rawOp == "restart" {
                return .manageApp(name: trimmed, operation: .relaunch)
            }
            if name == "quit_app" || rawOp == "quit" || rawOp == "close" {
                return .manageApp(name: trimmed, operation: .quit)
            }
            return .focusApp(name: trimmed)

        case "open_url":
            guard let rawURL = (arguments["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawURL.isEmpty else {
                return nil
            }
            let app = (arguments["app"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return .openURL(url: rawURL, app: (app?.isEmpty == false) ? app : nil)

        case "clipboard":
            let op = (arguments["operation"] as? String)?.lowercased() ?? "read"
            if op == "write" || op == "set" || op == "copy" {
                guard let text = arguments["text"] as? String else { return nil }
                return .clipboard(.write(text: text))
            }
            return .clipboard(.read)

        case "manage_window", "tile_window":
            let rawAction = ((arguments["action"] as? String) ?? (arguments["layout"] as? String) ?? "").lowercased()
            let op: WindowTileOperation?
            switch rawAction {
            case "left_half", "left": op = .leftHalf
            case "right_half", "right": op = .rightHalf
            case "maximize", "full", "fill": op = .maximize
            case "center": op = .center
            case "minimize": op = .minimize
            default: op = nil
            }
            guard let op else { return nil }
            return .manageWindow(op)

        case "inspect_region", "zoom_region", "crop_region":
            guard let x = doubleVal(arguments["x"] ?? arguments["x1"]),
                  let y = doubleVal(arguments["y"] ?? arguments["y1"]) else {
                return nil
            }
            let width: Double
            let height: Double
            if let w = doubleVal(arguments["width"] ?? arguments["w"]),
               let h = doubleVal(arguments["height"] ?? arguments["h"]) {
                width = w
                height = h
            } else if let x2 = doubleVal(arguments["x2"]), let y2 = doubleVal(arguments["y2"]) {
                width = x2 - x
                height = y2 - y
            } else {
                return nil
            }
            return Self.makeInspectRegion(x: x, y: y, width: width, height: height)

        case "memory_note":
            let op = (arguments["operation"] as? String)?.lowercased() ?? "read"
            let path = (arguments["path"] as? String) ?? "memory.md"
            let content = (arguments["content"] as? String) ?? ""
            switch op {
            case "write": return .vfs(.write(path: path, content: content))
            case "append": return .vfs(.append(path: path, content: content))
            case "list": return .vfs(.list(directory: path))
            case "search": return .vfs(.search(query: content))
            case "learn_hotword":
                let term = (arguments["term"] as? String) ?? content
                guard !term.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                return .vfs(.learnHotword(term: term))
            case "learn_correction":
                let misheard = (arguments["misheard"] as? String) ?? path
                let replacement = (arguments["replacement"] as? String) ?? content
                guard !misheard.isEmpty, !replacement.isEmpty else { return nil }
                return .vfs(.learnCorrection(misheard: misheard, replacement: replacement))
            case "learn_alias":
                let phrase = (arguments["phrase"] as? String) ?? path
                let target = (arguments["target"] as? String) ?? content
                guard !phrase.isEmpty, !target.isEmpty else { return nil }
                return .vfs(.learnAlias(phrase: phrase, target: target))
            case "learn_workflow":
                let trigger = (arguments["trigger"] as? String) ?? path
                let appCtx = (arguments["app"] as? String) ?? ""
                let steps: [String]
                if let arr = arguments["steps"] as? [String], !arr.isEmpty {
                    steps = arr
                } else {
                    steps = content
                        .split(whereSeparator: { $0 == "\n" || $0 == "→" || $0 == ";" })
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                }
                guard !trigger.isEmpty, !steps.isEmpty else { return nil }
                return .vfs(.learnWorkflow(trigger: trigger, appContext: appCtx, steps: steps))
            default: return .vfs(.read(path: path))
            }

        case "finish_task", "stop":
            return .stop(summary: arguments["summary"] as? String)

        default:
            return nil
        }
    }
}
