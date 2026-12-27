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
