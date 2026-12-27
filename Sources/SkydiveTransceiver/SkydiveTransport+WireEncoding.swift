import CoreGraphics
import DesktopCapture
import DesktopControl
import Foundation
import SkydiveSupport

extension VisionTurnClient {
public static func formatAttachedFileBlock(for attachment: ComposerAttachment) -> String {
    let escapedName = attachment.displayName
        .replacingOccurrences(of: "&", with: "&amp;")
        .replacingOccurrences(of: "\"", with: "&quot;")
    if let preview = attachment.textPreview {
        var body = preview
        if attachment.byteCount > preview.utf8.count {
            body += "\n[Truncated at 16 KB of \(attachment.formattedByteCount)]"
        }
        return "<attached_file name=\"\(escapedName)\">\n\(body)\n</attached_file>"
    }
    let pathSuffix = attachment.fileURL.map { ", path: \($0.path)" } ?? ""
    return "<attached_file name=\"\(escapedName)\">[Binary file: \(attachment.mimeType), \(attachment.formattedByteCount)\(pathSuffix)]</attached_file>"
}

public static func pictureCursorPoint(for frame: CapturedFrame) -> CGPoint {
    let viewportSize = frame.primaryViewportSize
    guard frame.displayBounds.width > 0, frame.displayBounds.height > 0,
          viewportSize.width > 0, viewportSize.height > 0 else {
        return frame.cursorLocation
    }
    let relativeX = (frame.cursorLocation.x - frame.displayBounds.minX) / frame.displayBounds.width
    let relativeY = (frame.cursorLocation.y - frame.displayBounds.minY) / frame.displayBounds.height
    let clampedX = min(max(relativeX, 0), 1)
    let clampedY = min(max(relativeY, 0), 1)
    return CGPoint(
        x: (clampedX * viewportSize.width).rounded(),
        y: (clampedY * viewportSize.height).rounded()
    )
}



/// Unwraps OpenRouter (`error.metadata.raw` / `provider_name`), OpenAI, and Anthropic JSON
/// error envelopes into a concise single-line user-facing message.
public static func extractProviderErrorMessage(from data: Data, statusCode: Int, model: String) -> String {
    if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
       let err = root["error"] as? [String: Any] {
        let meta = err["metadata"] as? [String: Any]
        let providerName = (meta?["provider_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        var detail = (err["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if let raw = meta?["raw"] as? String, !raw.isEmpty {
            if let rawData = raw.data(using: .utf8),
               let rawJSON = try? JSONSerialization.jsonObject(with: rawData) as? [String: Any],
               let nestedErr = rawJSON["error"] as? [String: Any],
               let nestedMsg = nestedErr["message"] as? String, !nestedMsg.isEmpty {
                detail = nestedMsg
            } else {
                detail = raw
            }
        }
        if !detail.isEmpty {
            let prefix = providerName.map { "HTTP \(statusCode) (\($0) · \(model))" } ?? "HTTP \(statusCode) (\(model))"
            var suffix = ""
            if let resetHint = ModelCapabilityEmulator.formatQuotaResetHint(from: data) {
                suffix = " (\(resetHint) — switch to a local model or another provider)"
            } else if ModelCapabilityEmulator.isAccountWideQuotaExhausted(statusCode: statusCode, responseBody: data) {
                suffix = " (switch to a local model or another provider)"
            }
            return "\(prefix): \(String(detail.prefix(240)))\(suffix)"
        }
    }
    let fallback = (String(data: data, encoding: .utf8) ?? "HTTP \(statusCode)")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    return "HTTP \(statusCode) (\(model)): \(String(fallback.prefix(240)))"
}

    internal static func makeJSONHTTPRequest(
        url: URL,
        body: [String: Any],
        headers: [String: String]
    ) throws -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return request
    }
}
