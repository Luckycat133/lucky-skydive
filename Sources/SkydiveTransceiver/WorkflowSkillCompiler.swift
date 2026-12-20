import CoreGraphics
import DesktopControl
import Foundation

public struct CompiledWorkflowSkill: Codable, Equatable, Sendable, Identifiable {
    public enum Primitive: Codable, Equatable, Sendable {
        case focusApp(name: String)
        case hotkey(keys: [String])
        case invokeMenu(path: [String])
        case press(key: String)
        case clickLabel(text: String, button: MouseButtonKind, count: ClickCountKind)
        case typeInto(targetText: String, text: String, submit: Bool)
        case manageWindow(WindowTileOperation)
        case sleep(milliseconds: Int)
    }

    public let id: UUID
    public let triggerPattern: String
    public let slots: [String]
    public let primitives: [Primitive]
    public var useCount: Int

    public init(
        id: UUID = UUID(),
        triggerPattern: String,
        slots: [String] = [],
        primitives: [Primitive],
        useCount: Int = 1
    ) {
        self.id = id
        self.triggerPattern = triggerPattern
        self.slots = slots
        self.primitives = primitives
        self.useCount = useCount
    }
}

public actor WorkflowSkillStore {
    private let fileURL: URL
    private var candidates: [String: (prompt: String, primitives: [CompiledWorkflowSkill.Primitive], count: Int)] = [:]
    private var skills: [CompiledWorkflowSkill] = []

    public init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            self.fileURL = appSupport.appendingPathComponent("Skydive/compiled_skills.json")
        }
        self.skills = Self.loadFromDisk(at: self.fileURL)
    }

    public func recordCandidate(
        prompt: String,
        actions: [DesktopAction],
        promoteImmediately: Bool = false
    ) {
        guard let distilled = Self.distill(actions: actions), !distilled.isEmpty else {
            return
        }
        let normalized = Self.normalizeTrigger(prompt)
        guard !normalized.isEmpty else { return }

        let existingCount = candidates[normalized]?.count ?? 0
        let newCount = existingCount + 1
        candidates[normalized] = (prompt: prompt, primitives: distilled, count: newCount)

        if promoteImmediately || newCount >= 2 {
            let slots = Self.extractSlots(from: distilled)
            if let idx = skills.firstIndex(where: { Self.normalizeTrigger($0.triggerPattern) == normalized }) {
                skills[idx].useCount = max(skills[idx].useCount + 1, newCount)
            } else {
                skills.append(CompiledWorkflowSkill(
                    triggerPattern: normalized,
                    slots: slots,
                    primitives: distilled,
                    useCount: newCount
                ))
            }
            saveToDisk()
        }
    }

    public func match(prompt: String) -> (skill: CompiledWorkflowSkill, resolvedActions: [DesktopAction])? {
        let normalizedPrompt = Self.normalizeTrigger(prompt)
        guard !normalizedPrompt.isEmpty else { return nil }

        var bestMatch: (skill: CompiledWorkflowSkill, score: Double)?
        for skill in skills {
            let score = Self.similarity(normalizedPrompt, Self.normalizeTrigger(skill.triggerPattern))
            if score >= 0.85 {
                if bestMatch == nil || score > bestMatch!.score {
                    bestMatch = (skill, score)
                }
            }
        }

        guard let best = bestMatch else { return nil }
        let extractedText = Self.extractLiteralSlotValue(from: prompt)
        let resolved = best.skill.primitives.map { primitive -> DesktopAction in
            switch primitive {
            case .focusApp(let name):
                return .focusApp(name: Self.substitute(name, text: extractedText))
            case .hotkey(let keys):
                return .hotkey(keys: keys)
            case .invokeMenu(let path):
                return .invokeMenu(path: path.map { Self.substitute($0, text: extractedText) })
            case .press(let key):
                return .press(key: key)
            case .clickLabel(let text, let button, let count):
                return .clickLabel(text: text, nearPoint: nil, button: button, count: count)
            case .typeInto(let targetText, let text, let submit):
                return .typeInto(targetText: targetText, nearPoint: nil, text: Self.substitute(text, text: extractedText), submit: submit)
            case .manageWindow(let op):
                return .manageWindow(op)
            case .sleep(let ms):
                return .sleep(milliseconds: ms)
            }
        }
        return (skill: best.skill, resolvedActions: resolved)
    }

    public func allSkills() -> [CompiledWorkflowSkill] {
        skills
    }

    public static func distill(actions: [DesktopAction]) -> [CompiledWorkflowSkill.Primitive]? {
        guard !actions.isEmpty else { return nil }
        var result: [CompiledWorkflowSkill.Primitive] = []
        result.reserveCapacity(actions.count)

        for action in actions {
            switch action {
            case .focusApp(let name):
                result.append(.focusApp(name: name))
            case .hotkey(let keys):
                result.append(.hotkey(keys: keys))
            case .invokeMenu(let path):
                result.append(.invokeMenu(path: path))
            case .press(let key):
                result.append(.press(key: key))
            case .clickLabel(let text, _, let button, let count):
                result.append(.clickLabel(text: text, button: button, count: count))
            case .typeInto(let targetText, _, let text, let submit):
                result.append(.typeInto(targetText: targetText, text: text, submit: submit))
            case .manageWindow(let op):
                result.append(.manageWindow(op))
            case .sleep(let ms):
                result.append(.sleep(milliseconds: ms))
            case .click, .clickElement, .move, .drag, .scroll, .text, .holdKey, .holdMouse,
                 .release, .symbolicHotKey, .manageApp, .openURL, .clipboard, .draw, .ink,
                 .clearAnnotations, .confirm, .cancelConfirmation, .task, .vfs, .stop,
                 .inspectRegion, .switchDisplay:
                // Reject raw ungrounded pixel clicks and non-deterministic actions.
                return nil
            }
        }
        return result
    }

    private static func extractSlots(from primitives: [CompiledWorkflowSkill.Primitive]) -> [String] {
        var slots: [String] = []
        for p in primitives {
            switch p {
            case .focusApp(let name) where name.contains("{{app}}"):
                if !slots.contains("app") { slots.append("app") }
            case .typeInto(_, let text, _) where text.contains("{{text}}"):
                if !slots.contains("text") { slots.append("text") }
            default:
                break
            }
        }
        return slots
    }

    private static func extractLiteralSlotValue(from prompt: String) -> String? {
        if let firstQuote = prompt.firstIndex(of: "\""),
           let secondQuote = prompt[prompt.index(after: firstQuote)...].firstIndex(of: "\"") {
            let value = String(prompt[prompt.index(after: firstQuote)..<secondQuote])
            if !value.isEmpty { return value }
        }
        return nil
    }

    private static func substitute(_ template: String, text: String?) -> String {
        guard let text, !text.isEmpty else { return template }
        return template.replacingOccurrences(of: "{{text}}", with: text)
    }

    private static func normalizeTrigger(_ prompt: String) -> String {
        prompt.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func similarity(_ a: String, _ b: String) -> Double {
        if a == b { return 1.0 }
        let setA = Set(a.split(separator: " "))
        let setB = Set(b.split(separator: " "))
        guard !setA.isEmpty || !setB.isEmpty else { return 0.0 }
        let intersection = setA.intersection(setB).count
        let union = setA.union(setB).count
        return Double(intersection) / Double(union)
    }

    private static func loadFromDisk(at fileURL: URL) -> [CompiledWorkflowSkill] {
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([CompiledWorkflowSkill].self, from: data) else {
            return []
        }
        return decoded
    }

    private func saveToDisk() {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(skills) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
