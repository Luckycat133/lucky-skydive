import AppKit
import SwiftUI

// MARK: - Practice Exercise Catalogue

enum PracticeExerciseKind: Int, CaseIterable, Identifiable {
    case videoSearch
    case flyerAnnotate
    case expenseForm
    case scheduleMeeting
    case podcastTrim
    case readablePoster
    case removeDuplicates

    var id: Int { rawValue }

    /// Compact tab label so all seven tabs fit on one row.
    var tabTitle: String {
        switch self {
        case .videoSearch: return "Video"
        case .flyerAnnotate: return "Flyer"
        case .expenseForm: return "Expense"
        case .scheduleMeeting: return "Scheduler"
        case .podcastTrim: return "Podcast"
        case .readablePoster: return "Poster"
        case .removeDuplicates: return "Duplicates"
        }
    }

    var title: String {
        switch self {
        case .videoSearch: return "Video Search"
        case .flyerAnnotate: return "Flyer Annotate"
        case .expenseForm: return "Expense Form"
        case .scheduleMeeting: return "Meeting Scheduler"
        case .podcastTrim: return "Podcast Trim"
        case .readablePoster: return "Poster Readability"
        case .removeDuplicates: return "Duplicate Cleaner"
        }
    }

    var icon: String {
        switch self {
        case .videoSearch: return "film"
        case .flyerAnnotate: return "pencil.tip.crop.circle"
        case .expenseForm: return "doc.text.fill"
        case .scheduleMeeting: return "calendar"
        case .podcastTrim: return "waveform"
        case .readablePoster: return "textformat.size"
        case .removeDuplicates: return "square.on.square.dashed"
        }
    }

    var appTitle: String {
        switch self {
        case .videoSearch: return "Player — Day to Night Storyboard.mov"
        case .flyerAnnotate: return "Markup — Summer Sound Festival.png"
        case .expenseForm: return "Expenses — New Report"
        case .scheduleMeeting: return "Calendar — Week 51"
        case .podcastTrim: return "Studio — Episode 42.m4a"
        case .readablePoster: return "Poster Studio — Night Market.poster"
        case .removeDuplicates: return "Ledger — Corporate Card"
        }
    }

    /// Example request the user can try saying to Skydive for this mini-app.
    var suggestedPrompt: String {
        switch self {
        case .videoSearch: return "“Find the moment the sun clears the horizon and mark that frame.”"
        case .flyerAnnotate: return "“Circle the date and the venue on this flyer.”"
        case .expenseForm: return "“Fill in this expense report using the receipt on the right.”"
        case .scheduleMeeting: return "“Book a one-hour Launch Sync when Alex and I are both free.”"
        case .podcastTrim: return "“Trim off the intro music and the sponsor read at the end.”"
        case .readablePoster: return "“Make this poster readable from across the room.”"
        case .removeDuplicates: return "“Find the duplicate charges in this ledger and remove them.”"
        }
    }
}

/// Exact decimal from a string literal (avoids binary floating-point drift in currency math).
func dec(_ text: String) -> Decimal {
    Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")) ?? 0
}

enum PracticePalette {
    static let skyBlue = Color(red: 53 / 255, green: 102 / 255, blue: 240 / 255)
    static let mint = Color(red: 0.22, green: 0.74, blue: 0.46)
    static let amber = Color(red: 0.96, green: 0.66, blue: 0.18)
    static let danger = Color(red: 0.90, green: 0.27, blue: 0.27)
    static let gold = Color(red: 0.96, green: 0.76, blue: 0.26)
    static let appBackground = Color(red: 0.975, green: 0.975, blue: 0.985)
}

// MARK: - Single-Exercise Stage View (for Onboarding Step-by-Step Progression)

/// Reusable single-exercise stage hosted by both step-by-step Onboarding and the 7-tab Practice Lab.
struct PracticeExerciseStageView: View {
    let exercise: PracticeExerciseKind
    var isCompleted: Bool = false
    let onCompleted: () -> Void

    @State private var localCompleted = false

    init(
        exercise: PracticeExerciseKind,
        isCompleted: Bool = false,
        onCompleted: @escaping () -> Void
    ) {
        self.exercise = exercise
        self.isCompleted = isCompleted
        self.onCompleted = onCompleted
    }

    var body: some View {
        VStack(spacing: 12) {
            PracticeMiniAppWindow(title: exercise.appTitle, isDone: isCompleted || localCompleted) {
                PracticeExerciseContentView(exercise: exercise) { done in
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                        localCompleted = done
                    }
                    if done {
                        onCompleted()
                    }
                }
            }
            PracticePromptCaption(prompt: exercise.suggestedPrompt)
        }
        .id(exercise)
    }
}

private struct PracticeExerciseContentView: View {
    let exercise: PracticeExerciseKind
    let onCompletionChange: (Bool) -> Void

    var body: some View {
        switch exercise {
        case .videoSearch:
            OnboardingVideoSearch(onCompletionChange: onCompletionChange)
        case .flyerAnnotate:
            OnboardingFlyer(onCompletionChange: onCompletionChange)
        case .expenseForm:
            OnboardingExpenseForm(onCompletionChange: onCompletionChange)
        case .scheduleMeeting:
            OnboardingCalendar(onCompletionChange: onCompletionChange)
        case .podcastTrim:
            OnboardingPodcast(onCompletionChange: onCompletionChange)
        case .readablePoster:
            OnboardingPoster(onCompletionChange: onCompletionChange)
        case .removeDuplicates:
            OnboardingDuplicates(onCompletionChange: onCompletionChange)
        }
    }
}

