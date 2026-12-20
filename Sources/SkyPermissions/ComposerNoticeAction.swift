import AVFoundation
import Foundation

/// One-click remedy inferred from a composer notice's wording (e.g. a missing permission,
/// an API key / settings destination, or retrying a runtime audio device failure).
public enum GlassNoticeAction: Equatable, Sendable {
    /// Request (or open System Settings for) a macOS privacy permission.
    case permission(SkydivePermissionKind, title: String)
    /// Open Skydive's Settings window; `section` names the page the notice refers to.
    case appSettings(section: String)
    /// Retry starting voice mode after a runtime CoreAudio / microphone device failure.
    case retryVoice

    public var title: String {
        switch self {
        case .permission(_, let title): return title
        case .appSettings: return "Settings"
        case .retryVoice: return "Retry"
        }
    }

    public var symbolName: String {
        switch self {
        case .permission(let kind, _): return kind.symbolName
        case .appSettings(let section): return section == "Providers" ? "key.fill" : "gearshape.fill"
        case .retryVoice: return "arrow.clockwise"
        }
    }

    public var helpText: String {
        switch self {
        case .permission(let kind, _): return "Grant \(kind.title) access in System Settings"
        case .appSettings(let section): return "Open Skydive Settings → \(section)"
        case .retryVoice: return "Try starting voice mode again"
        }
    }

    /// Infers the most useful action for `message`, or `nil` when the notice is purely informational.
    ///
    /// Already-granted permissions (`microphoneStatus == .authorized` or `permissions.isGranted(...)`)
    /// never trigger a misleading `"Open Settings"` permission button on runtime errors.
    public static func infer(
        from message: String,
        microphoneStatus: AVAuthorizationStatus,
        permissions: PermissionSnapshot? = nil
    ) -> GlassNoticeAction? {
        let text = message.lowercased()

        if (text.contains("screen recording") || text.contains("screen & system audio")),
           permissions?.screenRecording != true {
            return .permission(.screenRecording, title: "Open Settings")
        }

        if text.contains("accessibility"),
           permissions?.accessibility != true {
            return .permission(.accessibility, title: "Open Settings")
        }

        let isMicrophoneGranted = (microphoneStatus == .authorized) || (permissions?.microphone == true)
        if isMicrophoneGranted {
            if isRuntimeVoiceOrMicrophoneError(text) {
                return .retryVoice
            }
        } else if text.contains("microphone") {
            return .permission(.microphone, title: microphoneStatus == .notDetermined ? "Allow" : "Open Settings")
        }

        if text.contains("api key") {
            return .appSettings(section: "Providers")
        }

        if !message.contains("System Settings → "), let range = message.range(of: "Settings → ") {
            let tail = message[range.upperBound...]
            let section = tail.prefix { $0 != "," && $0 != "." && $0 != ";" && $0 != "\n" }
                .trimmingCharacters(in: .whitespaces)
            if !section.isEmpty { return .appSettings(section: section) }
        }

        return nil
    }

    private static func isRuntimeVoiceOrMicrophoneError(_ lowercasedText: String) -> Bool {
        lowercasedText.contains("couldn’t start microphone")
            || lowercasedText.contains("couldn't start microphone")
            || lowercasedText.contains("no active microphone")
            || lowercasedText.contains("microphone disconnected")
            || lowercasedText.contains("couldn’t start voice")
            || lowercasedText.contains("couldn't start voice")
            || lowercasedText.contains("com.apple.coreaudio")
            || lowercasedText.contains("avfaudio")
    }
}
