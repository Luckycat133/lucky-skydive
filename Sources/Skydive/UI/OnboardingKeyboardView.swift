import AppKit
import Carbon
import Observation
import SkydiveSupport
import SwiftUI

// MARK: - Physical Keyboard Tracker

/// Tracks physical key state inside the app via an `NSEvent` local monitor so the
/// onboarding keyboard can light up keys in real time and verify the practice shortcuts.
@MainActor
@Observable
final class OnboardingKeyboardTracker {
    /// Virtual key codes currently held down.
    private(set) var pressed: Set<UInt16> = []
    /// Keys briefly flashed (e.g. a shortcut swallowed by the Carbon hot key before we saw it).
    private(set) var flashed: Set<UInt16> = []
    private(set) var capsLockOn: Bool = NSEvent.modifierFlags.contains(.capsLock)
    private(set) var lastKeyName: String = ""

    private(set) var launcherTestPassed = false
    private(set) var stopTestPassed = false
    /// 0, 1 or 2 — escape taps counted inside the double-tap window.
    private(set) var escapeTapCount = 0

    var target: GlobalShortcut = .defaultLauncher

    /// The window hosting the onboarding keyboard. Key events from any other window
    /// (launcher panel, settings, practice lab…) are passed through untouched.
    @ObservationIgnored weak var hostWindow: NSWindow?

    /// Monitor/observer tokens live in a nonisolated box so both `stop()` and `deinit`
    /// can always tear them down without touching main-actor state.
    @ObservationIgnored private let tokens = EventMonitorTokens()
    @ObservationIgnored private var lastEscapeAt: Date?
    @ObservationIgnored private var lastTargetModifiersAt: Date?
    @ObservationIgnored private var escapeResetWork: DispatchWorkItem?

    static let doubleEscapeWindow: TimeInterval = 0.6

    /// Device-dependent modifier masks (IOKit `NX_DEVICE*KEYMASK`) so left/right keys light independently.
    private static let modifierDeviceMasks: [UInt16: UInt] = [
        UInt16(kVK_Shift): 0x0000_0002,
        UInt16(kVK_RightShift): 0x0000_0004,
        UInt16(kVK_Control): 0x0000_0001,
        UInt16(kVK_RightControl): 0x0000_2000,
        UInt16(kVK_Option): 0x0000_0020,
        UInt16(kVK_RightOption): 0x0000_0040,
        UInt16(kVK_Command): 0x0000_0008,
        UInt16(kVK_RightCommand): 0x0000_0010
    ]

    var allTestsPassed: Bool { launcherTestPassed && stopTestPassed }

    func isLit(_ keyCode: UInt16) -> Bool {
        pressed.contains(keyCode) || flashed.contains(keyCode)
    }

    /// Key codes making up the launcher shortcut (both left/right variants of each modifier).
    var launcherTargetKeys: Set<UInt16> {
        var keys: Set<UInt16> = [UInt16(target.keyCode)]
        let m = target.modifiers
        if m & UInt32(optionKey) != 0 { keys.formUnion([UInt16(kVK_Option), UInt16(kVK_RightOption)]) }
        if m & UInt32(cmdKey) != 0 { keys.formUnion([UInt16(kVK_Command), UInt16(kVK_RightCommand)]) }
        if m & UInt32(shiftKey) != 0 { keys.formUnion([UInt16(kVK_Shift), UInt16(kVK_RightShift)]) }
        if m & UInt32(controlKey) != 0 { keys.formUnion([UInt16(kVK_Control), UInt16(kVK_RightControl)]) }
        return keys
    }

    deinit {
        // Safety net: if the view vanished without `onDisappear` (window torn down), never
        // leave an app-wide monitor behind. `tokens` is nonisolated, so this is safe off-main.
        tokens.removeAll()
        escapeResetWork?.cancel()
    }

