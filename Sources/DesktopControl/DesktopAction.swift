import AppKit
import CoreGraphics
import Foundation
import SkydiveSupport

public enum MouseButtonKind: String, Codable, Sendable {
    case left
    case right
    case middle
}

public enum ClickCountKind: String, Codable, Sendable {
    case single
    case double
    case triple

    public var numericCount: Int64 {
        switch self {
        case .single: return 1
        case .double: return 2
        case .triple: return 3
        }
    }
}

public enum SymbolicHotKey: String, Codable, CaseIterable, Sendable {
    case focusMenuBar = "focus_menu_bar"
    case focusDock = "focus_dock"
    case focusNextWindow = "focus_next_window"
    case focusFloatingWindow = "focus_floating_window"
    case focusApplicationWindow = "focus_application_window"
    case screenshot = "screenshot"
    case screenshotToClipboard = "screenshot_to_clipboard"
    case screenshotRegion = "screenshot_region"
    case screenshotRegionToClipboard = "screenshot_region_to_clipboard"
    case missionControl = "mission_control"
    case applicationWindows = "application_windows"
    case showDesktop = "show_desktop"
    case spotlight = "spotlight_window"
    case toggleDockAutohide = "toggle_dock_autohide"
    case characterViewer = "character_viewer"
    case toggleVoiceOver = "toggle_voice_over"
}

public enum DesktopDrawingTextStyle: String, Codable, CaseIterable, Sendable {
    case largeTitle
    case title1
    case title2
    case title3
    case headline
    case body
    case callout
    case subheadline
    case footnote
    case caption1
    case caption2

    public var fontSize: CGFloat {
        switch self {
        case .largeTitle: return 26
        case .title1: return 22
        case .title2: return 18
        case .title3: return 16
        case .headline: return 14
        case .body: return 13.5
        case .callout: return 13
        case .subheadline: return 12
        case .footnote: return 11
        case .caption1: return 10.5
        case .caption2: return 10
        }
    }

    public var fontWeight: NSFont.Weight {
        switch self {
        case .largeTitle, .title1, .title2, .title3, .headline: return .semibold
        default: return .regular
        }
    }
}

public struct DesktopDrawing: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case box
        case fill
        case rect
        case line
        case circle
        case arc
        case polyline
        case label
        case platter
    }

    public var id: String
    public var kind: Kind
    public var points: [CGPoint]
    public var color: String?
    public var fillColor: String?
    public var strokeColor: String?
    public var width: Double?
    public var radius: Double?
    public var startAngle: Double?
    public var sweep: Double?
    public var text: String?
    public var fontSize: Double?
    public var fontName: String?
    public var textStyle: DesktopDrawingTextStyle?
    public var emphasized: Bool
    public var pictureSize: CGSize?

    public init(
        id: String = UUID().uuidString,
        kind: Kind,
        points: [CGPoint] = [],
        color: String? = nil,
        fillColor: String? = nil,
        strokeColor: String? = nil,
        width: Double? = nil,
        radius: Double? = nil,
        startAngle: Double? = nil,
        sweep: Double? = nil,
        text: String? = nil,
        fontSize: Double? = nil,
        fontName: String? = nil,
        textStyle: DesktopDrawingTextStyle? = nil,
        emphasized: Bool = false,
        pictureSize: CGSize? = nil
    ) {
        self.id = id
        self.kind = kind
        self.points = points
        self.color = color
        self.fillColor = fillColor
        self.strokeColor = strokeColor
        self.width = width
        self.radius = radius
        self.startAngle = startAngle
        self.sweep = sweep
        self.text = text
        self.fontSize = fontSize
        self.fontName = fontName
        self.textStyle = textStyle
        self.emphasized = emphasized
        self.pictureSize = pictureSize
    }
}

public enum InkTool: String, Codable, CaseIterable, Sendable {
    case pen, pen2, pen3, pen4, pen5, pen6, pen7
    case eraser
    case selection
    case bg
    case text1
}

