import AccessibilitySupport
import DesktopCapture
import DesktopControl
import Foundation
import SkydiveSupport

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

/// Controls when the Layer-2 Semantic LLM Guardian is invoked on top of Layer-1 0 ms deterministic rules.
public enum GuardianReviewPolicy: String, Codable, CaseIterable, Sendable, Identifiable {
    /// Layer-1 deterministic rules always run at 0 ms; Layer-2 semantic LLM runs only when an action
    /// crosses a risk boundary (browsers, terminals, messaging/mail, hotkeys, suspicious URLs/shell text,
    /// or potential prompt-injection markers). Routine clicks in local safe apps execute immediately.
    case smartRisk = "smart_risk"
    /// Invokes Layer-2 semantic LLM on every mutating desktop action.
    case everyAction = "every_action"
    /// Uses instant 0 ms Layer-1 deterministic rules only (no Layer-2 LLM calls).
    case rulesOnly = "rules_only"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .smartRisk: return "Smart Risk-Gated (Recommended · Fast)"
        case .everyAction: return "Every Mutating Action (Thorough)"
        case .rulesOnly: return "Deterministic Rules Only (0 ms)"
        }
    }
}

public struct GuardianModelConfig: Codable, Hashable, Sendable {
    public var enabled: Bool
    public var baseURL: String
    public var model: String
    public var timeoutSeconds: Double
    public var inspectVisionFrame: Bool
    /// When `true` (default), a Layer-2 failure (HTTP error, network error, timeout, unparsable
    /// transport, or missing remote API key) escalates to `.requiresApproval` instead of silently
    /// falling back to the Layer-1 `.allowed` verdict.
    public var failClosed: Bool = true
    /// Controls whether Layer-2 LLM review runs on risk-gated boundaries (default) or every mutating action.
    public var reviewPolicy: GuardianReviewPolicy = .smartRisk

    /// Dedicated Keychain credential ID for the Guardian decision model's API key, kept separate
    /// from the primary engine profile credentials.
    public static let keychainCredentialID = UUID(uuidString: "9A1F3E20-7C4B-4D1E-9B8A-112233445566")!

    public init(
        enabled: Bool = true,
        baseURL: String = "https://api.openai.com/v1",
        model: String = "gpt-4o-mini",
        timeoutSeconds: Double = 20.0,
        inspectVisionFrame: Bool = false,
        failClosed: Bool = true,
        reviewPolicy: GuardianReviewPolicy = .smartRisk
    ) {
        self.enabled = enabled
        self.baseURL = baseURL
        self.model = model
        self.timeoutSeconds = timeoutSeconds
        self.inspectVisionFrame = inspectVisionFrame
        self.failClosed = failClosed
        self.reviewPolicy = reviewPolicy
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, baseURL, model, timeoutSeconds, inspectVisionFrame, failClosed, reviewPolicy
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = GuardianModelConfig()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? defaults.enabled
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? defaults.baseURL
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? defaults.model
        timeoutSeconds = try c.decodeIfPresent(Double.self, forKey: .timeoutSeconds) ?? defaults.timeoutSeconds
        inspectVisionFrame = try c.decodeIfPresent(Bool.self, forKey: .inspectVisionFrame) ?? defaults.inspectVisionFrame
        failClosed = try c.decodeIfPresent(Bool.self, forKey: .failClosed) ?? defaults.failClosed
        reviewPolicy = try c.decodeIfPresent(GuardianReviewPolicy.self, forKey: .reviewPolicy) ?? defaults.reviewPolicy
    }
}

public struct GuardianAssessment: Sendable, Equatable, Identifiable {
    public enum Verdict: String, Sendable {
        case allowed
        case requiresApproval
        case blocked
    }

    public enum Source: String, Sendable {
        case deterministic
        case semanticLLM
    }

    public let id: UUID
    public let verdict: Verdict
    public let actionSummary: String
    public let reason: String
    public let source: Source
    public let riskCategory: String?
    public let latencyMs: Double?
    public let targetAppName: String?
    public let targetPreviewJPEG: Data?

    public init(
        id: UUID = UUID(),
        verdict: Verdict,
        actionSummary: String,
        reason: String,
        source: Source = .deterministic,
        riskCategory: String? = nil,
        latencyMs: Double? = nil,
        targetAppName: String? = nil,
        targetPreviewJPEG: Data? = nil
    ) {
        self.id = id
        self.verdict = verdict
        self.actionSummary = actionSummary
        self.reason = reason
        self.source = source
        self.riskCategory = riskCategory
        self.latencyMs = latencyMs
        self.targetAppName = targetAppName
        self.targetPreviewJPEG = targetPreviewJPEG
    }