    func start() {
        guard !tokens.isInstalled else { return }
        capsLockOn = NSEvent.modifierFlags.contains(.capsLock)
        let monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            let swallow = MainActor.assumeIsolated { self?.handle(event) ?? false }
            return swallow ? nil : event
        }
        let observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.pressed.removeAll() }
        }
        tokens.install(monitor: monitor, observer: observer)
    }

    func stop() {
        tokens.removeAll()
        escapeResetWork?.cancel()
        escapeResetWork = nil
        pressed.removeAll()
    }

    func resetTests() {
        launcherTestPassed = false
        stopTestPassed = false
        escapeTapCount = 0
        lastEscapeAt = nil
    }

    /// Called when the launcher composer toggles. The Carbon hot key consumes Option+Space before the
    /// local monitor sees it, so a toggle while the target modifiers are held counts as a pass.
    func noteLauncherToggled() {
        let heldNow = GlobalShortcut.carbonModifiers(from: NSEvent.modifierFlags) == target.modifiers
        let heldRecently = lastTargetModifiersAt.map { Date().timeIntervalSince($0) < 1.2 } ?? false
        guard heldNow || heldRecently else { return }
        markLauncherPassed()
    }

    // MARK: Event handling

    /// Returns `true` to swallow the event. Only the practice keys (Escape and the exact launcher
    /// shortcut) are ever swallowed, and only inside the key onboarding window with no text field
    /// focused — everything else (⌘Q, ⌘W, ⌘,, Tab, Return, other windows) always passes through.
    private func handle(_ event: NSEvent) -> Bool {
        // Ignore events destined for any window other than the onboarding host.
        guard let host = hostWindow, event.window === host else { return false }

        switch event.type {
        case .flagsChanged:
            handleFlagsChanged(event)
            return false

        case .keyDown:
            let code = event.keyCode
            pressed.insert(code)
            lastKeyName = GlobalShortcut.keyName(for: UInt32(code))

            let isLauncherShortcut = code == UInt16(target.keyCode)
                && GlobalShortcut.carbonModifiers(from: event.modifierFlags) == target.modifiers
            let isEscape = code == UInt16(kVK_Escape)

            if !event.isARepeat {
                if isLauncherShortcut { markLauncherPassed() }
                if isEscape { registerEscapeTap() }
            }
            return Self.shouldSwallow(
                event,
                isLauncherShortcut: isLauncherShortcut,
                isEscape: isEscape,
                host: host
            )

        case .keyUp:
            pressed.remove(event.keyCode)
            return false

        default:
            return false
        }
    }

    private static let passThroughKeyCodes: Set<UInt16> = [
        UInt16(kVK_Tab), UInt16(kVK_Return), UInt16(kVK_ANSI_KeypadEnter)
    ]

    private static func shouldSwallow(
        _ event: NSEvent,
        isLauncherShortcut: Bool,
        isEscape: Bool,
        host: NSWindow
    ) -> Bool {
        guard host.isKeyWindow, !isTextInputFocused(host) else { return false }
        if passThroughKeyCodes.contains(event.keyCode) { return false }
        // Command/Control combos (⌘Q, ⌘W, ⌘,, ⌃-anything) belong to the app/menu unless
        // they are exactly the configured launcher shortcut.
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if !flags.isDisjoint(with: [.command, .control]) { return isLauncherShortcut }
        return isEscape || isLauncherShortcut
    }

    private func handleFlagsChanged(_ event: NSEvent) {
        let code = event.keyCode
        let raw = event.modifierFlags.rawValue

        if code == UInt16(kVK_CapsLock) {
            capsLockOn = event.modifierFlags.contains(.capsLock)
            flash([code])
            lastKeyName = "Caps Lock"
            return
        }

        let isDown: Bool
        if let mask = Self.modifierDeviceMasks[code] {
            isDown = raw & mask != 0
        } else if code == UInt16(kVK_Function) {
            isDown = event.modifierFlags.contains(.function)
        } else {
            return
        }

        if isDown {
            pressed.insert(code)
            lastKeyName = GlobalShortcut.keyName(for: UInt32(code))
        } else {
            pressed.remove(code)
        }

        if target.modifiers != 0,
           GlobalShortcut.carbonModifiers(from: event.modifierFlags) == target.modifiers {
            lastTargetModifiersAt = Date()
        }
    }

    private func registerEscapeTap() {
        let now = Date()
        if let last = lastEscapeAt, now.timeIntervalSince(last) <= Self.doubleEscapeWindow {
            escapeTapCount = 2
            stopTestPassed = true
            lastEscapeAt = nil
        } else {
            escapeTapCount = 1
            lastEscapeAt = now
        }

        escapeResetWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.escapeTapCount == 1 else { return }
                self.escapeTapCount = 0
            }
        }
        escapeResetWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.doubleEscapeWindow + 0.05, execute: work)
    }

    private func markLauncherPassed() {
        launcherTestPassed = true
        let leftModifiers: Set<UInt16> = [
            UInt16(kVK_Option), UInt16(kVK_Command), UInt16(kVK_Shift), UInt16(kVK_Control)
        ]
        flash(launcherTargetKeys.filter { $0 == UInt16(target.keyCode) || leftModifiers.contains($0) })
    }

    private func flash(_ codes: Set<UInt16>) {
        flashed.formUnion(codes)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) { [weak self] in
            MainActor.assumeIsolated { self?.flashed.subtract(codes) }
        }
    }

    private static func isTextInputFocused(_ window: NSWindow?) -> Bool {
        guard let responder = window?.firstResponder else { return false }
        return responder is NSText || responder is NSTextView || responder is NSTextField
    }
}

