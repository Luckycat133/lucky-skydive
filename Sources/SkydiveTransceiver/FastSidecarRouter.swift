import DesktopControl
import Foundation
import SkydiveSupport

public enum TaskRouteTier: String, Equatable, Sendable {
    case fastDirect
    case strongPlanner
}

public struct TurnRoutingDecision: Equatable, Sendable {
    public let tier: TaskRouteTier
    public let recommendedEffort: ReasoningEffort
    public let modelOverride: String?
    public let baseURLOverride: String?
    public let reason: String

    public init(
        tier: TaskRouteTier,
        recommendedEffort: ReasoningEffort,
        modelOverride: String? = nil,
        baseURLOverride: String? = nil,
        reason: String
    ) {
        self.tier = tier
        self.recommendedEffort = recommendedEffort
        self.modelOverride = modelOverride
        self.baseURLOverride = baseURLOverride
        self.reason = reason
    }
}

public enum FastSidecarRouter {
    private static let multiStepConnectors: [String] = [
        "然后", "接着", "并且", "and then", "then", "再", "1.", "2.", "算出", "写入"
    ]

    /// Returns `true` only when `model` is a genuinely low-latency fast sidecar (local small LLM
    /// or direct flash/mini/haiku/nano tier) rather than a slow web-browser proxy model like
    /// `gemini-4-auto` whose round-trip (~7–9 s) matches the primary model and would time out
    /// the 3.5 s lightweight verifier.
    public static func isLowLatencyFastSidecar(model: String, baseURL: String) -> Bool {
        let lowerModel = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lowerModel.isEmpty else { return false }
        // Web-gateway browser-backed Gemini aliases have ~7-9s minimum RTT regardless of model tier.
        if lowerModel.hasPrefix("gemini-4-") {
            return false
        }
        let fastTokens = ["flash", "mini", "nano", "haiku", "lite", "instant", "turbo", "fast", "0.5b", "1.5b", "3b", "4b", "7b", "8b", "9b"]
        if fastTokens.contains(where: { lowerModel.contains($0) }) {
            return true
        }
        let lowerURL = baseURL.lowercased()
        let isLocal = lowerURL.contains("127.0.0.1") || lowerURL.contains("localhost")
        return isLocal
    }

    public static func decideTurnRoute(
        prompt: String,
        step: Int,
        isRecoveryOrStall: Bool,
        baseEffort: ReasoningEffort,
        availableEfforts: [ReasoningEffort],
        fastSidecarConfig: GuardianModelConfig?,
        primaryBaseURL: String
    ) -> TurnRoutingDecision {
        if isRecoveryOrStall {
            return TurnRoutingDecision(
                tier: .strongPlanner,
                recommendedEffort: baseEffort,
                modelOverride: nil,
                baseURLOverride: nil,
                reason: "Recovery or stall detected; keeping full reasoning effort on primary model."
            )
        }

        if step >= 2 {
            let steppedDown = stepDownEffort(from: baseEffort, availableEfforts: availableEfforts)
            return TurnRoutingDecision(
                tier: .strongPlanner,
                recommendedEffort: steppedDown,
                modelOverride: nil,
                baseURLOverride: nil,
                reason: "Follow-up step \(step); stepping down reasoning effort to preserve KV cache."
            )
        }

        if isSimpleSingleStepPrompt(prompt) {
            let fastEffort = lowestNonEmptyEffort(availableEfforts: availableEfforts, fallback: baseEffort)
            let sameGatewaySidecar: String? = {
                guard let cfg = fastSidecarConfig,
                      cfg.enabled,
                      !cfg.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      normalizeBaseURL(cfg.baseURL) == normalizeBaseURL(primaryBaseURL),
                      isLowLatencyFastSidecar(model: cfg.model, baseURL: cfg.baseURL) else {
                    return nil
                }
                return cfg.model
            }()
            return TurnRoutingDecision(
                tier: .fastDirect,
                recommendedEffort: fastEffort,
                modelOverride: sameGatewaySidecar,
                baseURLOverride: sameGatewaySidecar != nil ? primaryBaseURL : nil,
                reason: sameGatewaySidecar != nil
                    ? "Simple single-step prompt; using fast sidecar on same gateway."
                    : "Simple single-step prompt; lowering reasoning effort for fast direct execution."
            )
        }

        return TurnRoutingDecision(
            tier: .strongPlanner,
            recommendedEffort: baseEffort,
            modelOverride: nil,
            baseURLOverride: nil,
            reason: "Multi-step or complex prompt; using primary planner with base effort."
        )
    }