public enum InkSelectionOperation: String, Codable, Sendable {
    case copy
    case cut
    case paste
}

public struct InkStrokeCommand: Codable, Equatable, Sendable {
    public enum Phase: String, Codable, Sendable {
        case single, hold, lift, move, lower
    }

    public var id: String
    public var tool: InkTool
    public var phase: Phase
    public var points: [CGPoint]
    public var color: String?
    public var size: Double?
    public var speed: Double?
    public var text: String?
    public var instant: Bool
    public var selectionOperation: InkSelectionOperation?
    public var pasteOffset: CGPoint?

    public init(
        id: String = UUID().uuidString,
        tool: InkTool = .pen,
        phase: Phase = .single,
        points: [CGPoint] = [],
        color: String? = nil,
        size: Double? = nil,
        speed: Double? = nil,
        text: String? = nil,
        instant: Bool = false,
        selectionOperation: InkSelectionOperation? = nil,
        pasteOffset: CGPoint? = nil
    ) {
        self.id = id
        self.tool = tool
        self.phase = phase
        self.points = points
        self.color = color
        self.size = size
        self.speed = speed
        self.text = text
        self.instant = instant
        self.selectionOperation = selectionOperation
        self.pasteOffset = pasteOffset
    }
}

public enum VFSCommandKind: Codable, Hashable, Sendable {
    case list(directory: String)
    case read(path: String)
    case write(path: String, content: String)
    case append(path: String, content: String)
    case search(query: String)
    case learnHotword(term: String)
    case learnCorrection(misheard: String, replacement: String)
    case learnAlias(phrase: String, target: String)
    case learnWorkflow(trigger: String, appContext: String, steps: [String])
}

public enum TaskCommandKind: Codable, Hashable, Sendable {
    case title(String)
    case activate(Int)
    case queue(title: String, request: String)
    case stop(reason: String, isSuccess: Bool)
}

public enum AppLifecycleOperation: String, Codable, Hashable, Sendable {
    case focus
    case relaunch
    case quit
}

public enum ClipboardOperation: Equatable, Hashable, Sendable {
    case read
    case write(text: String)
}

public enum WindowTileOperation: String, Codable, Hashable, Sendable {
    case leftHalf = "left_half"
    case rightHalf = "right_half"
    case maximize
    case center
    case minimize
}

public enum DesktopAction: Equatable, Sendable {
    case move(point: CGPoint, speed: Double?)
    case click(button: MouseButtonKind, count: ClickCountKind, point: CGPoint?)
    case clickElement(id: Int, button: MouseButtonKind, count: ClickCountKind)
    case clickLabel(text: String, nearPoint: CGPoint?, button: MouseButtonKind, count: ClickCountKind)
    case drag(from: CGPoint, to: CGPoint, waypoints: [CGPoint], button: MouseButtonKind, speed: Double?)
    case scroll(deltaY: Int32, deltaX: Int32, at: CGPoint?)
    case press(key: String)
    case holdKey(key: String)
    case holdMouse(button: MouseButtonKind)
    case hotkey(keys: [String])
    case symbolicHotKey(SymbolicHotKey)
    case text(String)
    case typeInto(targetText: String, nearPoint: CGPoint?, text: String, submit: Bool)
    case invokeMenu(path: [String])
    case sleep(milliseconds: Int)
    case confirm(milliseconds: Int, point: CGPoint, description: String?)
    case cancelConfirmation
    case release
    case draw(DesktopDrawing)
    case ink(InkStrokeCommand)
    case clearAnnotations(id: String?)
    case switchDisplay(identifier: String)
    case focusApp(name: String)
    case manageApp(name: String, operation: AppLifecycleOperation)
    case openURL(url: String, app: String?)
    case clipboard(ClipboardOperation)
    case manageWindow(WindowTileOperation)
    case inspectRegion(x: Double, y: Double, width: Double, height: Double)
    case listWindows
    case selectWindow(windowID: UInt32)
    case captureScope(desktop: Bool)
    case listMenus
    case setValue(elementID: Int, value: String)
    case setWindowFrame(x: Double, y: Double, width: Double, height: Double)
    case clickZoom(button: MouseButtonKind, count: ClickCountKind, point: CGPoint)
    case task(TaskCommandKind)
    case vfs(VFSCommandKind)
    case stop(summary: String?)