/// Holds the `NSEvent` monitor and notification observer tokens outside main-actor isolation so
/// `OnboardingKeyboardTracker.deinit` can always remove them.
private final class EventMonitorTokens: @unchecked Sendable {
    private let lock = NSLock()
    private var monitor: Any?
    private var observer: NSObjectProtocol?

    var isInstalled: Bool {
        lock.lock(); defer { lock.unlock() }
        return monitor != nil
    }

    func install(monitor: Any?, observer: NSObjectProtocol) {
        lock.lock(); defer { lock.unlock() }
        self.monitor = monitor
        self.observer = observer
    }

    func removeAll() {
        lock.lock()
        let monitor = self.monitor
        let observer = self.observer
        self.monitor = nil
        self.observer = nil
        lock.unlock()

        if let observer { NotificationCenter.default.removeObserver(observer) }
        guard let monitor else { return }
        if Thread.isMainThread {
            NSEvent.removeMonitor(monitor)
        } else {
            let token = UncheckedToken(value: monitor)
            DispatchQueue.main.async { NSEvent.removeMonitor(token.value) }
        }
    }

    private struct UncheckedToken: @unchecked Sendable { let value: Any }
}

/// Reports the `NSWindow` hosting a SwiftUI view so the tracker can scope its key monitor to it.
private struct HostWindowReader: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = WindowObservingView()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? WindowObservingView)?.onWindow = onWindow
    }

    private final class WindowObservingView: NSView {
        var onWindow: ((NSWindow?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindow?(window)
        }
    }
}

// MARK: - Keyboard Layout Model

private struct KeySpec: Identifiable {
    enum Kind { case regular, modifier, function, arrowStack }

    let id: String
    let code: UInt16
    let label: String
    var sublabel: String? = nil
    var width: CGFloat = 1
    var kind: Kind = .regular
    var align: Alignment = .center
    /// For `.arrowStack`, the lower key's code.
    var secondaryCode: UInt16 = 0
    var secondaryLabel: String = ""

    init(_ code: Int, _ label: String, sub: String? = nil, w: CGFloat = 1, kind: Kind = .regular, align: Alignment = .center) {
        self.code = code < 0 ? UInt16.max : UInt16(code)
        self.label = label
        self.sublabel = sub
        self.width = w
        self.kind = kind
        self.align = align
        self.id = "\(code)-\(label)"
    }

