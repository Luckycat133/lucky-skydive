import Foundation

/// One step of a guarded synthetic keystream produced by `PeriodSubstitutionGuard`.
public enum GuardedKeystroke: Equatable, Sendable {
    /// Post as a single Unicode keyboard event (always ≤ `PeriodSubstitutionGuard.maxUnicodeEventLength` UTF-16 units).
    case text(String)
    /// Tap a named key (`"return"`, `"tab"`) through the normal key-code path.
    case key(String)
    /// Wait before posting the next step.
    case pause(milliseconds: Int)
}

/// Guards Skydive's synthetic typing against macOS's "double-space inserts a period" text substitution
/// (`NSAutomaticPeriodSubstitutionEnabled`) without ever mutating the user's global defaults.
///
/// AppKit text views apply the substitution when a lone space keystroke is inserted right after another
/// space that follows a word character. The guard neutralizes the trigger inside the synthetic keystream:
///
/// - `.coalesce` (default): consecutive spaces after a word character are posted as one multi-character
///   Unicode event, so the text system receives `"  "` in a single insertion instead of two lone-space
///   keystrokes. When the first space of a pair was already sent by an earlier `plan` call in the same
///   session, coalescing is impossible, so the guard falls back to a pause.
/// - `.spacingDelay(milliseconds:)`: every risky follow-up space is preceded by a pause, which pushes it
///   outside the rapid double-tap window.
///
/// The type is thread-safe. Session state (the trailing characters of the previous chunk) lets the guard
/// spot risky pairs that straddle two `type` actions; `endSession()` restores the clean initial state.
public final class PeriodSubstitutionGuard: @unchecked Sendable {
    public enum Strategy: Equatable, Sendable {
        case coalesce
        case spacingDelay(milliseconds: Int)
    }

    /// `CGEvent.keyboardSetUnicodeString` silently truncates long payloads; stay well below the limit.
    public static let maxUnicodeEventLength = 20
    /// Gap within which macOS treats two space keystrokes as a rapid double-tap.
    public static let defaultTriggerWindow: TimeInterval = 0.65

    public let strategy: Strategy
    public let triggerWindow: TimeInterval

    private let lock = NSLock()
    private let clock: @Sendable () -> TimeInterval
    private let substitutionEnabled: @Sendable () -> Bool

    private var sessionActive = false
    private var trailingSpaceCount = 0
    private var lastNonSpaceCharacter: Character?
    private var lastEmitTime: TimeInterval?
    private var guardedPairCount = 0

    /// - Parameters:
    ///   - strategy: how risky space pairs are neutralized.
    ///   - triggerWindow: cross-chunk window after which a trailing space is considered stale.
    ///   - substitutionEnabled: read-only probe of the user's setting; the guard is a no-op when it returns `false`.
    ///   - clock: monotonic time source in seconds (injectable for tests).
    public init(
        strategy: Strategy = .coalesce,
        triggerWindow: TimeInterval = PeriodSubstitutionGuard.defaultTriggerWindow,
        substitutionEnabled: @escaping @Sendable () -> Bool = { PeriodSubstitutionGuard.systemSubstitutionEnabled() },
        clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.strategy = strategy
        self.triggerWindow = max(0, triggerWindow)
        self.substitutionEnabled = substitutionEnabled
        self.clock = clock
    }

    /// Reads (never writes) `NSAutomaticPeriodSubstitutionEnabled`. macOS treats a missing key as enabled.
    public static func systemSubstitutionEnabled(defaults: UserDefaults = .standard) -> Bool {
        guard defaults.object(forKey: "NSAutomaticPeriodSubstitutionEnabled") != nil else { return true }
        return defaults.bool(forKey: "NSAutomaticPeriodSubstitutionEnabled")
    }

    // MARK: Session lifecycle

    public var isSessionActive: Bool {
        lock.withLock { sessionActive }
    }

    /// Number of risky double-space pairs neutralized since the session began.
    public var guardedPairs: Int {
        lock.withLock { guardedPairCount }
    }