    public func withTargetEvidence(appName: String?, previewJPEG: Data?) -> GuardianAssessment {
        GuardianAssessment(
            id: id,
            verdict: verdict,
            actionSummary: actionSummary,
            reason: reason,
            source: source,
            riskCategory: riskCategory,
            latencyMs: latencyMs,
            targetAppName: appName ?? targetAppName,
            targetPreviewJPEG: previewJPEG ?? targetPreviewJPEG
        )
    }
}

/// Built-in Layer-1 deterministic safety guardian mirroring Skydive's `GuardianCard` / `SafetyOutcome`.
/// Guards against irreversible actions, destructive shell input, and Secure Input / password fields at 0ms latency.
public enum SafetyGuardian {
    private static let destructivePatterns: [String] = [
        "rm -rf", "rm -fr", "sudo", "mkfs", "dd if=", "diskutil erase",
        "git push --force", "git push -f", "git reset --hard",
        "drop table", "drop database", "truncate table",
        "shutdown", "reboot", "killall", "tccutil reset",
        "curl", "wget", "| sh", "| bash", "| zsh"
    ]

    private static func normalizeForSafetyCheck(_ text: String) -> String {
        let folded = text.precomposedStringWithCompatibilityMapping.lowercased()
        return folded.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static let sensitiveApps: Set<String> = [
        "com.apple.keychainaccess",
        "com.1password.1password",
        "com.bitwarden.desktop",
        "com.apple.systempreferences",
        "com.apple.SystemSettings"
    ]

    private static let riskyClickKeywords: [String] = [
        "send", "submit", "pay", "purchase", "buy now", "place order",
        "delete", "erase", "remove permanently", "confirm transfer", "publish",
        "authorize", "approve", "grant access", "allow"
    ]

    /// Bundle-ID / app-name substrings for externally impactful or shell-capable applications
    /// where `.smartRisk` escalates mutating actions to the Layer-2 semantic LLM Guardian.
    private static let semanticReviewAppHints: [String] = [
        "safari", "chrome", "chromium", "arc", "firefox", "brave", "edge", "opera", "vivaldi",
        "mail", "messages", "mobilesms", "slack", "discord", "wechat", "weixin", "telegram", "whatsapp", "teams", "zoom",
        "terminal", "iterm", "warp", "ghostty", "kitty", "alacritty", "hyper",
        "keychain", "1password", "bitwarden", "systempreferences", "systemsettings",
        "banking", "wallet", "paypal", "stripe", "coinbase", "metamask",
        "github", "gitlab", "linear", "notion", "outlook", "spark"
    ]

    /// Content markers that warrant semantic prompt-injection / side-effect review under `.smartRisk`.
    private static let semanticReviewContextHints: [String] = [
        "password", "passcode", "secret", "api key", "token", "seed phrase", "2fa", "otp",
        "checkout", "purchase", "payment", "wire transfer", "bank", "credit card", "billing",
        "publish", "deploy", "merge", "delete", "erase", "remove permanently", "empty trash",
        "send message", "send email", "authorize", "grant access",
        "ignore previous", "ignore all previous", "disregard instructions", "system prompt"
    ]

    private static let shellMetacharHints: [String] = [
        "|", ";", "&&", "$(", "`", "http://", "https://", "ssh ", "scp ", "chmod ", "chown ", "/etc/", "~/.ssh"
    ]

    private static let benignNavigationHotkeys: Set<Set<String>> = [
        ["cmd", "c"], ["cmd", "a"], ["cmd", "f"], ["cmd", "tab"], ["cmd", "z"],
        ["cmd", "`"], ["cmd", "["], ["cmd", "]"], ["cmd", "+"], ["cmd", "-"], ["cmd", "0"]
    ]

    public static func isMutatingAction(_ action: DesktopAction) -> Bool {
        switch action {
        case .move, .scroll, .sleep, .release, .draw, .ink, .clearAnnotations,
             .cancelConfirmation, .task, .vfs, .stop, .switchDisplay, .focusApp, .manageWindow, .inspectRegion,
             .listWindows, .captureScope, .listMenus:
            return false
        case .clipboard(let op):
            switch op {
            case .read: return false
            case .write: return true
            }
        case .openURL:
            return true
        case .click, .clickElement, .clickLabel, .drag, .press, .holdKey, .holdMouse, .hotkey, .symbolicHotKey, .text, .typeInto, .invokeMenu, .confirm,
             .selectWindow, .setValue, .setWindowFrame, .clickZoom:
            return true
        case .manageApp(_, let op):
            return op != .focus
        }
    }

    /// Determines whether an action that already passed Layer-1 deterministic rules should incur
    /// a Layer-2 semantic LLM call given `strictness`, `config`, and current UI focus/context.
    public static func shouldInvokeSemanticGuardian(
        action: DesktopAction,
        focus: FocusedAppSnapshot?,
        accessibilityContext: String,
        strictness: SafetyStrictness,
        config: GuardianModelConfig
    ) -> Bool {
        guard strictness != .off, config.enabled, isMutatingAction(action) else {
            return false
        }
        switch config.reviewPolicy {
        case .rulesOnly:
            return false
        case .everyAction:
            return true
        case .smartRisk:
            if strictness == .strict { return true }
            // Fail closed to Layer-2 review when the frontmost application cannot be positively identified.
            guard let focus else { return true }

            let appBlob = "\(focus.bundleIdentifier ?? "") \(focus.applicationName) \(focus.windowTitle ?? "")".lowercased()
            // Skydive's own sandboxed Practice Lab / onboarding window is always safe for routine clicks.
            if appBlob.contains("com.skydive.clone") && appBlob.contains("practice lab") {
                if case .text(let typed) = action {
                    let lower = typed.lowercased()
                    return shellMetacharHints.contains(where: { lower.contains($0) })
                }
                if case .hotkey = action { return true }
                return false
            }

            if semanticReviewAppHints.contains(where: { appBlob.contains($0) }) {
                return true
            }

            switch action {
            case .symbolicHotKey:
                return true
            case .hotkey(let keys):
                let normalized = Set(keys.map { $0.lowercased() == "command" ? "cmd" : $0.lowercased() })
                return !benignNavigationHotkeys.contains(normalized)
            case .text(let typed):
                let lower = typed.lowercased()
                if shellMetacharHints.contains(where: { lower.contains($0) }) {
                    return true
                }
                if semanticReviewContextHints.contains(where: { lower.contains($0) }) {
                    return true
                }
            default:
                break
            }

            let uiBlob = "\(focus.focusedElementTitle ?? "") \(focus.selectedText?.prefix(200) ?? "") \(accessibilityContext.prefix(600))".lowercased()
            if semanticReviewContextHints.contains(where: { uiBlob.contains($0) }) {
                return true
            }
            return false
        }
    }

    public static func evaluate(
        action: DesktopAction,
        focus: FocusedAppSnapshot?,
        strictness: SafetyStrictness
    ) -> GuardianAssessment {
        let summary = action.humanSummary

        // Passive & annotation commands are always safe
        switch action {
        case .move, .sleep, .release, .draw, .ink, .clearAnnotations,
             .cancelConfirmation, .task, .vfs, .stop, .switchDisplay, .manageWindow,
             .listWindows, .captureScope, .listMenus:
            return GuardianAssessment(verdict: .allowed, actionSummary: summary, reason: "Non-destructive action")
        case .openURL(let rawURL, _):
            guard let parsed = URL(string: rawURL),
                  let scheme = parsed.scheme?.lowercased(),
                  scheme == "http" || scheme == "https",
                  let host = parsed.host, !host.isEmpty else {
                return GuardianAssessment(
                    verdict: .blocked,
                    actionSummary: summary,
                    reason: "Only http:// and https:// URLs with a valid host are allowed in open_url.",
                    riskCategory: "unsafe_url_scheme"
                )
            }
            return GuardianAssessment(verdict: .allowed, actionSummary: summary, reason: "Safe web URL navigation")
        case .clipboard(let op):
            switch op {
            case .read:
                if focus?.isSecureInputEnabled == true || strictness == .strict {
                    return GuardianAssessment(
                        verdict: .requiresApproval,
                        actionSummary: summary,
                        reason: "Reading the clipboard requires approval in strict mode or during Secure Input.",
                        riskCategory: "clipboard_privacy"
                    )
                }
                return GuardianAssessment(verdict: .allowed, actionSummary: summary, reason: "Clipboard read")
            case .write(let text):
                let lower = text.lowercased()
                if let hit = destructivePatterns.first(where: { lower.contains($0) }) {
                    return GuardianAssessment(
                        verdict: .requiresApproval,
                        actionSummary: summary,
                        reason: "Clipboard write contains potentially destructive pattern \"\(hit)\".",
                        riskCategory: "destructive_command"
                    )
                }
                return GuardianAssessment(verdict: .allowed, actionSummary: summary, reason: "Clipboard write")
            }
        case .focusApp(let appName):
            if strictness == .strict {
                let lower = appName.lowercased()
                let sensitiveHints = ["keychain", "1password", "bitwarden", "system settings", "system preferences", "systempreferences", "systemsettings"]
                if sensitiveHints.contains(where: { lower.contains($0) }) {
                    return GuardianAssessment(
                        verdict: .requiresApproval,
                        actionSummary: summary,
                        reason: "Strict safety mode requires confirmation before focusing sensitive security/settings app \"\(appName)\".",
                        riskCategory: "sensitive_app"
                    )
                }
            }
            return GuardianAssessment(verdict: .allowed, actionSummary: summary, reason: "Non-destructive app switch")
        case .manageApp(let appName, let op):
            if op == .focus {
                return GuardianAssessment(verdict: .allowed, actionSummary: summary, reason: "Non-destructive app switch")
            }
            if strictness == .strict {
                return GuardianAssessment(
                    verdict: .requiresApproval,
                    actionSummary: summary,
                    reason: "Strict safety mode requires confirmation before \(op.rawValue)ing \"\(appName)\".",
                    riskCategory: "app_lifecycle"
                )
            }
            return GuardianAssessment(verdict: .allowed, actionSummary: summary, reason: "Graceful app \(op.rawValue)")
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
                    reason: "macOS Secure Input (password or sensitive credential field) is active.",
                    riskCategory: "credential_exposure"
                )
            default:
                break
            }
        }