    static func arrows(up: Int, down: Int) -> KeySpec {
        var spec = KeySpec(up, "▲", kind: .arrowStack)
        spec.secondaryCode = UInt16(down)
        spec.secondaryLabel = "▼"
        return spec
    }
}

private enum MacKeyboardLayout {
    static let rows: [[KeySpec]] = [
        [
            KeySpec(kVK_Escape, "esc", w: 1.5, kind: .function, align: .bottomLeading),
            KeySpec(kVK_F1, "F1", kind: .function), KeySpec(kVK_F2, "F2", kind: .function),
            KeySpec(kVK_F3, "F3", kind: .function), KeySpec(kVK_F4, "F4", kind: .function),
            KeySpec(kVK_F5, "F5", kind: .function), KeySpec(kVK_F6, "F6", kind: .function),
            KeySpec(kVK_F7, "F7", kind: .function), KeySpec(kVK_F8, "F8", kind: .function),
            KeySpec(kVK_F9, "F9", kind: .function), KeySpec(kVK_F10, "F10", kind: .function),
            KeySpec(kVK_F11, "F11", kind: .function), KeySpec(kVK_F12, "F12", kind: .function),
            KeySpec(-1, "", kind: .function)
        ],
        [
            KeySpec(kVK_ANSI_Grave, "`"), KeySpec(kVK_ANSI_1, "1"), KeySpec(kVK_ANSI_2, "2"),
            KeySpec(kVK_ANSI_3, "3"), KeySpec(kVK_ANSI_4, "4"), KeySpec(kVK_ANSI_5, "5"),
            KeySpec(kVK_ANSI_6, "6"), KeySpec(kVK_ANSI_7, "7"), KeySpec(kVK_ANSI_8, "8"),
            KeySpec(kVK_ANSI_9, "9"), KeySpec(kVK_ANSI_0, "0"), KeySpec(kVK_ANSI_Minus, "-"),
            KeySpec(kVK_ANSI_Equal, "="),
            KeySpec(kVK_Delete, "delete", w: 1.5, kind: .modifier, align: .bottomTrailing)
        ],
        [
            KeySpec(kVK_Tab, "tab", w: 1.5, kind: .modifier, align: .bottomLeading),
            KeySpec(kVK_ANSI_Q, "Q"), KeySpec(kVK_ANSI_W, "W"), KeySpec(kVK_ANSI_E, "E"),
            KeySpec(kVK_ANSI_R, "R"), KeySpec(kVK_ANSI_T, "T"), KeySpec(kVK_ANSI_Y, "Y"),
            KeySpec(kVK_ANSI_U, "U"), KeySpec(kVK_ANSI_I, "I"), KeySpec(kVK_ANSI_O, "O"),
            KeySpec(kVK_ANSI_P, "P"), KeySpec(kVK_ANSI_LeftBracket, "["),
            KeySpec(kVK_ANSI_RightBracket, "]"), KeySpec(kVK_ANSI_Backslash, "\\")
        ],
        [
            KeySpec(kVK_CapsLock, "caps lock", w: 1.75, kind: .modifier, align: .bottomLeading),
            KeySpec(kVK_ANSI_A, "A"), KeySpec(kVK_ANSI_S, "S"), KeySpec(kVK_ANSI_D, "D"),
            KeySpec(kVK_ANSI_F, "F"), KeySpec(kVK_ANSI_G, "G"), KeySpec(kVK_ANSI_H, "H"),
            KeySpec(kVK_ANSI_J, "J"), KeySpec(kVK_ANSI_K, "K"), KeySpec(kVK_ANSI_L, "L"),
            KeySpec(kVK_ANSI_Semicolon, ";"), KeySpec(kVK_ANSI_Quote, "'"),
            KeySpec(kVK_Return, "return", w: 1.75, kind: .modifier, align: .bottomTrailing)
        ],
        [
            KeySpec(kVK_Shift, "shift", w: 2.25, kind: .modifier, align: .bottomLeading),
            KeySpec(kVK_ANSI_Z, "Z"), KeySpec(kVK_ANSI_X, "X"), KeySpec(kVK_ANSI_C, "C"),
            KeySpec(kVK_ANSI_V, "V"), KeySpec(kVK_ANSI_B, "B"), KeySpec(kVK_ANSI_N, "N"),
            KeySpec(kVK_ANSI_M, "M"), KeySpec(kVK_ANSI_Comma, ","), KeySpec(kVK_ANSI_Period, "."),
            KeySpec(kVK_ANSI_Slash, "/"),
            KeySpec(kVK_RightShift, "shift", w: 2.25, kind: .modifier, align: .bottomTrailing)
        ],
        [
            KeySpec(kVK_Function, "fn", sub: "🌐", kind: .modifier, align: .bottomLeading),
            KeySpec(kVK_Control, "⌃", sub: "control", kind: .modifier),
            KeySpec(kVK_Option, "⌥", sub: "option", kind: .modifier),
            KeySpec(kVK_Command, "⌘", sub: "command", w: 1.25, kind: .modifier),
            KeySpec(kVK_Space, "", w: 5),
            KeySpec(kVK_RightCommand, "⌘", sub: "command", w: 1.25, kind: .modifier),
            KeySpec(kVK_RightOption, "⌥", sub: "option", kind: .modifier),
            KeySpec(kVK_LeftArrow, "◀"),
            .arrows(up: kVK_UpArrow, down: kVK_DownArrow),
            KeySpec(kVK_RightArrow, "▶")
        ]
    ]
}