    public func beginSession() {
        lock.withLock {
            resetLocked()
            sessionActive = true
        }
    }

    /// Ends the typing session (task end, emergency stop, or held-input release) and clears all state.
    public func endSession() {
        lock.withLock {
            resetLocked()
            sessionActive = false
        }
    }

    // MARK: Planning

    /// Converts `text` into a guarded keystream. Calls inside an active session carry trailing-space state
    /// across chunks; calls outside a session are planned independently.
    public func plan(for text: String) -> [GuardedKeystroke] {
        lock.withLock {
            let now = clock()
            if !sessionActive {
                resetLocked()
            } else if let last = lastEmitTime, now - last > triggerWindow {
                // The previous chunk's tail is stale; it can no longer pair with new spaces.
                trailingSpaceCount = 0
                lastNonSpaceCharacter = nil
            }

            let steps = planLocked(text, guarding: substitutionEnabled())
            if !text.isEmpty { lastEmitTime = now }
            if !sessionActive { resetLocked() }
            return steps
        }
    }

    /// Updates the emission timestamp after synthetic typing finishes posting events so long
    /// chunks do not expire the cross-chunk staleness window mid-typing.
    public func noteEmitted() {
        lock.withLock {
            guard sessionActive else { return }
            lastEmitTime = clock()
        }
    }

    // MARK: Internals

    private func resetLocked() {
        trailingSpaceCount = 0
        lastNonSpaceCharacter = nil
        lastEmitTime = nil
        guardedPairCount = 0
    }

    private static func isTriggerEligible(_ character: Character?) -> Bool {
        guard let character else { return false }
        return character.isLetter || character.isNumber
    }

    private func planLocked(_ text: String, guarding: Bool) -> [GuardedKeystroke] {
        var steps: [GuardedKeystroke] = []
        var pendingSpaces = 0
        var lastNonSpace: Character? = lastNonSpaceCharacter
        var carriedSpaces = trailingSpaceCount

        func flushSpaces() {
            guard pendingSpaces > 0 else { return }
            let risky = guarding && Self.isTriggerEligible(lastNonSpace)

            if risky && carriedSpaces > 0 {
                // The first space of the pair went out in an earlier chunk: wait out the trigger window.
                steps.append(.pause(milliseconds: pauseMilliseconds))
                guardedPairCount += 1
            }

            if !risky || (pendingSpaces == 1) {
                for _ in 0..<pendingSpaces { steps.append(.text(" ")) }
            } else {
                switch strategy {
                case .coalesce:
                    var remaining = pendingSpaces
                    while remaining > 0 {
                        let n = min(remaining, Self.maxUnicodeEventLength)
                        steps.append(.text(String(repeating: " ", count: n)))
                        remaining -= n
                    }
                    guardedPairCount += 1
                case .spacingDelay(let ms):
                    steps.append(.text(" "))
                    for _ in 1..<pendingSpaces {
                        steps.append(.pause(milliseconds: max(0, ms)))
                        steps.append(.text(" "))
                    }
                    guardedPairCount += pendingSpaces - 1
                }
            }
            carriedSpaces += pendingSpaces
            pendingSpaces = 0
        }

        for character in text {
            switch character {
            case " ":
                pendingSpaces += 1
            case "\n", "\r\n", "\r":
                flushSpaces()
                steps.append(.key("return"))
                lastNonSpace = nil
                carriedSpaces = 0
            case "\t":
                flushSpaces()
                steps.append(.key("tab"))
                lastNonSpace = nil
                carriedSpaces = 0
            default:
                flushSpaces()
                steps.append(.text(String(character)))
                lastNonSpace = character
                carriedSpaces = 0
            }
        }

        flushSpaces()

        trailingSpaceCount = carriedSpaces
        lastNonSpaceCharacter = lastNonSpace
        return steps
    }

    private var pauseMilliseconds: Int {
        switch strategy {
        case .coalesce:
            return Int((triggerWindow * 1000).rounded(.up))
        case .spacingDelay(let ms):
            return max(0, ms)
        }
    }
}
