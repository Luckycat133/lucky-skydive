import CoreGraphics
import Foundation

/// Per-turn runtime context injected alongside each vision turn, mirroring Skydive's `PromptMetadata`.
///
/// Rendered as a compact `<turn_metadata>` block so the model can reason about the current time, where the
/// pointer is, which keys are physically held, what is already annotated on screen, and recent history,
/// without re-deriving any of it from pixels.
public struct PromptMetadata: Equatable, Sendable {
    public var displayTime: Date
    public var timeZone: TimeZone
    /// Pointer location in screenshot pixel space (the coordinate space the model acts in), if known.
    public var mousePosition: CGPoint?
    /// Modifier names currently held (synthetic or physical), e.g. `["cmd", "shift"]`.
    public var heldModifiers: [String]
    public var activeAnnotationCount: Int
    /// Pre-click review pause in milliseconds (`0` = clicks fire immediately).
    public var clickPacingMs: Int
    /// Most recent executed commands, oldest first.
    public var recentCommands: [String]
    public var sessionTurns: Int
    public var totalTokens: Int

    public init(
        displayTime: Date = Date(),
        timeZone: TimeZone = .current,
        mousePosition: CGPoint? = nil,
        heldModifiers: [String] = [],
        activeAnnotationCount: Int = 0,
        clickPacingMs: Int = 0,
        recentCommands: [String] = [],
        sessionTurns: Int = 0,
        totalTokens: Int = 0
    ) {
        self.displayTime = displayTime
        self.timeZone = timeZone
        self.mousePosition = mousePosition
        self.heldModifiers = heldModifiers
        self.activeAnnotationCount = max(0, activeAnnotationCount)
        self.clickPacingMs = max(0, clickPacingMs)
        self.recentCommands = recentCommands
        self.sessionTurns = max(0, sessionTurns)
        self.totalTokens = max(0, totalTokens)
    }

    /// Rendering limits that keep the block a few hundred bytes regardless of session length.
    public struct RenderLimits: Equatable, Sendable {
        public var maxRecentCommands: Int
        public var maxCommandLength: Int

        public init(maxRecentCommands: Int = 5, maxCommandLength: Int = 96) {
            self.maxRecentCommands = max(0, maxRecentCommands)
            self.maxCommandLength = max(8, maxCommandLength)
        }

        public static let standard = RenderLimits()
    }

    public func renderForPrompt(limits: RenderLimits = .standard) -> String {
        var lines: [String] = ["<turn_metadata>"]
        lines.append("time: \(Self.formatTime(displayTime, timeZone: timeZone))")

        if let mousePosition {
            lines.append("mouse: (\(Int(mousePosition.x.rounded())), \(Int(mousePosition.y.rounded()))) screenshot px")
        } else {
            lines.append("mouse: unknown")
        }

        let modifiers = Self.normalizedModifiers(heldModifiers)
        lines.append("held_modifiers: \(modifiers.isEmpty ? "none" : modifiers.joined(separator: "+"))")
        lines.append("annotations_on_screen: \(activeAnnotationCount)")
        lines.append("click_pacing: \(clickPacingMs == 0 ? "immediate" : "\(clickPacingMs) ms review pause")")

        let commands = recentCommands
            .map { Self.singleLine($0, maxLength: limits.maxCommandLength) }
            .filter { !$0.isEmpty }
            .suffix(limits.maxRecentCommands)
        if commands.isEmpty {
            lines.append("recent_commands: none")
        } else {
            lines.append("recent_commands:")
            for (i, cmd) in commands.enumerated() {
                lines.append("  \(i + 1). \(cmd)")
            }
        }

        lines.append("session: turn \(sessionTurns) · \(Self.formatTokens(totalTokens)) tokens")
        lines.append("</turn_metadata>")
        return lines.joined(separator: "\n")
    }

    // MARK: Formatting helpers

    static func formatTime(_ date: Date, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "EEE yyyy-MM-dd HH:mm:ss"
        let abbreviation = timeZone.abbreviation(for: date) ?? timeZone.identifier
        return "\(formatter.string(from: date)) \(abbreviation)"
    }

    static func formatTokens(_ tokens: Int) -> String {
        switch tokens {
        case ..<1_000:
            return "\(tokens)"
        case ..<1_000_000:
            return String(format: "%.1fk", Double(tokens) / 1_000)
        default:
            return String(format: "%.2fM", Double(tokens) / 1_000_000)
        }
    }

    /// Canonical order and spelling for modifier names, deduplicated.
    static func normalizedModifiers(_ raw: [String]) -> [String] {
        let aliases: [String: String] = [
            "command": "cmd", "cmd": "cmd", "⌘": "cmd",
            "shift": "shift", "⇧": "shift",
            "option": "opt", "opt": "opt", "alt": "opt", "⌥": "opt",
            "control": "ctrl", "ctrl": "ctrl", "⌃": "ctrl",
            "fn": "fn", "function": "fn",
            "capslock": "capslock", "caps": "capslock"
        ]
        let order = ["ctrl", "opt", "shift", "cmd", "fn", "capslock"]
        var seen = Set<String>()
        var extras: [String] = []
        for name in raw {
            let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !key.isEmpty else { continue }
            let canonical = aliases[key] ?? key
            if seen.insert(canonical).inserted, !order.contains(canonical) {
                extras.append(canonical)
            }
        }
        return order.filter { seen.contains($0) } + extras
    }

    static func singleLine(_ text: String, maxLength: Int) -> String {
        let collapsed = text
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard collapsed.count > maxLength else { return collapsed }
        return String(collapsed.prefix(maxLength - 1)) + "…"
    }
}

/// Thread-safe accumulator that records per-session history and produces a `PromptMetadata`
/// snapshot for each outgoing vision turn.
public final class PromptMetadataBuilder: @unchecked Sendable {
    private let lock = NSLock()
    private let historyCapacity: Int
    private var commands: [String] = []
    private var turns = 0
    private var tokens = 0

    public init(historyCapacity: Int = 12) {
        self.historyCapacity = max(1, historyCapacity)
    }

    public func recordCommand(_ command: String) {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        lock.withLock {
            commands.append(trimmed)
            if commands.count > historyCapacity {
                commands.removeFirst(commands.count - historyCapacity)
            }
        }
    }

    /// Marks the start of a new model turn.
    public func beginTurn() {
        lock.withLock { turns += 1 }
    }

    public func addTokens(_ count: Int) {
        guard count > 0 else { return }
        lock.withLock { tokens += count }
    }

    public func reset() {
        lock.withLock {
            commands.removeAll()
            turns = 0
            tokens = 0
        }
    }

    public func snapshot(
        displayTime: Date = Date(),
        timeZone: TimeZone = .current,
        mousePosition: CGPoint?,
        heldModifiers: [String],
        activeAnnotationCount: Int,
        clickPacingMs: Int
    ) -> PromptMetadata {
        lock.withLock {
            PromptMetadata(
                displayTime: displayTime,
                timeZone: timeZone,
                mousePosition: mousePosition,
                heldModifiers: heldModifiers,
                activeAnnotationCount: activeAnnotationCount,
                clickPacingMs: clickPacingMs,
                recentCommands: commands,
                sessionTurns: turns,
                totalTokens: tokens
            )
        }
    }
}