// MARK: - Onboarding Keyboard View

/// Interactive macOS keyboard used by the onboarding `.shortcut` step. Physical key presses
/// illuminate in real time; the launcher shortcut and double-Escape are highlighted as practice targets.
struct OnboardingKeyboardView: View {
    var launcherShortcut: GlobalShortcut
    /// Mirrors `DesktopSession.isComposerVisible` so hot-key-consumed shortcuts still register.
    var composerVisible: Bool
    var onTestsChanged: ((_ launcherPassed: Bool, _ stopPassed: Bool) -> Void)? = nil

    @State private var tracker = OnboardingKeyboardTracker()

    private let unit: CGFloat = 31
    private let gap: CGFloat = 4

    var body: some View {
        VStack(spacing: 14) {
            keyboardDeck

            HStack(spacing: 10) {
                ShortcutTestChip(
                    title: "Summon",
                    keys: launcherShortcut.displayString.replacingOccurrences(of: "Space", with: " Space"),
                    hint: "Press \(launcherShortcut.displayString)",
                    passed: tracker.launcherTestPassed,
                    progress: nil
                )
                ShortcutTestChip(
                    title: "Hard Stop",
                    keys: "esc  esc",
                    hint: "Tap Escape twice quickly",
                    passed: tracker.stopTestPassed,
                    progress: tracker.stopTestPassed ? nil : tracker.escapeTapCount
                )
                if tracker.launcherTestPassed || tracker.stopTestPassed {
                    Button {
                        tracker.resetTests()
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 12, weight: .semibold))
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white.opacity(0.75))
                    .background(Circle().fill(Color.white.opacity(0.12)))
                    .help("Reset shortcut tests")
                }
            }
        }
        .background(HostWindowReader { tracker.hostWindow = $0 })
        .onAppear {
            tracker.target = launcherShortcut
            tracker.start()
        }
        .onDisappear { tracker.stop() }
        .onChange(of: launcherShortcut) { _, newValue in tracker.target = newValue }
        .onChange(of: composerVisible) { _, _ in tracker.noteLauncherToggled() }
        .onChange(of: tracker.launcherTestPassed) { _, _ in reportProgress() }
        .onChange(of: tracker.stopTestPassed) { _, _ in reportProgress() }
    }

    private func reportProgress() {
        onTestsChanged?(tracker.launcherTestPassed, tracker.stopTestPassed)
    }

    private var keyboardDeck: some View {
        let launcherKeys = tracker.launcherTargetKeys
        return VStack(spacing: gap) {
            ForEach(Array(MacKeyboardLayout.rows.enumerated()), id: \.offset) { index, row in
                HStack(spacing: gap) {
                    ForEach(row) { spec in
                        keyView(spec, launcherKeys: launcherKeys)
                            .frame(width: spec.width * unit - gap, height: index == 0 ? 20 : unit - 2)
                    }
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(white: 0.16).opacity(0.85), Color(white: 0.07).opacity(0.9)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
        )
        .overlay(alignment: .topTrailing) {
            if !tracker.lastKeyName.isEmpty {
                Text(tracker.lastKeyName)
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.7))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.black.opacity(0.45)))
                    .offset(x: -8, y: -18)
                    .transition(.opacity)
            }
        }
        .shadow(color: .black.opacity(0.35), radius: 14, y: 8)
    }

    @ViewBuilder
    private func keyView(_ spec: KeySpec, launcherKeys: Set<UInt16>) -> some View {
        if spec.kind == .arrowStack {
            VStack(spacing: 2) {
                ReactiveKey(
                    label: spec.label, sublabel: nil, align: .center, isFunctionRow: false,
                    lit: tracker.isLit(spec.code), target: .none, compact: true
                )
                ReactiveKey(
                    label: spec.secondaryLabel, sublabel: nil, align: .center, isFunctionRow: false,
                    lit: tracker.isLit(spec.secondaryCode), target: .none, compact: true
                )
            }
        } else if spec.label.isEmpty && spec.code == UInt16.max {
            // Touch ID placeholder
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(Color.white.opacity(0.06))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 1).padding(4))
        } else {
            ReactiveKey(
                label: spec.code == UInt16(kVK_Space) ? (launcherKeys.contains(spec.code) ? "space" : "") : spec.label,
                sublabel: spec.sublabel,
                align: spec.align,
                isFunctionRow: spec.kind == .function,
                lit: tracker.isLit(spec.code),
                target: targetRole(for: spec.code, launcherKeys: launcherKeys),
                compact: false
            )
            .overlay(alignment: .topLeading) {
                if spec.code == UInt16(kVK_CapsLock) {
                    CapsLockLight(isOn: tracker.capsLockOn)
                        .padding(5)
                }
            }
        }
    }

    private func targetRole(for code: UInt16, launcherKeys: Set<UInt16>) -> ReactiveKey.TargetRole {
        if code == UInt16(kVK_Escape) {
            return tracker.stopTestPassed ? .completed : .stop
        }
        // Only highlight the left-hand modifier as the practice target to keep the hint crisp.
        let rightModifiers: Set<UInt16> = [
            UInt16(kVK_RightOption), UInt16(kVK_RightCommand), UInt16(kVK_RightShift), UInt16(kVK_RightControl)
        ]
        if launcherKeys.contains(code) && !rightModifiers.contains(code) {
            return tracker.launcherTestPassed ? .completed : .launcher
        }
        return .none
    }
}