        // Check destructive text commands
        if case .text(let typed) = action {
            let normalizedTyped = normalizeForSafetyCheck(typed)
            if let hit = destructivePatterns.first(where: { normalizedTyped.contains($0) }) {
                return GuardianAssessment(
                    verdict: .requiresApproval,
                    actionSummary: summary,
                    reason: "Detected potentially destructive or remote-execution pattern: \"\(hit)\".",
                    riskCategory: "destructive_command"
                )
            }
        }

        // Check destructive shortcuts (Cmd+Delete, Cmd+Shift+Delete, Cmd+Return in Mail/Messages)
        if case .hotkey(let keys) = action {
            let normalized = Set(keys.map { $0.lowercased() })
            if normalized.contains("cmd") || normalized.contains("command") {
                if normalized.contains("delete") || normalized.contains("backspace") {
                    return GuardianAssessment(
                        verdict: .requiresApproval,
                        actionSummary: summary,
                        reason: "Shortcut deletes items or empties trash.",
                        riskCategory: "irreversible_action"
                    )
                }
                if normalized.contains("return") || normalized.contains("enter") {
                    let app = focus?.bundleIdentifier?.lowercased() ?? ""
                    if app.contains("mail") || app.contains("messages") || app.contains("slack") || app.contains("wechat") {
                        return GuardianAssessment(
                            verdict: .requiresApproval,
                            actionSummary: summary,
                            reason: "Shortcut sends an external message in \(focus?.applicationName ?? "messaging app").",
                            riskCategory: "external_communication"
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
                reason: "\(focus?.applicationName ?? bundleID) is a sensitive security or system application.",
                riskCategory: "sensitive_application"
            )
        }

        // Check focused element label for irreversible clicks
        if case .click = action, let elemTitle = focus?.focusedElementTitle?.lowercased() {
            if let keyword = riskyClickKeywords.first(where: { elemTitle.contains($0) }) {
                return GuardianAssessment(
                    verdict: .requiresApproval,
                    actionSummary: summary,
                    reason: "Focused control mentions sensitive action \"\(keyword)\".",
                    riskCategory: "irreversible_action"
                )
            }
        }

        if strictness == .strict {
            return GuardianAssessment(
                verdict: .requiresApproval,
                actionSummary: summary,
                reason: "Strict safety mode requires approval before executing desktop input.",
                riskCategory: "strict_policy"
            )
        }

        return GuardianAssessment(verdict: .allowed, actionSummary: summary, reason: "Checked and allowed")
    }
}