    public static func verifyGoalCompletion(
        goal: String,
        executedSummaries: [String],
        axDelta: String,
        sidecar: GuardianModelConfig,
        apiKey: String
    ) async -> (satisfied: Bool, summary: String)? {
        guard sidecar.enabled,
              !sidecar.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !axDelta.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              isLowLatencyFastSidecar(model: sidecar.model, baseURL: sidecar.baseURL) else {
            return nil
        }

        let trimmedBase = sidecar.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let endpoint = trimmedBase.hasSuffix("/chat/completions") ? trimmedBase : "\(trimmedBase)/chat/completions"
        guard let url = URL(string: endpoint) else { return nil }

        let systemPrompt = """
        You are a lightweight goal verifier for a macOS desktop agent.
        Decide whether the user's goal is already satisfied given the executed actions and accessibility delta.
        Respond ONLY with JSON: {"satisfied": true|false, "summary": "concise reply in user's language"}
        """
        let userContent = """
        Goal: \(goal)
        Executed actions: \(executedSummaries.joined(separator: "; "))
        Accessibility delta: \(axDelta)
        """
        let body: [String: Any] = [
            "model": sidecar.model,
            "temperature": 0.0,
            "max_tokens": 160,
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": userContent]
            ]
        ]
        guard let httpBody = try? JSONSerialization.data(withJSONObject: body) else { return nil }

        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 3.5
        cfg.timeoutIntervalForResource = 3.5
        let session = URLSession(configuration: cfg)

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 3.5
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKey.isEmpty {
            req.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        }
        req.httpBody = httpBody

        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return nil
            }
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = json["choices"] as? [[String: Any]],
                  let message = choices.first?["message"] as? [String: Any],
                  let content = message["content"] as? String else {
                return nil
            }
            let cleaned = extractJSONObject(content)
            guard let jsonData = cleaned.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
                  let satisfied = obj["satisfied"] as? Bool else {
                return nil
            }
            let summary = (obj["summary"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return (satisfied: satisfied, summary: summary)
        } catch {
            return nil
        }
    }

    private static func isSimpleSingleStepPrompt(_ prompt: String) -> Bool {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 120 else { return false }
        let lower = trimmed.lowercased()
        if multiStepConnectors.contains(where: { lower.contains($0) }) {
            return false
        }
        return true
    }

    private static func stepDownEffort(from base: ReasoningEffort, availableEfforts: [ReasoningEffort]) -> ReasoningEffort {
        let order: [ReasoningEffort] = [.none, .low, .medium, .high, .extraHigh, .max, .pro]
        let allowed = availableEfforts.isEmpty ? order : availableEfforts
        guard let idx = order.firstIndex(of: base) else {
            return base.clamped(to: allowed)
        }
        for nextIdx in stride(from: idx - 1, through: 0, by: -1) {
            let candidate = order[nextIdx]
            if allowed.contains(candidate) {
                return candidate
            }
        }
        return base.clamped(to: allowed)
    }

    private static func lowestNonEmptyEffort(availableEfforts: [ReasoningEffort], fallback: ReasoningEffort) -> ReasoningEffort {
        if availableEfforts.contains(.low) { return .low }
        if availableEfforts.contains(.none) { return .none }
        let order: [ReasoningEffort] = [.medium, .high, .extraHigh, .max, .pro]
        for candidate in order where availableEfforts.contains(candidate) {
            return candidate
        }
        return fallback
    }

    private static func normalizeBaseURL(_ url: String) -> String {
        url.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")).lowercased()
    }

    private static func extractJSONObject(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let start = trimmed.firstIndex(of: "{"),
              let end = trimmed.lastIndex(of: "}"),
              start <= end else {
            return trimmed
        }
        return String(trimmed[start...end])
    }
}