// MARK: - Reactive Key

struct ReactiveKey: View {
    enum TargetRole { case none, launcher, stop, completed }

    let label: String
    let sublabel: String?
    let align: Alignment
    let isFunctionRow: Bool
    let lit: Bool
    let target: TargetRole
    let compact: Bool

    @State private var pulse = false

    private static let skyBlue = Color(red: 53 / 255, green: 102 / 255, blue: 240 / 255)
    private static let amber = Color(red: 1.0, green: 0.74, blue: 0.32)
    private static let mint = Color(red: 0.36, green: 0.86, blue: 0.58)

    private var accent: Color? {
        switch target {
        case .none: return nil
        case .launcher: return Self.skyBlue
        case .stop: return Self.amber
        case .completed: return Self.mint
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: compact ? 3 : 5.5, style: .continuous)
        ZStack(alignment: align) {
            shape.fill(fill)
            shape.fill(
                LinearGradient(
                    colors: [Color.white.opacity(lit ? 0.0 : 0.10), Color.clear],
                    startPoint: .top,
                    endPoint: .center
                )
            )
            labelStack
                .padding(.horizontal, align == .center ? 0 : 5)
                .padding(.vertical, align == .center ? 0 : 3)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: align)
        }
        .overlay(
            shape.strokeBorder(borderColor, lineWidth: target == .none ? 0.6 : 1.4)
        )
        .shadow(color: (lit ? (accent ?? Self.skyBlue) : .clear).opacity(0.75), radius: lit ? 7 : 0)
        .shadow(color: (accent ?? .clear).opacity(pulse && !lit && target != .completed ? 0.55 : 0.0), radius: 6)
        .scaleEffect(lit ? 0.93 : 1.0)
        .offset(y: lit ? 1 : 0)
        .animation(.spring(response: 0.16, dampingFraction: 0.6), value: lit)
        .onAppear {
            guard target == .launcher || target == .stop else { return }
            withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) { pulse = true }
        }
    }

    private var fill: Color {
        if lit { return (accent ?? Self.skyBlue).opacity(0.85) }
        if let accent { return accent.opacity(target == .completed ? 0.30 : 0.22) }
        return Color.white.opacity(isFunctionRow ? 0.07 : 0.11)
    }

    private var borderColor: Color {
        if let accent { return accent.opacity(pulse || target == .completed ? 0.95 : 0.55) }
        return Color.white.opacity(lit ? 0.6 : 0.14)
    }

    @ViewBuilder
    private var labelStack: some View {
        let fg: Color = lit ? .white : (accent != nil ? .white : .white.opacity(0.78))
        if let sublabel {
            VStack(spacing: 0) {
                Text(label).font(.system(size: 11, weight: .semibold))
                Text(sublabel).font(.system(size: 7, weight: .medium)).opacity(0.8)
            }
            .foregroundStyle(fg)
        } else {
            Text(label)
                .font(.system(
                    size: compact ? 6.5 : (isFunctionRow ? 8.5 : (label.count > 1 ? 8.5 : 12)),
                    weight: .medium,
                    design: label.count > 1 ? .default : .rounded
                ))
                .foregroundStyle(fg)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
    }
}