    public var humanSummary: String {
        switch self {
        case .move(let pt, _): return "move(\(Int(pt.x)), \(Int(pt.y)))"
        case .click(let btn, let cnt, let pt):
            let pos = pt.map { "(\(Int($0.x)), \(Int($0.y)))" } ?? "here"
            return "\(cnt == .single ? "" : "\(cnt.rawValue) ")\(btn.rawValue) click \(pos)"
        case .clickElement(let id, let btn, let cnt):
            return "\(cnt == .single ? "" : "\(cnt.rawValue) ")\(btn.rawValue) click element [\(id)]"
        case .clickLabel(let text, let pt, let btn, let cnt):
            let loc = pt.map { " near (\(Int($0.x)), \(Int($0.y)))" } ?? ""
            return "\(cnt == .single ? "" : "\(cnt.rawValue) ")\(btn.rawValue) click \"\(text)\"\(loc)"
        case .drag(let from, let to, _, _, _):
            return "drag (\(Int(from.x)),\(Int(from.y))) → (\(Int(to.x)),\(Int(to.y)))"
        case .scroll(let dy, let dx, _):
            return "scroll(dy:\(dy), dx:\(dx))"
        case .press(let key): return "press(\(key))"
        case .holdKey(let key): return "hold(\(key))"
        case .holdMouse(let btn): return "holdMouse(\(btn.rawValue))"
        case .hotkey(let keys): return "hotkey(\(keys.joined(separator: "+")))"
        case .symbolicHotKey(let sym): return "symbolicHotKey(\(sym.rawValue))"
        case .text(let s): return "text(\"\(s.prefix(32))\")"
        case .typeInto(let target, let pt, let text, let submit):
            let loc = pt.map { " near (\(Int($0.x)), \(Int($0.y)))" } ?? ""
            let suffix = submit ? " + return" : ""
            return "typeInto(\"\(target.prefix(24))\"\(loc), \"\(text.prefix(24))\"\(suffix))"
        case .invokeMenu(let path):
            return "menu(\(path.joined(separator: " → ")))"
        case .sleep(let ms): return "sleep(\(ms)ms)"
        case .confirm(let ms, let pt, _): return "confirm(\(ms)ms @ \(Int(pt.x)),\(Int(pt.y)))"
        case .cancelConfirmation: return "confirm.cancel"
        case .release: return "release"
        case .draw(let d): return "draw.\(d.kind.rawValue)\(d.text.map { "(\"\($0.prefix(24))\")" } ?? "")"
        case .ink(let stroke): return "ink.\(stroke.tool.rawValue)[\(stroke.points.count)pts]"
        case .clearAnnotations(let id): return id.map { "clearAnnotation(\($0))" } ?? "clearAnnotations"
        case .switchDisplay(let id): return "switchDisplay(\(id))"
        case .focusApp(let name): return "focusApp(\"\(name)\")"
        case .manageApp(let name, let op): return "\(op.rawValue)App(\"\(name)\")"
        case .openURL(let url, let app):
            return app.map { "openURL(\"\(url.prefix(48))\" in \($0))" } ?? "openURL(\"\(url.prefix(48))\")"
        case .clipboard(let op):
            switch op {
            case .read: return "clipboard.read"
            case .write(let text): return "clipboard.write(\"\(text.prefix(28))\")"
            }
        case .manageWindow(let op): return "window.\(op.rawValue)"
        case .inspectRegion(let x, let y, let w, let h):
            return "inspectRegion(\(Int(x)),\(Int(y)),\(Int(w))x\(Int(h)))"
        case .listWindows: return "listWindows"
        case .selectWindow(let id): return "selectWindow(\(id))"
        case .captureScope(let desktop): return desktop ? "captureScope(desktop)" : "captureScope(window)"
        case .listMenus: return "listMenus"
        case .setValue(let id, let val): return "setValue[\(id)](\"\(val.prefix(24))\")"
        case .setWindowFrame(let x, let y, let w, let h):
            return "setWindowFrame(\(Int(x)),\(Int(y)),\(Int(w))x\(Int(h)))"
        case .clickZoom(let btn, let cnt, let pt):
            return "\(cnt == .single ? "" : "\(cnt.rawValue) ")\(btn.rawValue) clickZoom (\(Int(pt.x)), \(Int(pt.y)))"
        case .task(let t): return "task(\(t))"
        case .vfs(let v): return "vfs(\(v))"
        case .stop(let msg): return "stop\(msg.map { ": \($0)" } ?? "")"
        }
    }
}

