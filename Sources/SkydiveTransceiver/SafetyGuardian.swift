import AccessibilitySupport
import DesktopControl
import Foundation

public enum SafetyStrictness: String, Codable, CaseIterable, Sendable, Identifiable {
    case off
    case balanced
    case strict

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .off: return "Off (Auto-Execute)"
        case .balanced: return "Balanced (Confirm Risky Actions)"
        case .strict: return "Strict (Confirm All Clicks & Typing)"
        }
    }
}

public struct GuardianAssessment: Sendable, Equatable, Identifiable {
    public enum Verdict: String, Sendable {
        case allowed
        case requiresApproval
        case blocked
    }

    public let id: UUID
    public let verdict: Verdict
    public let actionSummary: String
    public let reason: String

    public init(id: UUID = UUID(), verdict: Verdict, actionSummary: String, reason: String) {
        self.id = id
        self.verdict = verdict
        self.actionSummary = actionSummary
        self.reason = reason
    }
}

/// Built-in safety guardian mirroring Skydive's `GuardianCard` / `SafetyOutcome`.
/// Guards against irreversible actions, destructive shell input, and Secure Input / password fields.
public enum SafetyGuardian {
    private static let destructivePatterns: [String] = [
        "rm -rf", "rm -fr", "sudo ", "mkfs", "dd if=", "diskutil erase",
        "git push --force", "git push -f", "git reset --hard",
        "drop table", "drop database", "truncate table",
        "shutdown", "reboot", "killall", "tccutil reset"
    ]

    private static let sensitiveApps: Set<String> = [
        "com.apple.keychainaccess",
        "com.1password.1password",
        "com.bitwarden.desktop",
        "com.apple.systempreferences",
        "com.apple.SystemSettings"
    ]

    private static let riskyClickKeywords: [String] = [
        "send", "submit", "pay", "purchase", "buy now", "place order",
        "delete", "erase", "remove permanently", "confirm transfer", "publish"
    ]

    public static func evaluate(
        action: DesktopAction,
        focus: FocusedAppSnapshot?,
        strictness: SafetyStrictness
    ) -> GuardianAssessment {
        let summary = action.humanSummary

        // Passive & annotation commands are always safe
        switch action {
        case .move, .sleep, .release, .draw, .ink, .clearAnnotations, .cancelConfirmation, .task, .vfs, .stop:
            return GuardianAssessment(verdict: .allowed, actionSummary: summary, reason: "Non-destructive action")
        default:
            break
        }

        if strictness == .off {
            return GuardianAssessment(verdict: .allowed, actionSummary: summary, reason: "Guardian disabled")
        }

        // Block typing into Secure Input (password/keychain) fields unless explicitly approved
        if focus?.isSecureInputEnabled == true {
            switch action {
            case .text, .press, .hotkey:
                return GuardianAssessment(
                    verdict: .requiresApproval,
                    actionSummary: summary,
                    reason: "macOS Secure Input (password or sensitive credential field) is active."
                )
            default:
                break
            }
        }

        // Check destructive text commands
        if case .text(let typed) = action {
            let lower = typed.lowercased()
            if let hit = destructivePatterns.first(where: { lower.contains($0) }) {
                return GuardianAssessment(
                    verdict: .requiresApproval,
                    actionSummary: summary,
                    reason: "Detected potentially destructive command pattern: \"\(hit)\"."
                )
            }
        }

        // Check destructive shortcuts (Cmd+Delete, Cmd+Shift+Delete, Cmd+Q, Cmd+Return in Mail/Messages)
        if case .hotkey(let keys) = action {
            let normalized = Set(keys.map { $0.lowercased() })
            if normalized.contains("cmd") || normalized.contains("command") {
                if normalized.contains("delete") || normalized.contains("backspace") {
                    return GuardianAssessment(
                        verdict: .requiresApproval,
                        actionSummary: summary,
                        reason: "Shortcut deletes items or empties trash."
                    )
                }
                if normalized.contains("return") || normalized.contains("enter") {
                    let app = focus?.bundleIdentifier?.lowercased() ?? ""
                    if app.contains("mail") || app.contains("messages") || app.contains("slack") || app.contains("wechat") {
                        return GuardianAssessment(
                            verdict: .requiresApproval,
                            actionSummary: summary,
                            reason: "Shortcut sends an external message in \(focus?.applicationName ?? "messaging app")."
                        )
                    }
                }
            }
        }

        // Sensitive app guard
        if let bundleID = focus?.bundleIdentifier, sensitiveApps.contains(bundleID) {
            return GuardianAssessment(
                verdict: .requiresApproval,
                actionSummary: summary,
                reason: "\(focus?.applicationName ?? bundleID) is a sensitive security or system application."
            )
        }

        // Check focused element label for irreversible clicks
        if case .click = action, let elemTitle = focus?.focusedElementTitle?.lowercased() {
            if let keyword = riskyClickKeywords.first(where: { elemTitle.contains($0) }) {
                return GuardianAssessment(
                    verdict: .requiresApproval,
                    actionSummary: summary,
                    reason: "Focused control mentions sensitive action \"\(keyword)\"."
                )
            }
        }

        if strictness == .strict {
            return GuardianAssessment(
                verdict: .requiresApproval,
                actionSummary: summary,
                reason: "Strict safety mode requires approval before executing desktop input."
            )
        }

        return GuardianAssessment(verdict: .allowed, actionSummary: summary, reason: "Checked and allowed")
    }
}