// MARK: - Caps Lock Light

struct CapsLockLight: View {
    let isOn: Bool

    var body: some View {
        Circle()
            .fill(isOn ? Color(red: 0.35, green: 0.95, blue: 0.45) : Color.white.opacity(0.18))
            .frame(width: 4, height: 4)
            .shadow(color: isOn ? Color.green.opacity(0.9) : .clear, radius: 3)
            .animation(.easeInOut(duration: 0.15), value: isOn)
    }
}

// MARK: - Shortcut Test Chip

private struct ShortcutTestChip: View {
    let title: String
    let keys: String
    let hint: String
    let passed: Bool
    /// Escape tap progress (0-2) for the double-tap test.
    let progress: Int?

    var body: some View {
        HStack(spacing: 9) {
            ZStack {
                Circle()
                    .fill(passed ? Color(red: 0.36, green: 0.86, blue: 0.58) : Color.white.opacity(0.12))
                    .frame(width: 22, height: 22)
                Image(systemName: passed ? "checkmark" : "keyboard")
                    .font(.system(size: passed ? 11 : 10, weight: .bold))
                    .foregroundStyle(passed ? Color.black.opacity(0.75) : .white.opacity(0.8))
            }
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                    Text(keys)
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.7))
                }
                Text(passed ? "Verified" : hint)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(passed ? 0.85 : 0.62))
            }
            Spacer(minLength: 0)
            if let progress {
                HStack(spacing: 3) {
                    ForEach(0..<2, id: \.self) { i in
                        Circle()
                            .fill(i < progress ? Color(red: 1.0, green: 0.74, blue: 0.32) : Color.white.opacity(0.18))
                            .frame(width: 6, height: 6)
                    }
                }
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(passed ? Color(red: 0.36, green: 0.86, blue: 0.58).opacity(0.16) : Color.white.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(passed ? 0.35 : 0.14), lineWidth: 1)
        )
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: passed)
    }
}