/// Parses Skydive's native line-based command syntax as well as structured JSON tool payloads.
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

    private static func doubleVal(_ any: Any?) -> Double? {
        let value: Double?
        if let d = any as? Double { value = d }
        else if let i = any as? Int { value = Double(i) }
        else if let n = any as? NSNumber { value = n.doubleValue }
        else if let s = any as? String { value = Double(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        else { value = nil }
        guard let v = value, v.isFinite else { return nil }
        return v
    }

    private static func normalizeCompactCommand(_ line: String) -> String {
        for prefix in ["move", "scroll"] {
            if line.lowercased().hasPrefix(prefix), line.count > prefix.count {
                let nextIdx = line.index(line.startIndex, offsetBy: prefix.count)
                let ch = line[nextIdx]
                if ch.isNumber || ch == "-" {
                    return "\(prefix) \(line[nextIdx...])"
                }
            }
        }
        return line
    }

    private static func parsePoint(_ token: String) -> CGPoint? {
        let coords = token.split(separator: ",")
        guard coords.count == 2, let x = Double(coords[0]), let y = Double(coords[1]) else { return nil }
        return CGPoint(x: x, y: y)
    }

    private static func parseRectDrawing(kind: DesktopDrawing.Kind, args: String, pictureSize: CGSize?) -> DesktopAction? {
        let tokens = args.split(separator: " ").map(String.init)
        guard let first = tokens.first else { return nil }
        let nums = first.split(separator: ",").compactMap { Double($0) }
        guard nums.count == 4 else { return nil }
        var color: String?
        var fill: String?
        var stroke: String?
        var width: Double?
        var radius: Double?
        var id = UUID().uuidString

        var i = 1
        while i < tokens.count {
            let t = tokens[i].lowercased()
            if t == "tint" || t == "fill", i + 1 < tokens.count {
                fill = tokens[i + 1]; i += 2
            } else if t == "stroke", i + 1 < tokens.count {
                stroke = tokens[i + 1]; i += 2
            } else if t == "width", i + 1 < tokens.count {
                width = Double(tokens[i + 1]); i += 2
            } else if t == "radius", i + 1 < tokens.count {
                radius = Double(tokens[i + 1]); i += 2
            } else if t == "id", i + 1 < tokens.count {
                id = tokens[i + 1]; i += 2
            } else {
                color = tokens[i]; i += 1
            }
        }

        return .draw(DesktopDrawing(
            id: id,
            kind: kind,
            points: [CGPoint(x: nums[0], y: nums[1]), CGPoint(x: nums[2], y: nums[3])],
            color: color,
            fillColor: fill,
            strokeColor: stroke,
            width: width,
            radius: radius,
            pictureSize: pictureSize
        ))
    }

    private static func parseCircleDrawing(args: String, pictureSize: CGSize?) -> DesktopAction? {
        let tokens = args.split(separator: " ").map(String.init)
        guard let first = tokens.first else { return nil }
        let nums = first.split(separator: ",").compactMap { Double($0) }
        guard nums.count == 3 else { return nil }
        var color: String?
        var fill: String?
        var stroke: String?
        var width: Double?
        var id = UUID().uuidString

        var i = 1
        while i < tokens.count {
            let t = tokens[i].lowercased()
            if t == "fill", i + 1 < tokens.count { fill = tokens[i + 1]; i += 2 }
            else if t == "stroke", i + 1 < tokens.count { stroke = tokens[i + 1]; i += 2 }
            else if t == "width", i + 1 < tokens.count { width = Double(tokens[i + 1]); i += 2 }
            else if t == "id", i + 1 < tokens.count { id = tokens[i + 1]; i += 2 }
            else { color = tokens[i]; i += 1 }
        }

        return .draw(DesktopDrawing(
            id: id,
            kind: .circle,
            points: [CGPoint(x: nums[0], y: nums[1])],
            color: color,
            fillColor: fill,
            strokeColor: stroke,
            width: width,
            radius: nums[2],
            pictureSize: pictureSize
        ))
    }

    private static func parsePolylineDrawing(kind: DesktopDrawing.Kind, args: String, pictureSize: CGSize?) -> DesktopAction? {
        let tokens = args.split(separator: " ").map(String.init)
        var points: [CGPoint] = []
        var color: String?
        var stroke: String?
        var width: Double?
        var id = UUID().uuidString

        var i = 0
        while i < tokens.count {
            if let pt = parsePoint(tokens[i]) {
                points.append(pt); i += 1
            } else {
                let t = tokens[i].lowercased()
                if t == "stroke", i + 1 < tokens.count { stroke = tokens[i + 1]; i += 2 }
                else if t == "width", i + 1 < tokens.count { width = Double(tokens[i + 1]); i += 2 }
                else if t == "id", i + 1 < tokens.count { id = tokens[i + 1]; i += 2 }
                else { color = tokens[i]; i += 1 }
            }
        }
        guard points.count >= 2 else { return nil }
        return .draw(DesktopDrawing(
            id: id,
            kind: kind,
            points: points,
            color: color,
            strokeColor: stroke,
            width: width,
            pictureSize: pictureSize
        ))
    }

    private static func parseLabelDrawing(args: String, pictureSize: CGSize?) -> DesktopAction? {
        let colonSplit = args.split(separator: ":", maxSplits: 1)
        guard colonSplit.count == 2 else { return nil }
        let headerTokens = String(colonSplit[0]).split(separator: " ").map(String.init)
        let text = String(colonSplit[1]).trimmingCharacters(in: .whitespaces)
        guard let first = headerTokens.first, let pt = parsePoint(first), !text.isEmpty else { return nil }

        var color: String?
        var style: DesktopDrawingTextStyle?
        var size: Double?
        var emphasized = false
        var id = UUID().uuidString

        var i = 1
        while i < headerTokens.count {
            let t = headerTokens[i].lowercased()
            if t == "style", i + 1 < headerTokens.count {
                style = DesktopDrawingTextStyle(rawValue: headerTokens[i + 1]); i += 2
            } else if t == "size", i + 1 < headerTokens.count {
                size = Double(headerTokens[i + 1]); i += 2
            } else if t == "id", i + 1 < headerTokens.count {
                id = headerTokens[i + 1]; i += 2
            } else if t == "emphasized" {
                emphasized = true; i += 1
            } else {
                color = headerTokens[i]; i += 1
            }
        }

        return .draw(DesktopDrawing(
            id: id,
            kind: .label,
            points: [pt],
            color: color,
            text: text,
            fontSize: size,
            textStyle: style,
            emphasized: emphasized,
            pictureSize: pictureSize
        ))
    }

    private static func makeInspectRegion(x: Double, y: Double, width: Double, height: Double) -> DesktopAction? {
        guard x.isFinite, y.isFinite, width.isFinite, height.isFinite, width > 0, height > 0 else {
            return nil
        }
        let clampedX = max(0, x)
        let clampedY = max(0, y)
        let isUnitNormalized = clampedX <= 1.0 && clampedY <= 1.0 && width <= 1.0 && height <= 1.0
            && (clampedX < 1.0 || clampedY < 1.0 || width < 1.0 || height < 1.0)
        if isUnitNormalized {
            return .inspectRegion(x: clampedX, y: clampedY, width: width, height: height)
        }
        return .inspectRegion(x: clampedX, y: clampedY, width: max(16, width), height: max(16, height))
    }
}

public enum SkydiveColorParser {
    public static func parse(_ raw: String?, fallback: NSColor = NSColor(red: 53/255, green: 102/255, blue: 240/255, alpha: 1)) -> NSColor {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return fallback
        }
        if raw.hasPrefix("#") {
            let hex = String(raw.dropFirst())
            var val: UInt64 = 0
            if Scanner(string: hex).scanHexInt64(&val) {
                if hex.count == 6 {
                    let r = CGFloat((val >> 16) & 0xFF) / 255.0
                    let g = CGFloat((val >> 8) & 0xFF) / 255.0
                    let b = CGFloat(val & 0xFF) / 255.0
                    return NSColor(red: r, green: g, blue: b, alpha: 1.0)
                } else if hex.count == 8 {
                    let r = CGFloat((val >> 24) & 0xFF) / 255.0
                    let g = CGFloat((val >> 16) & 0xFF) / 255.0
                    let b = CGFloat((val >> 8) & 0xFF) / 255.0
                    let a = CGFloat(val & 0xFF) / 255.0
                    return NSColor(red: r, green: g, blue: b, alpha: a)
                }
            }
        }
        switch raw.lowercased() {
        case "red": return .systemRed
        case "blue": return NSColor(red: 53/255, green: 102/255, blue: 240/255, alpha: 1)
        case "green": return .systemGreen
        case "yellow": return .systemYellow
        case "orange": return .systemOrange
        case "purple": return .systemPurple
        case "pink": return .systemPink
        case "cyan", "teal": return .systemTeal
        case "white": return .white
        case "black": return .black
        case "gray", "grey": return .systemGray
        case "clear", "none": return .clear
        default: return fallback
        }
    }
}