private struct PracticeMiniAppWindow<Content: View>: View {
    let title: String
    let isDone: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Circle().fill(Color(red: 1.0, green: 0.37, blue: 0.34)).frame(width: 10, height: 10)
                Circle().fill(Color(red: 1.0, green: 0.74, blue: 0.18)).frame(width: 10, height: 10)
                Circle().fill(Color(red: 0.16, green: 0.79, blue: 0.25)).frame(width: 10, height: 10)
                Spacer()
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.black.opacity(0.62))
                Spacer()
                if isDone {
                    Label("Done", systemImage: "checkmark.seal.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(PracticePalette.mint)
                        .transition(.scale.combined(with: .opacity))
                } else {
                    Color.clear.frame(width: 44, height: 1)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(Color(white: 0.93))

            Divider()

            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(16)
                .background(PracticePalette.appBackground)
        }
        .frame(height: 400)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.black.opacity(0.25), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.35), radius: 18, y: 10)
        .environment(\.colorScheme, .light)
    }
}

private struct PracticePromptCaption: View {
    let prompt: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "waveform.circle.fill")
                .font(.system(size: 15))
                .foregroundStyle(Color(red: 0.52, green: 0.78, blue: 1.0))
            Text("Try asking Skydive:")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.9))
            Text(prompt)
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.78))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Practice Lab

/// Tabbed mini-app sandbox mirroring Skydive's `OnboardingPractice`. Each tab is a tiny, safe
/// "real" app the user can drive by hand — or ask Skydive to drive — to learn the agent loop.
struct OnboardingPracticeLab: View {
    @State private var selection: PracticeExerciseKind = .videoSearch
    @State private var completed: Set<PracticeExerciseKind> = []

    var body: some View {
        VStack(spacing: 12) {
            tabStrip
            PracticeMiniAppWindow(title: selection.appTitle, isDone: completed.contains(selection)) {
                exerciseBody
            }
            PracticePromptCaption(prompt: selection.suggestedPrompt)
        }
    }

    // MARK: Tabs

    private var tabStrip: some View {
        HStack(spacing: 6) {
            ForEach(PracticeExerciseKind.allCases) { exercise in
                let isSelected = exercise == selection
                let isDone = completed.contains(exercise)
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { selection = exercise }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: isDone ? "checkmark.circle.fill" : exercise.icon)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(isDone ? Color(red: 0.42, green: 0.92, blue: 0.62) : .white.opacity(0.9))
                        Text(exercise.tabTitle)
                            .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .foregroundStyle(.white.opacity(isSelected ? 1 : 0.78))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        Capsule().fill(isSelected ? PracticePalette.skyBlue.opacity(0.75) : Color.white.opacity(0.08))
                    )
                    .overlay(Capsule().strokeBorder(Color.white.opacity(isSelected ? 0.45 : 0.14), lineWidth: 1))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(isDone ? "\(exercise.title) — completed" : exercise.title)
            }

            Spacer(minLength: 4)

            let allDone = completed.count == PracticeExerciseKind.allCases.count
            HStack(spacing: 4) {
                if allDone {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 10.5, weight: .bold))
                }
                Text("\(completed.count)/\(PracticeExerciseKind.allCases.count)")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .monospacedDigit()
            }
            .foregroundStyle(allDone ? Color(red: 0.42, green: 0.92, blue: 0.62) : .white.opacity(0.85))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule().fill(allDone ? PracticePalette.mint.opacity(0.22) : Color.white.opacity(0.12)))
            .help("\(completed.count) of \(PracticeExerciseKind.allCases.count) exercises completed")
        }
    }

    /// All exercises stay alive so progress survives tab switches; only the selected one is visible.
    private var exerciseBody: some View {
        ZStack {
            ForEach(PracticeExerciseKind.allCases) { exercise in
                exercisePage(exercise) {
                    PracticeExerciseContentView(exercise: exercise) { mark(exercise, $0) }
                }
            }
        }
    }

    private func exercisePage<Content: View>(_ exercise: PracticeExerciseKind, @ViewBuilder content: () -> Content) -> some View {
        let isSelected = exercise == selection
        return content()
            .opacity(isSelected ? 1 : 0)
            .allowsHitTesting(isSelected)
            .disabled(!isSelected)
            .accessibilityHidden(!isSelected)
            .zIndex(isSelected ? 1 : 0)
    }

    private func mark(_ exercise: PracticeExerciseKind, _ done: Bool) {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
            if done { completed.insert(exercise) } else { completed.remove(exercise) }
        }
    }
}

// MARK: - Shared mini-app controls

struct MiniAppStatusBanner: View {
    enum Tone { case info, success, warning, error }

    let tone: Tone
    let text: String

    private var color: Color {
        switch tone {
        case .info: return PracticePalette.skyBlue
        case .success: return PracticePalette.mint
        case .warning: return PracticePalette.amber
        case .error: return PracticePalette.danger
        }
    }

    private var icon: String {
        switch tone {
        case .info: return "info.circle.fill"
        case .success: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
            Text(text).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(color)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(color.opacity(0.10)))
    }
}

struct MiniFieldLabel: View {
    let text: String
    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(Color.black.opacity(0.48))
    }
}

