import CoreGraphics
import Foundation

extension DesktopCommandParser {
    static func doubleVal(_ any: Any?) -> Double? {
        let value: Double?
        if let d = any as? Double { value = d }
        else if let i = any as? Int { value = Double(i) }
        else if let n = any as? NSNumber { value = n.doubleValue }
        else if let s = any as? String { value = Double(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        else { value = nil }
        guard let v = value, v.isFinite else { return nil }
        return v
    }

    static func normalizeCompactCommand(_ line: String) -> String {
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

    static func parsePoint(_ token: String) -> CGPoint? {
        let coords = token.split(separator: ",")
        guard coords.count == 2, let x = Double(coords[0]), let y = Double(coords[1]) else { return nil }
        let pt = CGPoint(x: x, y: y)
        guard pt.x.isFinite, pt.y.isFinite else { return nil }
        return pt
    }

    static func parseRectDrawing(kind: DesktopDrawing.Kind, args: String, pictureSize: CGSize?) -> DesktopAction? {
        let tokens = args.split(separator: " ").map(String.init)
        guard let first = tokens.first else { return nil }
        let nums = first.split(separator: ",").compactMap { Double($0) }
        guard nums.count == 4, nums.allSatisfy(\.isFinite) else { return nil }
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

    static func parseCircleDrawing(args: String, pictureSize: CGSize?) -> DesktopAction? {
        let tokens = args.split(separator: " ").map(String.init)
        guard let first = tokens.first else { return nil }
        let nums = first.split(separator: ",").compactMap { Double($0) }
        guard nums.count == 3, nums.allSatisfy(\.isFinite) else { return nil }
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

    static func parsePolylineDrawing(kind: DesktopDrawing.Kind, args: String, pictureSize: CGSize?) -> DesktopAction? {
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

    static func parseLabelDrawing(args: String, pictureSize: CGSize?) -> DesktopAction? {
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

    static func makeInspectRegion(x: Double, y: Double, width: Double, height: Double) -> DesktopAction? {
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