/// Pure coordinate helper for mapping action points between a window-pinned capture image
/// and macOS global desktop points while respecting the pinned window's live screen bounds.
public struct WindowPinCoordinateMapper: Equatable, Sendable {
    public let windowID: CGWindowID
    public let windowTitle: String?
    public let windowBounds: CGRect
    public let pictureSize: CGSize

    public init(
        windowID: CGWindowID,
        windowTitle: String? = nil,
        windowBounds: CGRect,
        pictureSize: CGSize
    ) {
        self.windowID = windowID
        self.windowTitle = windowTitle
        self.windowBounds = windowBounds
        self.pictureSize = pictureSize
    }

    /// Maps a point in pinned-window picture coordinates into global macOS desktop coordinates,
    /// clamping to the pinned window bounds when `clampToWindow` is true.
    public func desktopPoint(fromPicturePoint point: CGPoint, clampToWindow: Bool = true) -> CGPoint {
        guard pictureSize.width > 0, pictureSize.height > 0 else {
            return windowBounds.origin
        }
        let rawX = windowBounds.minX + (point.x / pictureSize.width) * windowBounds.width
        let rawY = windowBounds.minY + (point.y / pictureSize.height) * windowBounds.height
        guard clampToWindow else {
            return CGPoint(x: rawX, y: rawY)
        }
        return CGPoint(
            x: min(max(rawX, windowBounds.minX), windowBounds.maxX),
            y: min(max(rawY, windowBounds.minY), windowBounds.maxY)
        )
    }

    /// Returns whether a global desktop point falls within the pinned window's live bounds.
    public func contains(desktopPoint point: CGPoint) -> Bool {
        windowBounds.contains(point)
    }
}
