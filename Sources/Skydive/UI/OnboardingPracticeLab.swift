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
private func dec(_ text: String) -> Decimal {
    Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")) ?? 0
}

private enum PracticePalette {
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

private struct MiniAppStatusBanner: View {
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

private struct MiniFieldLabel: View {
    let text: String
    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(Color.black.opacity(0.48))
    }
}

// MARK: - 1. Expense Form

struct OnboardingExpenseForm: View {
    var onCompletionChange: (Bool) -> Void

    private struct LineItem: Identifiable, Equatable {
        let id = UUID()
        var description: String = ""
        var amount: String = ""
    }

    private struct ReceiptLine {
        let description: String
        let amount: Decimal
    }

    private static let receiptMerchant = "Juniper & Co. Café"
    private static let receiptDate = "Dec 16, 2026"
    private static let receiptLines: [ReceiptLine] = [
        ReceiptLine(description: "Team lunch (4)", amount: dec("86.40")),
        ReceiptLine(description: "Sparkling water ×4", amount: dec("14.00")),
        ReceiptLine(description: "Service 18%", amount: dec("18.07"))
    ]
    private static var receiptTotal: Decimal { receiptLines.reduce(0) { $0 + $1.amount } }

    @State private var merchant = ""
    @State private var date = ""
    @State private var category = "Meals"
    @State private var items: [LineItem] = [LineItem(), LineItem(), LineItem()]
    @State private var errors: [String] = []
    @State private var submitted = false

    private let categories = ["Meals", "Travel", "Lodging", "Supplies", "Software"]

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            formColumn
            receiptColumn
                .frame(width: 280)
        }
        .onChange(of: submitted) { _, newValue in onCompletionChange(newValue) }
    }

    // MARK: Form

    private var formColumn: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    MiniFieldLabel(text: "Merchant")
                    TextField("Merchant name", text: $merchant)
                        .textFieldStyle(.roundedBorder)
                }
                VStack(alignment: .leading, spacing: 3) {
                    MiniFieldLabel(text: "Date")
                    TextField("MMM d, yyyy", text: $date)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 110)
                }
            }

            HStack(spacing: 8) {
                MiniFieldLabel(text: "Category")
                Picker("", selection: $category) {
                    ForEach(categories, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden()
                .frame(width: 120)
                Spacer()
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    MiniFieldLabel(text: "Line items")
                    Spacer()
                    Button {
                        items.append(LineItem())
                    } label: {
                        Label("Add", systemImage: "plus")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .buttonStyle(.borderless)
                    .disabled(items.count >= 4)
                }
                ForEach($items) { $item in
                    HStack(spacing: 6) {
                        TextField("Description", text: $item.description)
                            .textFieldStyle(.roundedBorder)
                        TextField("0.00", text: $item.amount)
                            .textFieldStyle(.roundedBorder)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 72)
                        Button {
                            items.removeAll { $0.id == item.id }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(Color.black.opacity(0.4))
                        .disabled(items.count <= 1)
                    }
                }
            }

            Spacer(minLength: 0)

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    MiniFieldLabel(text: "Total")
                    Text(Self.currency(enteredTotal))
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .foregroundStyle(enteredTotal == Self.receiptTotal ? PracticePalette.mint : Color.black.opacity(0.8))
                        .monospacedDigit()
                }
                Spacer()
                Button("Reset", action: reset)
                    .buttonStyle(.bordered)
                Button(submitted ? "Submitted" : "Submit Report", action: submit)
                    .buttonStyle(.borderedProminent)
                    .tint(submitted ? PracticePalette.mint : PracticePalette.skyBlue)
            }

            if submitted {
                MiniAppStatusBanner(tone: .success, text: "Report submitted — matches the receipt exactly.")
            } else if let first = errors.first {
                MiniAppStatusBanner(tone: .error, text: errors.count > 1 ? "\(first) (+\(errors.count - 1) more)" : first)
            }
        }
        .onChange(of: merchant) { _, _ in invalidate() }
        .onChange(of: date) { _, _ in invalidate() }
        .onChange(of: items) { _, _ in invalidate() }
        .onChange(of: category) { _, _ in invalidate() }
    }

    // MARK: Receipt

    private var receiptColumn: some View {
        VStack(spacing: 8) {
            ReceiptPaperMetalView(
                foldProgress: Float(foldProgress),
                engineName: "Expense Practice",
                guardianModel: "Receipt #A-2041",
                voiceEngine: "Practice Lab"
            )
            .frame(width: 280, height: 140)
            .shadow(color: .black.opacity(0.18), radius: 8, y: 4)
            .help("The receipt unfolds as you fill in the report.")

            VStack(alignment: .leading, spacing: 3) {
                Text(Self.receiptMerchant.uppercased())
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                Text(Self.receiptDate)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Color.black.opacity(0.55))
                Divider().padding(.vertical, 2)
                ForEach(Self.receiptLines, id: \.description) { line in
                    HStack {
                        Text(line.description)
                        Spacer()
                        Text(Self.currency(line.amount)).monospacedDigit()
                    }
                    .font(.system(size: 10.5, design: .monospaced))
                }
                Divider().padding(.vertical, 2)
                HStack {
                    Text("TOTAL").bold()
                    Spacer()
                    Text(Self.currency(Self.receiptTotal)).bold().monospacedDigit()
                }
                .font(.system(size: 11, design: .monospaced))
            }
            .foregroundStyle(Color.black.opacity(0.82))
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color(red: 1.0, green: 0.995, blue: 0.97))
                    .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
            )

            ProgressView(value: fillFraction)
                .tint(submitted ? PracticePalette.mint : PracticePalette.skyBlue)
                .help("Form completeness")
        }
    }

    // MARK: Logic

    private var filledItems: [LineItem] {
        items.filter { !$0.description.trimmingCharacters(in: .whitespaces).isEmpty && Self.parse($0.amount) != nil }
    }

    private var enteredTotal: Decimal {
        items.compactMap { Self.parse($0.amount) }.reduce(0, +)
    }

    /// 0…1 — how much of the report is filled out (merchant, date, plus one slot per receipt line).
    private var fillFraction: Double {
        let slots = 2 + Self.receiptLines.count
        var filled = 0
        if !merchant.trimmingCharacters(in: .whitespaces).isEmpty { filled += 1 }
        if !date.trimmingCharacters(in: .whitespaces).isEmpty { filled += 1 }
        filled += min(filledItems.count, Self.receiptLines.count)
        return Double(filled) / Double(slots)
    }

    /// Receipt starts crumpled and smooths flat as the report fills in; fully flat once submitted.
    private var foldProgress: Double {
        submitted ? 0 : 0.85 * (1 - fillFraction)
    }

    private func submit() {
        var problems: [String] = []
        if merchant.trimmingCharacters(in: .whitespaces).isEmpty { problems.append("Merchant is required.") }
        if date.trimmingCharacters(in: .whitespaces).isEmpty { problems.append("Date is required.") }
        for (index, item) in items.enumerated() {
            let hasText = !item.description.trimmingCharacters(in: .whitespaces).isEmpty
            let hasAmount = !item.amount.trimmingCharacters(in: .whitespaces).isEmpty
            if !hasText && !hasAmount { continue }
            if !hasText { problems.append("Line \(index + 1) needs a description.") }
            if Self.parse(item.amount) == nil { problems.append("Line \(index + 1) has an invalid amount.") }
        }
        if filledItems.isEmpty { problems.append("Add at least one line item.") }
        if problems.isEmpty && enteredTotal != Self.receiptTotal {
            problems.append("Total \(Self.currency(enteredTotal)) doesn’t match the receipt (\(Self.currency(Self.receiptTotal))).")
        }
        withAnimation(.easeInOut(duration: 0.2)) {
            errors = problems
            submitted = problems.isEmpty
        }
    }

    private func invalidate() {
        if submitted { submitted = false }
        if !errors.isEmpty { errors = [] }
    }

    private func reset() {
        merchant = ""
        date = ""
        category = "Meals"
        items = [LineItem(), LineItem(), LineItem()]
        errors = []
        submitted = false
    }

    private static func parse(_ text: String) -> Decimal? {
        let cleaned = text.replacingOccurrences(of: "$", with: "")
            .replacingOccurrences(of: ",", with: "")
            .trimmingCharacters(in: .whitespaces)
        guard !cleaned.isEmpty, let value = Decimal(string: cleaned, locale: Locale(identifier: "en_US_POSIX")), value > 0 else {
            return nil
        }
        return value
    }

    private static func currency(_ value: Decimal) -> String {
        value.formatted(.currency(code: "USD").locale(Locale(identifier: "en_US")))
    }
}

// MARK: - 2. Meeting Scheduler

struct OnboardingCalendar: View {
    var onCompletionChange: (Bool) -> Void

    private struct Slot: Hashable {
        var day: Int   // 0 = Mon, 1 = Tue
        var hour: Int  // 9…16 (start hour)
    }

    private struct BusyBlock: Identifiable {
        let id = UUID()
        let slot: Slot
        let title: String
        let isAlex: Bool
    }

    private static let days = ["Mon 21", "Tue 22"]
    private static let hours = Array(9...16)
    private static let busy: [BusyBlock] = [
        BusyBlock(slot: Slot(day: 0, hour: 9), title: "Standup", isAlex: false),
        BusyBlock(slot: Slot(day: 0, hour: 11), title: "Design Review", isAlex: false),
        BusyBlock(slot: Slot(day: 0, hour: 12), title: "Lunch", isAlex: false),
        BusyBlock(slot: Slot(day: 0, hour: 14), title: "Alex: Interview", isAlex: true),
        BusyBlock(slot: Slot(day: 0, hour: 15), title: "Alex: Interview", isAlex: true),
        BusyBlock(slot: Slot(day: 0, hour: 16), title: "Customer Call", isAlex: false),
        BusyBlock(slot: Slot(day: 1, hour: 9), title: "Alex: Flight", isAlex: true),
        BusyBlock(slot: Slot(day: 1, hour: 10), title: "Alex: Flight", isAlex: true),
        BusyBlock(slot: Slot(day: 1, hour: 12), title: "Lunch", isAlex: false),
        BusyBlock(slot: Slot(day: 1, hour: 13), title: "Planning", isAlex: false),
        BusyBlock(slot: Slot(day: 1, hour: 15), title: "1:1", isAlex: false)
    ]

    private let rowHeight: CGFloat = 34
    private let timeGutter: CGFloat = 46

    @State private var meeting: Slot? = nil
    @State private var dragOffset: CGSize = .zero
    @State private var isDragging = false
    @State private var hoverSlot: Slot? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                header
                GeometryReader { geo in
                    let columnWidth = (geo.size.width - timeGutter) / CGFloat(Self.days.count)
                    grid(columnWidth: columnWidth)
                }
                .frame(height: rowHeight * CGFloat(Self.hours.count))
            }
            sidebar
                .frame(width: 190)
        }
        .onChange(of: meeting) { _, newValue in
            onCompletionChange(newValue.map { !hasConflict($0) } ?? false)
        }
    }

    private var header: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: timeGutter, height: 1)
            ForEach(Array(Self.days.enumerated()), id: \.offset) { _, day in
                Text(day)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.black.opacity(0.7))
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private func grid(columnWidth: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            // Hour rows and day columns
            VStack(spacing: 0) {
                ForEach(Self.hours, id: \.self) { hour in
                    HStack(spacing: 0) {
                        Text(Self.hourLabel(hour))
                            .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(Color.black.opacity(0.45))
                            .frame(width: timeGutter, height: rowHeight, alignment: .topLeading)
                        ForEach(0..<Self.days.count, id: \.self) { day in
                            let slot = Slot(day: day, hour: hour)
                            Rectangle()
                                .fill(hoverSlot == slot && isDragging ? hoverColor(for: slot).opacity(0.12) : Color.white)
                                .overlay(Rectangle().stroke(Color.black.opacity(0.07), lineWidth: 0.5))
                                .frame(width: columnWidth, height: rowHeight)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { meeting = slot }
                                }
                        }
                    }
                }
            }

            // Existing busy events
            ForEach(Self.busy) { block in
                busyView(block)
                    .frame(width: columnWidth - 6, height: rowHeight - 4)
                    .offset(
                        x: timeGutter + CGFloat(block.slot.day) * columnWidth + 3,
                        y: CGFloat(block.slot.hour - Self.hours[0]) * rowHeight + 2
                    )
                    .allowsHitTesting(false)
            }

            // Draggable proposed meeting
            if let meeting {
                meetingBlock(conflict: hasConflict(isDragging ? (hoverSlot ?? meeting) : meeting))
                    .frame(width: columnWidth - 6, height: rowHeight - 4)
                    .offset(
                        x: timeGutter + CGFloat(meeting.day) * columnWidth + 3 + dragOffset.width,
                        y: CGFloat(meeting.hour - Self.hours[0]) * rowHeight + 2 + dragOffset.height
                    )
                    .zIndex(1)
                    .gesture(
                        DragGesture()
                            .onChanged { value in
                                isDragging = true
                                dragOffset = value.translation
                                hoverSlot = snap(meeting, translation: value.translation, columnWidth: columnWidth)
                            }
                            .onEnded { value in
                                let target = snap(meeting, translation: value.translation, columnWidth: columnWidth)
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                                    self.meeting = target
                                    dragOffset = .zero
                                }
                                isDragging = false
                                hoverSlot = nil
                            }
                    )
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private func busyView(_ block: BusyBlock) -> some View {
        let tint = block.isAlex ? Color.purple : PracticePalette.skyBlue
        return HStack(spacing: 4) {
            Rectangle().fill(tint).frame(width: 3)
            Text(block.title)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(tint.opacity(0.95))
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .background(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(tint.opacity(block.isAlex ? 0.10 : 0.14))
        )
        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
    }

    private func meetingBlock(conflict: Bool) -> some View {
        let tint = conflict ? PracticePalette.danger : PracticePalette.mint
        return HStack(spacing: 5) {
            Image(systemName: conflict ? "exclamationmark.triangle.fill" : "person.2.fill")
                .font(.system(size: 9.5, weight: .bold))
            Text(conflict ? "Launch Sync — conflict" : "Launch Sync")
                .font(.system(size: 10.5, weight: .semibold))
                .lineLimit(1)
            Spacer(minLength: 0)
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 9))
                .opacity(0.7)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(tint))
        .shadow(color: tint.opacity(0.45), radius: isDragging ? 8 : 3, y: isDragging ? 4 : 1)
        .scaleEffect(isDragging ? 1.03 : 1)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            MiniFieldLabel(text: "New event")
            VStack(alignment: .leading, spacing: 4) {
                Text("Launch Sync").font(.system(size: 13, weight: .semibold))
                Text("1 hour · You + Alex Rivera")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.black.opacity(0.55))
            }
            HStack(spacing: 10) {
                legendDot(PracticePalette.skyBlue, "You")
                legendDot(.purple, "Alex")
            }
            Divider()
            if let meeting {
                let conflict = hasConflict(meeting)
                MiniAppStatusBanner(
                    tone: conflict ? .error : .success,
                    text: conflict
                        ? "Conflicts with \(conflictTitle(meeting) ?? "an event")."
                        : "Booked \(Self.days[meeting.day]) · \(Self.hourLabel(meeting.hour))–\(Self.hourLabel(meeting.hour + 1))."
                )
                Button("Clear") {
                    withAnimation { self.meeting = nil }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            } else {
                MiniAppStatusBanner(tone: .info, text: "Click an empty slot to place the meeting, then drag it to adjust.")
            }
            Spacer(minLength: 0)
            Text("\(freeSlotCount) mutually free slots this week")
                .font(.system(size: 10))
                .foregroundStyle(Color.black.opacity(0.45))
        }
    }

    private func legendDot(_ color: Color, _ label: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label).font(.system(size: 10.5)).foregroundStyle(Color.black.opacity(0.6))
        }
    }

    // MARK: Logic

    private var freeSlotCount: Int {
        var count = 0
        for day in 0..<Self.days.count {
            for hour in Self.hours where !hasConflict(Slot(day: day, hour: hour)) { count += 1 }
        }
        return count
    }

    private func hasConflict(_ slot: Slot) -> Bool {
        Self.busy.contains { $0.slot == slot }
    }

    private func conflictTitle(_ slot: Slot) -> String? {
        Self.busy.first { $0.slot == slot }?.title
    }

    private func hoverColor(for slot: Slot) -> Color {
        hasConflict(slot) ? PracticePalette.danger : PracticePalette.mint
    }

    private func snap(_ origin: Slot, translation: CGSize, columnWidth: CGFloat) -> Slot {
        let dayDelta = Int((translation.width / columnWidth).rounded())
        let hourDelta = Int((translation.height / rowHeight).rounded())
        let day = min(max(origin.day + dayDelta, 0), Self.days.count - 1)
        let hour = min(max(origin.hour + hourDelta, Self.hours.first!), Self.hours.last!)
        return Slot(day: day, hour: hour)
    }

    private static func hourLabel(_ hour: Int) -> String {
        let h = hour > 12 ? hour - 12 : hour
        return "\(h) \(hour >= 12 ? "PM" : "AM")"
    }
}

// MARK: - 3. Duplicate Cleaner

struct OnboardingDuplicates: View {
    var onCompletionChange: (Bool) -> Void

    private struct Entry: Identifiable, Equatable {
        let id = UUID()
        let date: String
        let merchant: String
        let amount: Decimal
        let card: String

        var dedupeKey: String { "\(date)|\(merchant)|\(amount)" }
    }

    private static let seed: [Entry] = [
        Entry(date: "Dec 02", merchant: "Northwind Air", amount: dec("412.80"), card: "•• 4021"),
        Entry(date: "Dec 03", merchant: "Harbor Hotel", amount: dec("238.00"), card: "•• 4021"),
        Entry(date: "Dec 03", merchant: "Harbor Hotel", amount: dec("238.00"), card: "•• 4021"),
        Entry(date: "Dec 04", merchant: "Metro Taxi", amount: dec("31.25"), card: "•• 4021"),
        Entry(date: "Dec 05", merchant: "Figma", amount: dec("45.00"), card: "•• 7730"),
        Entry(date: "Dec 05", merchant: "Juniper & Co. Café", amount: dec("118.47"), card: "•• 4021"),
        Entry(date: "Dec 08", merchant: "Metro Taxi", amount: dec("27.90"), card: "•• 4021"),
        Entry(date: "Dec 05", merchant: "Figma", amount: dec("45.00"), card: "•• 7730"),
        Entry(date: "Dec 09", merchant: "Office Depot", amount: dec("64.12"), card: "•• 7730"),
        Entry(date: "Dec 03", merchant: "Harbor Hotel", amount: dec("238.00"), card: "•• 4021")
    ]

    @State private var entries: [Entry] = Self.seed
    @State private var highlighted = false
    @State private var selection: Set<Entry.ID> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            toolbar
            table
            footer
        }
        .onChange(of: entries) { _, newValue in
            onCompletionChange(Self.duplicateIDs(in: newValue).isEmpty)
        }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.25)) { highlighted.toggle() }
            } label: {
                Label(highlighted ? "Hide Duplicates" : "Find Duplicates", systemImage: "magnifyingglass")
            }
            .buttonStyle(.bordered)

            Button {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                    let dupes = Self.duplicateIDs(in: entries)
                    entries.removeAll { dupes.contains($0.id) }
                }
            } label: {
                Label("Remove All Duplicates", systemImage: "trash")
            }
            .buttonStyle(.borderedProminent)
            .tint(PracticePalette.danger)
            .disabled(duplicateIDs.isEmpty)

            Spacer()

            Button("Reset") {
                withAnimation {
                    entries = Self.seed
                    highlighted = false
                    selection = []
                }
            }
            .buttonStyle(.borderless)
        }
        .controlSize(.small)
    }

    private var table: some View {
        let dupes = duplicateIDs
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                headerCell("Date", width: 70)
                headerCell("Merchant", width: nil)
                headerCell("Card", width: 70)
                headerCell("Amount", width: 86, alignment: .trailing)
                Color.clear.frame(width: 34, height: 1)
            }
            .padding(.vertical, 5)
            .background(Color(white: 0.92))

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        row(entry, index: index, isDuplicate: dupes.contains(entry.id))
                            .transition(.asymmetric(insertion: .opacity, removal: .move(edge: .trailing).combined(with: .opacity)))
                    }
                }
            }
        }
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(Color.black.opacity(0.1), lineWidth: 0.5))
    }

    private func headerCell(_ text: String, width: CGFloat?, alignment: Alignment = .leading) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(Color.black.opacity(0.55))
            .padding(.horizontal, 8)
            .frame(width: width, alignment: alignment)
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: alignment)
    }

    private func row(_ entry: Entry, index: Int, isDuplicate: Bool) -> some View {
        let flagged = isDuplicate && highlighted
        let selected = selection.contains(entry.id)
        return HStack(spacing: 0) {
            Text(entry.date).frame(width: 70, alignment: .leading).padding(.horizontal, 8)
            HStack(spacing: 5) {
                Text(entry.merchant).lineLimit(1)
                if flagged {
                    Text("DUPLICATE")
                        .font(.system(size: 8, weight: .heavy))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(PracticePalette.amber))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
            Text(entry.card).foregroundStyle(Color.black.opacity(0.5)).frame(width: 70, alignment: .leading).padding(.horizontal, 8)
            Text(entry.amount.formatted(.currency(code: "USD").locale(Locale(identifier: "en_US"))))
                .monospacedDigit()
                .frame(width: 86, alignment: .trailing)
                .padding(.horizontal, 8)
            Button {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                    entries.removeAll { $0.id == entry.id }
                    selection.remove(entry.id)
                }
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 10.5))
            }
            .buttonStyle(.borderless)
            .foregroundStyle(flagged ? PracticePalette.danger : Color.black.opacity(0.3))
            .frame(width: 34)
            .help("Delete row")
        }
        .font(.system(size: 11.5))
        .foregroundStyle(Color.black.opacity(0.82))
        .frame(height: 25)
        .background(
            selected ? PracticePalette.skyBlue.opacity(0.14)
                : flagged ? PracticePalette.amber.opacity(0.16)
                : (index.isMultiple(of: 2) ? Color.white : Color(white: 0.975))
        )
        .contentShape(Rectangle())
        .onTapGesture {
            if selected { selection.remove(entry.id) } else { selection = [entry.id] }
        }
    }

    private var footer: some View {
        let count = duplicateIDs.count
        let total = entries.reduce(Decimal(0)) { $0 + $1.amount }
        return HStack {
            if count == 0 {
                MiniAppStatusBanner(tone: .success, text: "Ledger is clean — no duplicate charges.")
            } else if highlighted {
                MiniAppStatusBanner(tone: .warning, text: "\(count) duplicate charge\(count == 1 ? "" : "s") highlighted.")
            } else {
                MiniAppStatusBanner(tone: .info, text: "\(entries.count) transactions. Some may be duplicated.")
            }
            Spacer()
            Text("Total \(total.formatted(.currency(code: "USD").locale(Locale(identifier: "en_US"))))")
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(Color.black.opacity(0.75))
        }
    }

    private var duplicateIDs: Set<UUID> { Self.duplicateIDs(in: entries) }

    /// Every occurrence after the first of an identical (date, merchant, amount) charge.
    private static func duplicateIDs(in entries: [Entry]) -> Set<UUID> {
        var seen: Set<String> = []
        var dupes: Set<UUID> = []
        for entry in entries {
            if !seen.insert(entry.dedupeKey).inserted { dupes.insert(entry.id) }
        }
        return dupes
    }
}

// MARK: - 4. Poster Readability

struct OnboardingPoster: View {
    var onCompletionChange: (Bool) -> Void

    enum Ink: String, CaseIterable, Identifiable {
        case slate = "Slate"
        case cream = "Cream"
        case apricot = "Apricot"

        var id: String { rawValue }

        var rgb: (r: Double, g: Double, b: Double) {
            switch self {
            case .slate: return (0.17, 0.21, 0.27)
            case .cream: return (0.97, 0.94, 0.86)
            case .apricot: return (0.98, 0.72, 0.52)
            }
        }

        var color: Color { Color(red: rgb.r, green: rgb.g, blue: rgb.b) }

        /// WCAG relative luminance.
        var luminance: Double {
            func channel(_ c: Double) -> Double {
                c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * channel(rgb.r) + 0.7152 * channel(rgb.g) + 0.0722 * channel(rgb.b)
        }
    }

    @State private var background: Ink = .cream
    @State private var ink: Ink = .apricot
    @State private var headlineSize: Double = 26
    @State private var bodySize: Double = 10

    private static let minimumBodySize: Double = 14

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            poster
            controls
                .frame(width: 250)
        }
        .onChange(of: isReadable) { _, newValue in onCompletionChange(newValue) }
    }

    private var poster: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("FRIDAY · 7 PM")
                .font(.system(size: max(9, bodySize * 0.8), weight: .bold))
                .tracking(2)
            Text("Night Market")
                .font(.system(size: headlineSize, weight: .black, design: .serif))
                .lineLimit(2)
                .minimumScaleFactor(0.5)
            Text("Street food, live music and makers from across the city. Free entry — bring a friend.")
                .font(.system(size: bodySize, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            HStack {
                Text("Pier 9 Warehouse")
                Spacer()
                Image(systemName: "sparkles")
            }
            .font(.system(size: bodySize, weight: .semibold))
        }
        .foregroundStyle(ink.color)
        .padding(20)
        .frame(width: 250, height: 300, alignment: .topLeading)
        .background(background.color)
        .overlay(alignment: .topTrailing) {
            Circle()
                .fill(ink.color.opacity(0.18))
                .frame(width: 90, height: 90)
                .offset(x: 30, y: -30)
        }
        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        .shadow(color: .black.opacity(0.22), radius: 10, y: 5)
        .animation(.easeInOut(duration: 0.2), value: background)
        .animation(.easeInOut(duration: 0.2), value: ink)
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 12) {
            paletteRow(title: "Background", selection: $background)
            paletteRow(title: "Ink", selection: $ink)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    MiniFieldLabel(text: "Headline size")
                    Spacer()
                    Text("\(Int(headlineSize)) pt").font(.system(size: 10.5).monospacedDigit()).foregroundStyle(Color.black.opacity(0.55))
                }
                Slider(value: $headlineSize, in: 18...44, step: 1)
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    MiniFieldLabel(text: "Body size")
                    Spacer()
                    Text("\(Int(bodySize)) pt").font(.system(size: 10.5).monospacedDigit()).foregroundStyle(Color.black.opacity(0.55))
                }
                Slider(value: $bodySize, in: 8...20, step: 1)
            }

            Divider()

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    MiniFieldLabel(text: "Contrast")
                    Text(String(format: "%.1f : 1", contrastRatio))
                        .font(.system(size: 17, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(Color.black.opacity(0.85))
                }
                Spacer()
                checkBadge("AA", passed: contrastRatio >= requiredRatio)
                checkBadge("Size", passed: bodySize >= Self.minimumBodySize)
            }

            if isReadable {
                MiniAppStatusBanner(tone: .success, text: "Readable from across the room.")
            } else if background == ink {
                MiniAppStatusBanner(tone: .error, text: "Ink and background are the same color.")
            } else if contrastRatio < requiredRatio {
                MiniAppStatusBanner(tone: .warning, text: String(format: "Needs %.1f:1 contrast for body text.", requiredRatio))
            } else {
                MiniAppStatusBanner(tone: .warning, text: "Body text should be at least \(Int(Self.minimumBodySize)) pt.")
            }
            Spacer(minLength: 0)
        }
    }

    private func paletteRow(title: String, selection: Binding<Ink>) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            MiniFieldLabel(text: title)
            HStack(spacing: 6) {
                ForEach(Ink.allCases) { option in
                    let isSelected = selection.wrappedValue == option
                    Button {
                        selection.wrappedValue = option
                    } label: {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(option.color)
                                .overlay(Circle().stroke(Color.black.opacity(0.2), lineWidth: 0.5))
                                .frame(width: 12, height: 12)
                            Text(option.rawValue).font(.system(size: 10.5, weight: isSelected ? .semibold : .regular))
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(
                            Capsule().fill(isSelected ? PracticePalette.skyBlue.opacity(0.14) : Color.black.opacity(0.04))
                        )
                        .overlay(Capsule().stroke(isSelected ? PracticePalette.skyBlue : Color.clear, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.black.opacity(0.8))
                }
            }
        }
    }

    private func checkBadge(_ label: String, passed: Bool) -> some View {
        HStack(spacing: 3) {
            Image(systemName: passed ? "checkmark" : "xmark")
            Text(label)
        }
        .font(.system(size: 10, weight: .bold))
        .foregroundStyle(.white)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Capsule().fill(passed ? PracticePalette.mint : PracticePalette.danger))
    }

    private var contrastRatio: Double {
        let a = background.luminance
        let b = ink.luminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// WCAG AA: 4.5:1 for normal text, 3:1 for large text (≥ 18 pt).
    private var requiredRatio: Double { bodySize >= 18 ? 3.0 : 4.5 }

    private var isReadable: Bool {
        background != ink && contrastRatio >= requiredRatio && bodySize >= Self.minimumBodySize
    }
}

// MARK: - 5. Podcast Trim

struct OnboardingPodcast: View {
    var onCompletionChange: (Bool) -> Void

    private static let duration: Double = 42 * 60 + 18   // 42:18
    private static let introEnd: Double = 2 * 60 + 10    // intro music ends 2:10
    private static let outroStart: Double = 39 * 60 + 30 // sponsor read starts 39:30
    private static let barCount = 140

    /// Deterministic pseudo-random waveform: quiet music bed, then varied speech.
    private static let levels: [Double] = (0..<barCount).map { i in
        let t = Double(i) / Double(barCount)
        let seconds = t * duration
        let speech = 0.45 + 0.30 * sin(Double(i) * 0.83) * cos(Double(i) * 0.27) + 0.22 * sin(Double(i) * 2.9)
        if seconds < introEnd || seconds > outroStart {
            return 0.22 + 0.12 * sin(Double(i) * 1.7)
        }
        return min(1, max(0.12, abs(speech)))
    }

    @State private var trimStart: Double = 0
    @State private var trimEnd: Double = Self.duration
    @State private var isPlaying = false
    @State private var playbackAnchorDate = Date()
    @State private var playbackAnchorPosition: Double = 0
    @State private var draggingHandle: Handle? = nil

    private enum Handle { case start, end }

    /// Playback runs ~60× real time so the playhead visibly sweeps the trimmed range.
    private let playbackRate: Double = 60

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(LinearGradient(colors: [Color(red: 0.95, green: 0.45, blue: 0.3), Color(red: 0.55, green: 0.2, blue: 0.6)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    Image(systemName: "mic.fill").foregroundStyle(.white)
                }
                .frame(width: 42, height: 42)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Episode 42 — Building Calm Software").font(.system(size: 13, weight: .semibold))
                    Text("Raw recording · \(Self.timecode(Self.duration))")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.black.opacity(0.5))
                }
                Spacer()
                Button {
                    togglePlayback()
                } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 14, weight: .bold))
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(PracticePalette.skyBlue))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .help(isPlaying ? "Pause" : "Play trimmed range")
            }

            TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !isPlaying)) { context in
                GeometryReader { geo in
                    waveform(width: geo.size.width, height: geo.size.height, playhead: playheadPosition(at: context.date))
                }
            }
            .frame(height: 150)

            HStack(spacing: 14) {
                timeReadout("Start", trimStart)
                timeReadout("End", trimEnd)
                timeReadout("Length", trimEnd - trimStart)
                Spacer()
                Button("Reset") {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                        trimStart = 0
                        trimEnd = Self.duration
                    }
                    restartPlayback()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if isTrimmed {
                MiniAppStatusBanner(tone: .success, text: "Intro music and sponsor read trimmed — episode ready to publish.")
            } else {
                MiniAppStatusBanner(tone: .info, text: "Drag the gold handles past the shaded intro and sponsor segments.")
            }
            Spacer(minLength: 0)
        }
        .onChange(of: isTrimmed) { _, newValue in onCompletionChange(newValue) }
    }

    private func waveform(width: CGFloat, height: CGFloat, playhead: Double) -> some View {
        let startX = x(for: trimStart, width: width)
        let endX = x(for: trimEnd, width: width)
        let barSpacing = width / CGFloat(Self.barCount)

        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(red: 0.11, green: 0.12, blue: 0.16))

            // Annotated segments
            segmentShade(from: 0, to: Self.introEnd, label: "Intro music", width: width, height: height)
            segmentShade(from: Self.outroStart, to: Self.duration, label: "Sponsor", width: width, height: height)

            // Bars
            HStack(alignment: .center, spacing: 0) {
                ForEach(0..<Self.barCount, id: \.self) { i in
                    let barX = CGFloat(i) * barSpacing + barSpacing / 2
                    let inside = barX >= startX && barX <= endX
                    let played = inside && barX <= x(for: playhead, width: width)
                    Capsule()
                        .fill(played ? PracticePalette.gold : (inside ? Color.white.opacity(0.85) : Color.white.opacity(0.22)))
                        .frame(width: max(1, barSpacing * 0.55), height: max(3, CGFloat(Self.levels[i]) * (height - 34)))
                        .frame(width: barSpacing)
                }
            }
            .frame(width: width, height: height)

            // Trimmed-away dimming
            Rectangle().fill(Color.black.opacity(0.35)).frame(width: max(0, startX), height: height)
            Rectangle().fill(Color.black.opacity(0.35)).frame(width: max(0, width - endX), height: height).offset(x: endX)

            // Selection frame
            Rectangle()
                .strokeBorder(PracticePalette.gold, lineWidth: 2)
                .frame(width: max(2, endX - startX), height: height)
                .offset(x: startX)

            // Playhead
            if isPlaying || playhead > trimStart {
                Rectangle()
                    .fill(Color.white)
                    .frame(width: 2, height: height)
                    .shadow(color: .white.opacity(0.8), radius: 3)
                    .offset(x: x(for: playhead, width: width) - 1)
            }

            trimHandle(.start, width: width, height: height)
                .offset(x: startX - 7)
            trimHandle(.end, width: width, height: height)
                .offset(x: endX - 7)
        }
        .coordinateSpace(name: Self.waveSpace)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private static let waveSpace = "podcastWaveform"

    private func segmentShade(from: Double, to: Double, label: String, width: CGFloat, height: CGFloat) -> some View {
        let x0 = x(for: from, width: width)
        let x1 = x(for: to, width: width)
        return ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(Color(red: 0.6, green: 0.4, blue: 1.0).opacity(0.22))
            Text(label)
                .font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(1)
                .fixedSize()
                .padding(4)
        }
        .frame(width: max(0, x1 - x0), height: height)
        .offset(x: x0)
    }

    private func trimHandle(_ handle: Handle, width: CGFloat, height: CGFloat) -> some View {
        let active = draggingHandle == handle
        return ZStack {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(PracticePalette.gold)
                .frame(width: 14, height: height)
            VStack(spacing: 3) {
                ForEach(0..<3, id: \.self) { _ in
                    Capsule().fill(Color.black.opacity(0.45)).frame(width: 2, height: 8)
                }
            }
            .rotationEffect(.degrees(90))
            .frame(width: 14)
        }
        .scaleEffect(x: active ? 1.25 : 1, y: 1)
        .shadow(color: PracticePalette.gold.opacity(active ? 0.8 : 0.3), radius: active ? 6 : 2)
        .contentShape(Rectangle().inset(by: -6))
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.waveSpace))
                .onChanged { value in
                    draggingHandle = handle
                    let newX = min(max(0, value.location.x), width)
                    let seconds = Double(newX / width) * Self.duration
                    let minimumLength: Double = 60
                    if handle == .start {
                        trimStart = min(max(0, seconds), trimEnd - minimumLength)
                    } else {
                        trimEnd = max(min(Self.duration, seconds), trimStart + minimumLength)
                    }
                }
                .onEnded { _ in
                    draggingHandle = nil
                    restartPlayback()
                }
        )
        .help(handle == .start ? "Trim start" : "Trim end")
    }

    private func timeReadout(_ label: String, _ seconds: Double) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            MiniFieldLabel(text: label)
            Text(Self.timecode(seconds))
                .font(.system(size: 13, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(Color.black.opacity(0.8))
        }
    }

    // MARK: Logic

    private var isTrimmed: Bool {
        trimStart >= Self.introEnd && trimEnd <= Self.outroStart && (trimEnd - trimStart) >= 10 * 60
    }

    private func x(for seconds: Double, width: CGFloat) -> CGFloat {
        CGFloat(seconds / Self.duration) * width
    }

    private func playheadPosition(at date: Date) -> Double {
        guard isPlaying else { return playbackAnchorPosition }
        let length = max(1, trimEnd - trimStart)
        let elapsed = date.timeIntervalSince(playbackAnchorDate) * playbackRate
        let offset = (playbackAnchorPosition - trimStart + elapsed).truncatingRemainder(dividingBy: length)
        return trimStart + max(0, offset)
    }

    private func togglePlayback() {
        if isPlaying {
            playbackAnchorPosition = playheadPosition(at: Date())
            isPlaying = false
        } else {
            if playbackAnchorPosition < trimStart || playbackAnchorPosition > trimEnd {
                playbackAnchorPosition = trimStart
            }
            playbackAnchorDate = Date()
            isPlaying = true
        }
    }

    private func restartPlayback() {
        playbackAnchorPosition = trimStart
        playbackAnchorDate = Date()
    }

    private static func timecode(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - 6. Flyer Annotate

/// A region of the flyer (in ink-canvas coordinates) that counts as annotated once a single
/// stroke either circles it or highlights / underlines across it.
struct OnboardingInkTarget: Identifiable, Equatable {
    let id: String
    let label: String
    var rect: CGRect

    func isAnnotated(by stroke: [CGPoint]) -> Bool {
        guard stroke.count >= 4, rect.width > 0, rect.height > 0 else { return false }
        return isCircled(by: stroke) || isHighlighted(by: stroke)
    }

    /// A loop that stays near the target, covers it, and winds ≥ 300° around its centre.
    func isCircled(by stroke: [CGPoint]) -> Bool {
        let halo = rect.insetBy(dx: -max(28, rect.width * 0.35), dy: -max(34, rect.height * 1.4))
        let nearby = stroke.filter { halo.contains($0) }.count
        guard Double(nearby) >= Double(stroke.count) * 0.8 else { return false }

        let bounds = Self.boundingBox(of: stroke)
        let covered = bounds.intersection(rect)
        guard !covered.isNull, covered.width * covered.height >= rect.width * rect.height * 0.75 else { return false }

        let center = CGPoint(x: rect.midX, y: rect.midY)
        var winding: CGFloat = 0
        var previous: CGFloat?
        for point in stroke {
            let dx = point.x - center.x
            let dy = point.y - center.y
            guard dx * dx + dy * dy > 4 else { continue }
            let angle = atan2(dy, dx)
            if let previous {
                var delta = angle - previous
                while delta > .pi { delta -= 2 * .pi }
                while delta < -.pi { delta += 2 * .pi }
                winding += delta
            }
            previous = angle
        }
        return abs(winding) >= .pi * 5 / 3
    }

    /// A mostly-horizontal swipe through the text band spanning ≥ 70% of its width.
    func isHighlighted(by stroke: [CGPoint]) -> Bool {
        let band = rect.insetBy(dx: -8, dy: -max(6, rect.height * 0.35))
        let inBand = stroke.filter { band.contains($0) }
        guard inBand.count >= 3, Double(inBand.count) >= Double(stroke.count) * 0.7 else { return false }
        let xs = inBand.map(\.x)
        guard let minX = xs.min(), let maxX = xs.max() else { return false }
        return maxX - minX >= rect.width * 0.7
    }

    static func boundingBox(of points: [CGPoint]) -> CGRect {
        guard let first = points.first else { return .null }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in points {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

struct OnboardingFlyer: View {
    var onCompletionChange: (Bool) -> Void

    enum Tool: String, CaseIterable, Identifiable {
        case pen = "Pen"
        case highlighter = "Highlighter"

        var id: String { rawValue }

        var symbol: String {
            switch self {
            case .pen: return "pencil.tip"
            case .highlighter: return "highlighter"
            }
        }

        var lineWidth: CGFloat {
            switch self {
            case .pen: return 3.2
            case .highlighter: return 15
            }
        }

        var color: Color {
            switch self {
            case .pen: return Color(red: 0.13, green: 0.36, blue: 0.98)
            case .highlighter: return Color(red: 1.0, green: 0.93, blue: 0.20).opacity(0.55)
            }
        }
    }

    struct InkStroke: Identifiable {
        let id = UUID()
        var tool: Tool
        var points: [CGPoint]
    }

    private static let targetSpecs: [(id: String, label: String)] = [
        ("date", "Festival date"),
        ("venue", "Venue")
    ]
    private static let canvasSpace = "flyerInkCanvas"
    private static let posterSize = CGSize(width: 262, height: 352)

    @State private var strokes: [InkStroke] = []
    @State private var liveStroke: InkStroke?
    @State private var tool: Tool = .pen
    @State private var targetRects: [String: CGRect] = [:]

    private var targets: [OnboardingInkTarget] {
        Self.targetSpecs.compactMap { spec in
            targetRects[spec.id].map { OnboardingInkTarget(id: spec.id, label: spec.label, rect: $0) }
        }
    }

    private var annotatedIDs: Set<String> {
        Set(targets.filter { target in strokes.contains { target.isAnnotated(by: $0.points) } }.map(\.id))
    }

    private var isComplete: Bool {
        annotatedIDs.count == Self.targetSpecs.count
    }

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            inkCanvas
            sidePanel
        }
        .onChange(of: isComplete) { _, newValue in onCompletionChange(newValue) }
    }

    // MARK: Canvas

    private var inkCanvas: some View {
        let annotated = annotatedIDs
        return ZStack {
            flyerArtwork

            // Confirmation glow on targets that have been marked.
            ForEach(targets.filter { annotated.contains($0.id) }) { target in
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(PracticePalette.mint, lineWidth: 2)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(PracticePalette.mint.opacity(0.12)))
                    .frame(width: target.rect.width + 12, height: target.rect.height + 8)
                    .position(x: target.rect.midX, y: target.rect.midY)
                    .transition(.opacity)
            }

            Canvas { context, _ in
                for stroke in strokes + (liveStroke.map { [$0] } ?? []) {
                    guard stroke.points.count > 1 else { continue }
                    var path = Path()
                    path.addLines(stroke.points)
                    context.stroke(
                        path,
                        with: .color(stroke.tool.color),
                        style: StrokeStyle(lineWidth: stroke.tool.lineWidth, lineCap: .round, lineJoin: .round)
                    )
                }
            }
            .allowsHitTesting(false)
        }
        .frame(width: Self.posterSize.width, height: Self.posterSize.height)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .coordinateSpace(name: Self.canvasSpace)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { value in
                    if liveStroke == nil {
                        liveStroke = InkStroke(tool: tool, points: [value.location])
                    } else {
                        liveStroke?.points.append(value.location)
                    }
                }
                .onEnded { _ in
                    if let stroke = liveStroke, stroke.points.count > 1 {
                        withAnimation(.easeOut(duration: 0.2)) { strokes.append(stroke) }
                    }
                    liveStroke = nil
                }
        )
        .shadow(color: .black.opacity(0.25), radius: 8, y: 4)
        .accessibilityLabel("Summer Sound Festival flyer ink canvas")
    }

    /// Clean-room procedural festival poster: sunset gradient, striped retro sun, sound waves.
    private var flyerArtwork: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.19, green: 0.09, blue: 0.36),
                    Color(red: 0.62, green: 0.18, blue: 0.48),
                    Color(red: 0.96, green: 0.45, blue: 0.30),
                    Color(red: 1.0, green: 0.76, blue: 0.40)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            Canvas { context, size in
                // Striped retro sun.
                let sunRadius = size.width * 0.30
                let sunCenter = CGPoint(x: size.width / 2, y: size.height * 0.47)
                let sunRect = CGRect(x: sunCenter.x - sunRadius, y: sunCenter.y - sunRadius, width: sunRadius * 2, height: sunRadius * 2)
                context.drawLayer { layer in
                    layer.fill(
                        Path(ellipseIn: sunRect),
                        with: .linearGradient(
                            Gradient(colors: [Color(red: 1.0, green: 0.90, blue: 0.45), Color(red: 1.0, green: 0.48, blue: 0.36)]),
                            startPoint: CGPoint(x: sunCenter.x, y: sunRect.minY),
                            endPoint: CGPoint(x: sunCenter.x, y: sunRect.maxY)
                        )
                    )
                    layer.blendMode = .destinationOut
                    for i in 0..<6 {
                        let gap = 2.0 + CGFloat(i) * 1.4
                        let y = sunCenter.y + CGFloat(i) * sunRadius / 6 + 4
                        layer.fill(Path(CGRect(x: sunRect.minX, y: y, width: sunRect.width, height: gap)), with: .color(.black))
                    }
                }

                // Sound waves rolling across the lower third.
                for wave in 0..<4 {
                    var path = Path()
                    let baseY = size.height * (0.74 + CGFloat(wave) * 0.045)
                    let amplitude = 5.0 + CGFloat(wave) * 1.5
                    path.move(to: CGPoint(x: 0, y: baseY))
                    for x in stride(from: CGFloat(0), through: size.width, by: 4) {
                        let y = baseY + sin(x / 18 + CGFloat(wave) * 0.9) * amplitude
                        path.addLine(to: CGPoint(x: x, y: y))
                    }
                    context.stroke(path, with: .color(.white.opacity(0.22 - Double(wave) * 0.04)), lineWidth: 1.4)
                }

                // Equaliser bars along the bottom edge.
                let bars = 26
                let barWidth = size.width / CGFloat(bars)
                for i in 0..<bars {
                    let level = 0.35 + 0.65 * abs(sin(Double(i) * 0.77) * cos(Double(i) * 0.31))
                    let height = CGFloat(level) * 22
                    let rect = CGRect(x: CGFloat(i) * barWidth + 1.5, y: size.height - height, width: barWidth - 3, height: height)
                    context.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: .color(Color(red: 0.28, green: 0.10, blue: 0.36).opacity(0.55)))
                }
            }

            VStack(spacing: 0) {
                Text("RIVERSIDE ARTS COLLECTIVE PRESENTS")
                    .font(.system(size: 7.5, weight: .bold))
                    .tracking(1.6)
                    .foregroundStyle(.white.opacity(0.8))
                    .padding(.top, 16)
                Text("SUMMER SOUND")
                    .font(.system(size: 27, weight: .black, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.top, 6)
                Text("FESTIVAL")
                    .font(.system(size: 15, weight: .heavy, design: .rounded))
                    .tracking(7)
                    .foregroundStyle(Color(red: 1.0, green: 0.88, blue: 0.55))

                flyerTarget("date") {
                    Text("SAT · AUG 22 · 2026")
                        .font(.system(size: 13, weight: .heavy, design: .rounded))
                        .tracking(1.2)
                        .foregroundStyle(.white)
                }
                .padding(.top, 10)

                Text("Gates 4 PM · Music till midnight")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.top, 2)

                Spacer(minLength: 0)

                Text("Velvet Harbor · Lumen Drive · Okra Moon\nThe Quiet Static · Paper Lanterns")
                    .font(.system(size: 9, weight: .bold))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white)
                    .lineSpacing(2)

                flyerTarget("venue") {
                    Text("Riverside Amphitheater · Bay City")
                        .font(.system(size: 11.5, weight: .heavy))
                        .foregroundStyle(Color(red: 0.24, green: 0.08, blue: 0.30))
                }
                .padding(.top, 10)

                Text("Tickets $45 · All ages · Rain or shine")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(Color(red: 0.24, green: 0.08, blue: 0.30).opacity(0.75))
                    .padding(.top, 3)
                    .padding(.bottom, 30)
            }
            .shadow(color: .black.opacity(0.18), radius: 1, y: 1)
        }
    }

    /// Measures a flyer element's frame in ink-canvas coordinates so goal checks use real layout.
    private func flyerTarget<Content: View>(_ id: String, @ViewBuilder content: () -> Content) -> some View {
        content()
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .named(Self.canvasSpace))
            } action: { rect in
                targetRects[id] = rect
            }
    }

    // MARK: Side panel

    private var sidePanel: some View {
        let annotated = annotatedIDs
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                MiniFieldLabel(text: "Goal")
                Text("Circle or highlight the festival date and the venue so a friend can't miss them.")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.black.opacity(0.75))
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 6) {
                ForEach(Self.targetSpecs, id: \.id) { spec in
                    let done = annotated.contains(spec.id)
                    HStack(spacing: 7) {
                        Image(systemName: done ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(done ? PracticePalette.mint : Color.black.opacity(0.3))
                        Text(spec.label)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.black.opacity(done ? 0.85 : 0.6))
                            .strikethrough(done, color: PracticePalette.mint)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                MiniFieldLabel(text: "Tool")
                Picker("Tool", selection: $tool) {
                    ForEach(Tool.allCases) { tool in
                        Label(tool.rawValue, systemImage: tool.symbol).tag(tool)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 210)
            }

            HStack(spacing: 8) {
                Button {
                    withAnimation(.easeOut(duration: 0.2)) { _ = strokes.popLast() }
                } label: {
                    Label("Undo", systemImage: "arrow.uturn.backward")
                }
                .disabled(strokes.isEmpty)
                Button("Clear") {
                    withAnimation(.easeOut(duration: 0.2)) { strokes.removeAll() }
                }
                .disabled(strokes.isEmpty)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Spacer(minLength: 0)

            if isComplete {
                MiniAppStatusBanner(tone: .success, text: "Date and venue marked — the flyer is ready to share.")
            } else if strokes.isEmpty {
                MiniAppStatusBanner(tone: .info, text: "Drag on the flyer to draw. Loop around text, or swipe the highlighter across it.")
            } else {
                MiniAppStatusBanner(tone: .warning, text: "\(annotated.count) of \(Self.targetSpecs.count) marked — keep each loop close to its line of text.")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - 7. Video Search

/// Clean-room procedural storyboard player (sunset → city → sunrise → night sky). The goal is to
/// find and mark the frame where the sun's disc fully clears the horizon — exactly `0:14`.
struct OnboardingVideoSearch: View {
    var onCompletionChange: (Bool) -> Void

    enum Scene: Int, CaseIterable, Identifiable {
        case sunset
        case city
        case sunrise
        case night

        var id: Int { rawValue }

        var title: String {
            switch self {
            case .sunset: return "Sunset"
            case .city: return "City Lights"
            case .sunrise: return "Sunrise"
            case .night: return "Night Sky"
            }
        }

        var symbol: String {
            switch self {
            case .sunset: return "sunset.fill"
            case .city: return "building.2.fill"
            case .sunrise: return "sunrise.fill"
            case .night: return "moon.stars.fill"
            }
        }

        var tint: Color {
            switch self {
            case .sunset: return Color(red: 0.95, green: 0.50, blue: 0.32)
            case .city: return Color(red: 0.36, green: 0.34, blue: 0.70)
            case .sunrise: return Color(red: 1.0, green: 0.74, blue: 0.42)
            case .night: return Color(red: 0.12, green: 0.16, blue: 0.38)
            }
        }

        var start: Double { Double(rawValue) * OnboardingVideoSearch.sceneLength }

        static func at(_ time: Double) -> Scene {
            let index = Int(max(0, time) / OnboardingVideoSearch.sceneLength)
            return Scene(rawValue: min(index, Scene.allCases.count - 1)) ?? .night
        }
    }

    static let sceneLength: Double = 6
    static let duration: Double = sceneLength * Double(Scene.allCases.count) // 0:24
    /// Whole second (as shown by the timecode) where the sun's lower limb meets the horizon.
    static let targetSecond = 14
    /// Storyboard frame step (10 fps).
    private static let frameStep: Double = 0.1

    @State private var isPlaying = false
    @State private var anchorDate = Date()
    @State private var anchorPosition: Double = 0
    @State private var markedTime: Double?

    private var isComplete: Bool {
        markedTime.map { Int($0) == Self.targetSecond } ?? false
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isPlaying)) { context in
            let time = position(at: context.date)
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 14) {
                    player(time)
                        .frame(width: 400, height: 225)
                    sidePanel(time)
                }
                scrubber(time)
                    .frame(height: 30)
                controls(time)
                statusBanner
                Spacer(minLength: 0)
            }
        }
        .onChange(of: isComplete) { _, newValue in onCompletionChange(newValue) }
    }

    // MARK: Player

    private func player(_ time: Double) -> some View {
        let scene = Scene.at(time)
        return ZStack {
            Canvas { context, size in
                Self.drawFrame(at: time, in: &context, size: size)
            }

            VStack {
                HStack {
                    Label("SCENE \(scene.rawValue + 1) · \(scene.title.uppercased())", systemImage: scene.symbol)
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.black.opacity(0.35)))
                    Spacer()
                }
                Spacer()
                HStack {
                    Spacer()
                    Text(Self.timecode(time, tenths: true))
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 4).fill(Color.black.opacity(0.45)))
                }
            }
            .padding(8)

            if !isPlaying {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 38))
                    .foregroundStyle(.white.opacity(0.75))
                    .shadow(color: .black.opacity(0.3), radius: 6)
                    .allowsHitTesting(false)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { togglePlayback() }
        .shadow(color: .black.opacity(0.25), radius: 8, y: 4)
        .accessibilityLabel("Storyboard video, \(scene.title), \(Self.timecode(time, tenths: false))")
    }

    private func sidePanel(_ time: Double) -> some View {
        let current = Scene.at(time)
        return VStack(alignment: .leading, spacing: 9) {
            VStack(alignment: .leading, spacing: 3) {
                MiniFieldLabel(text: "Find this frame")
                Text("The moment the sun's disc fully clears the horizon.")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.black.opacity(0.75))
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 4) {
                MiniFieldLabel(text: "Scenes")
                ForEach(Scene.allCases) { scene in
                    Button {
                        seek(to: scene.start)
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: scene.symbol)
                                .frame(width: 16)
                                .foregroundStyle(scene.tint)
                            Text(scene.title)
                                .font(.system(size: 11.5, weight: scene == current ? .semibold : .regular))
                            Spacer()
                            Text(Self.timecode(scene.start, tenths: false))
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(Color.black.opacity(0.5))
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(scene == current ? PracticePalette.skyBlue.opacity(0.12) : Color.clear)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Jump to \(scene.title)")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Timeline scrubber

    private func scrubber(_ time: Double) -> some View {
        GeometryReader { geo in
            let width = geo.size.width
            let playheadX = CGFloat(time / Self.duration) * width
            ZStack(alignment: .leading) {
                HStack(spacing: 1) {
                    ForEach(Scene.allCases) { scene in
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(scene.tint.opacity(0.85))
                            Image(systemName: scene.symbol)
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.9))
                                .padding(.leading, 5)
                        }
                    }
                }
                .frame(height: 18)

                // Second ticks.
                ForEach(1..<Int(Self.duration), id: \.self) { second in
                    Rectangle()
                        .fill(Color.white.opacity(second % 6 == 0 ? 0 : 0.35))
                        .frame(width: 1, height: 6)
                        .offset(x: CGFloat(Double(second) / Self.duration) * width, y: 6)
                }

                if let markedTime {
                    let markX = CGFloat(markedTime / Self.duration) * width
                    Image(systemName: "flag.fill")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(isComplete ? PracticePalette.mint : PracticePalette.danger)
                        .offset(x: markX - 2, y: -12)
                }

                Capsule()
                    .fill(Color.white)
                    .frame(width: 4, height: 26)
                    .shadow(color: .black.opacity(0.35), radius: 2)
                    .offset(x: min(max(0, playheadX - 2), width - 4))
            }
            .frame(width: width, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let fraction = min(max(0, value.location.x / max(1, width)), 1)
                        seek(to: Double(fraction) * Self.duration)
                    }
            )
        }
        .accessibilityElement()
        .accessibilityLabel("Timeline")
        .accessibilityValue(Self.timecode(time, tenths: false))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: step(by: 1)
            case .decrement: step(by: -1)
            @unknown default: break
            }
        }
    }

    // MARK: Controls

    private func controls(_ time: Double) -> some View {
        HStack(spacing: 8) {
            Button {
                togglePlayback()
            } label: {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 12, weight: .bold))
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(PracticePalette.skyBlue))
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .help(isPlaying ? "Pause" : "Play")

            Button { step(by: -Self.frameStep) } label: { Image(systemName: "backward.frame.fill") }
                .help("Previous frame")
            Button { step(by: Self.frameStep) } label: { Image(systemName: "forward.frame.fill") }
                .help("Next frame")

            Text("\(Self.timecode(time, tenths: true)) / \(Self.timecode(Self.duration, tenths: false))")
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(Color.black.opacity(0.75))

            Spacer()

            Button {
                markedTime = Self.quantized(position(at: Date()))
            } label: {
                Label("Mark Target Frame", systemImage: "flag.fill")
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .buttonStyle(.borderedProminent)
            .tint(PracticePalette.skyBlue)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    @ViewBuilder
    private var statusBanner: some View {
        if let markedTime {
            let stamp = Self.timecode(markedTime, tenths: false)
            let scene = Scene.at(markedTime)
            if isComplete {
                MiniAppStatusBanner(tone: .success, text: "Marked \(stamp) — the sun has just cleared the horizon. Nice find!")
            } else if scene == .sunrise && Int(markedTime) < Self.targetSecond {
                MiniAppStatusBanner(tone: .warning, text: "Marked \(stamp) — the sun is still rising through the horizon. Nudge forward.")
            } else if scene == .sunrise {
                MiniAppStatusBanner(tone: .warning, text: "Marked \(stamp) — the sun is already well above the horizon. Step back a little.")
            } else {
                MiniAppStatusBanner(tone: .warning, text: "Marked \(stamp) — that's the \(scene.title.lowercased()) scene. Look for the sunrise.")
            }
        } else {
            MiniAppStatusBanner(tone: .info, text: "Play or scrub the storyboard, then press Mark Target Frame on the right moment.")
        }
    }

    // MARK: Playback logic

    private func position(at date: Date) -> Double {
        guard isPlaying else { return anchorPosition }
        let elapsed = date.timeIntervalSince(anchorDate)
        return (anchorPosition + elapsed).truncatingRemainder(dividingBy: Self.duration)
    }

    private func togglePlayback() {
        if isPlaying {
            anchorPosition = position(at: Date())
            isPlaying = false
        } else {
            if anchorPosition >= Self.duration - Self.frameStep { anchorPosition = 0 }
            anchorDate = Date()
            isPlaying = true
        }
    }

    private func seek(to time: Double) {
        isPlaying = false
        anchorPosition = Self.quantized(min(max(0, time), Self.duration - Self.frameStep))
    }

    private func step(by delta: Double) {
        seek(to: position(at: Date()) + delta)
    }

    private static func quantized(_ time: Double) -> Double {
        ((time / frameStep) + 1e-6).rounded(.down) * frameStep
    }

    private static func timecode(_ seconds: Double, tenths: Bool) -> String {
        let clamped = max(0, seconds)
        let whole = Int(clamped)
        if tenths {
            let tenth = Int(((clamped - Double(whole)) * 10 + 1e-6).rounded(.down))
            return String(format: "%d:%02d.%d", whole / 60, whole % 60, min(tenth, 9))
        }
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }

    // MARK: Procedural storyboard artwork

    private static func drawFrame(at time: Double, in context: inout GraphicsContext, size: CGSize) {
        let scene = Scene.at(time)
        let local = time - scene.start
        switch scene {
        case .sunset: drawSunset(local, time, in: &context, size: size)
        case .city: drawCity(local, time, in: &context, size: size)
        case .sunrise: drawSunrise(local, time, in: &context, size: size)
        case .night: drawNight(local, time, in: &context, size: size)
        }
    }

    private static func rgb(_ r: Double, _ g: Double, _ b: Double) -> Color {
        Color(red: r, green: g, blue: b)
    }

    private static func mix(_ a: (Double, Double, Double), _ b: (Double, Double, Double), _ p: Double) -> Color {
        let t = min(max(p, 0), 1)
        return Color(red: a.0 + (b.0 - a.0) * t, green: a.1 + (b.1 - a.1) * t, blue: a.2 + (b.2 - a.2) * t)
    }

    /// Deterministic 0…1 hash for stable procedural layouts.
    private static func hash(_ n: Int) -> Double {
        let x = sin(Double(n) * 12.9898) * 43758.5453
        return x - floor(x)
    }

    private static func circle(_ center: CGPoint, _ radius: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    }

    private static func fillSky(_ colors: [Color], to horizon: CGFloat, in context: inout GraphicsContext, size: CGSize) {
        context.fill(
            Path(CGRect(x: 0, y: 0, width: size.width, height: horizon)),
            with: .linearGradient(Gradient(colors: colors), startPoint: .zero, endPoint: CGPoint(x: 0, y: horizon))
        )
    }

    private static func fillSea(top: Color, bottom: Color, from horizon: CGFloat, in context: inout GraphicsContext, size: CGSize) {
        context.fill(
            Path(CGRect(x: 0, y: horizon, width: size.width, height: size.height - horizon)),
            with: .linearGradient(Gradient(colors: [top, bottom]), startPoint: CGPoint(x: 0, y: horizon), endPoint: CGPoint(x: 0, y: size.height))
        )
    }

    /// Sun disc + glow, clipped to the sky so it visibly rises / sinks through the horizon.
    private static func drawSun(center: CGPoint, radius: CGFloat, color: Color, horizon: CGFloat, in context: inout GraphicsContext, size: CGSize) {
        var sky = context
        sky.clip(to: Path(CGRect(x: 0, y: 0, width: size.width, height: horizon)))
        sky.fill(
            circle(center, radius * 2.8),
            with: .radialGradient(Gradient(colors: [color.opacity(0.55), color.opacity(0)]), center: center, startRadius: radius * 0.8, endRadius: radius * 2.8)
        )
        sky.fill(circle(center, radius), with: .color(color))
    }

    private static func drawReflection(x: CGFloat, width: CGFloat, color: Color, strength: Double, time: Double, horizon: CGFloat, in context: inout GraphicsContext, size: CGSize) {
        guard strength > 0.01 else { return }
        let rows = 7
        let spacing = (size.height - horizon - 8) / CGFloat(rows)
        for i in 0..<rows {
            let shimmer = 0.75 + 0.25 * sin(time * 3.2 + Double(i) * 1.3)
            let w = width * CGFloat((1 - Double(i) * 0.09) * shimmer)
            let y = horizon + 5 + CGFloat(i) * spacing
            context.fill(
                Path(roundedRect: CGRect(x: x - w / 2, y: y, width: w, height: 2.2), cornerRadius: 1.1),
                with: .color(color.opacity(strength * (1 - Double(i) * 0.1)))
            )
        }
    }

    private static func drawSunset(_ local: Double, _ time: Double, in context: inout GraphicsContext, size: CGSize) {
        let p = local / sceneLength
        let horizon = size.height * 0.64
        fillSky(
            [mix((0.30, 0.18, 0.46), (0.16, 0.10, 0.32), p), mix((0.90, 0.40, 0.40), (0.62, 0.26, 0.42), p), mix((1.0, 0.70, 0.34), (0.92, 0.42, 0.30), p)],
            to: horizon, in: &context, size: size
        )
        let radius = size.height * 0.085
        let sunY = horizon - size.height * 0.24 + (size.height * 0.24 + radius) * CGFloat(p)
        let sunColor = rgb(1.0, 0.78, 0.40)
        drawSun(center: CGPoint(x: size.width * 0.42, y: sunY), radius: radius, color: sunColor, horizon: horizon, in: &context, size: size)
        fillSea(top: rgb(0.40, 0.20, 0.40), bottom: rgb(0.10, 0.07, 0.22), from: horizon, in: &context, size: size)
        drawReflection(x: size.width * 0.42, width: radius * 2.2, color: sunColor, strength: 0.65 * (1 - p), time: time, horizon: horizon, in: &context, size: size)
    }

    private static func drawCity(_ local: Double, _ time: Double, in context: inout GraphicsContext, size: CGSize) {
        let ground = size.height * 0.84
        fillSky([rgb(0.06, 0.08, 0.22), rgb(0.20, 0.18, 0.44), rgb(0.56, 0.36, 0.54)], to: ground, in: &context, size: size)

        var x: CGFloat = -4
        var index = 0
        while x < size.width {
            let buildingWidth = size.width * CGFloat(0.06 + 0.05 * hash(index))
            let buildingHeight = size.height * CGFloat(0.22 + 0.42 * hash(index + 17))
            let rect = CGRect(x: x, y: ground - buildingHeight, width: buildingWidth - 3, height: buildingHeight)
            context.fill(Path(rect), with: .color(rgb(0.08, 0.09, 0.19)))

            let columns = max(1, Int((rect.width - 6) / 7))
            let rows = max(1, Int((rect.height - 10) / 9))
            for row in 0..<rows {
                for column in 0..<columns {
                    let flicker = Int(time * 0.8 + hash(index * 7 + row) * 4)
                    guard hash(index * 131 + row * 17 + column * 7 + flicker) > 0.52 else { continue }
                    let window = CGRect(x: rect.minX + 4 + CGFloat(column) * 7, y: rect.minY + 6 + CGFloat(row) * 9, width: 3.5, height: 4.5)
                    context.fill(Path(window), with: .color(rgb(1.0, 0.84, 0.48).opacity(0.85)))
                }
            }
            x += buildingWidth
            index += 1
        }

        context.fill(Path(CGRect(x: 0, y: ground, width: size.width, height: size.height - ground)), with: .color(rgb(0.04, 0.04, 0.09)))
        for car in 0..<3 {
            let span = Double(size.width) + 40
            let carX = CGFloat((time * 70 + Double(car) * 150).truncatingRemainder(dividingBy: span)) - 20
            let laneY = ground + (size.height - ground) * (car.isMultiple(of: 2) ? 0.35 : 0.65)
            let tint = car.isMultiple(of: 2) ? rgb(1.0, 0.35, 0.30) : rgb(1.0, 0.95, 0.80)
            context.fill(Path(roundedRect: CGRect(x: carX, y: laneY - 1.5, width: 16, height: 3), cornerRadius: 1.5), with: .color(tint.opacity(0.9)))
        }
    }

    private static func drawSunrise(_ local: Double, _ time: Double, in context: inout GraphicsContext, size: CGSize) {
        let p = local / sceneLength
        let horizon = size.height * 0.64
        fillSky(
            [mix((0.10, 0.12, 0.32), (0.38, 0.58, 0.88), p), mix((0.50, 0.36, 0.58), (0.92, 0.72, 0.62), p), mix((0.96, 0.58, 0.40), (1.0, 0.86, 0.62), p)],
            to: horizon, in: &context, size: size
        )
        // Rises one radius per second: lower limb touches the horizon exactly at 0:14 (local 2.0 s).
        let radius = size.height * 0.08
        let centerY = horizon + radius - radius * CGFloat(local)
        let sunColor = rgb(1.0, 0.85, 0.46)
        drawSun(center: CGPoint(x: size.width * 0.6, y: centerY), radius: radius, color: sunColor, horizon: horizon, in: &context, size: size)
        fillSea(top: mix((0.30, 0.26, 0.46), (0.40, 0.56, 0.78), p), bottom: rgb(0.08, 0.10, 0.24), from: horizon, in: &context, size: size)
        drawReflection(x: size.width * 0.6, width: radius * 2.2, color: sunColor, strength: min(0.7, local * 0.3), time: time, horizon: horizon, in: &context, size: size)
        context.fill(Path(CGRect(x: 0, y: horizon - 0.5, width: size.width, height: 1)), with: .color(.white.opacity(0.35)))
    }

    private static func drawNight(_ local: Double, _ time: Double, in context: inout GraphicsContext, size: CGSize) {
        let horizon = size.height * 0.80
        fillSky([rgb(0.01, 0.02, 0.07), rgb(0.04, 0.06, 0.18), rgb(0.11, 0.13, 0.30)], to: horizon, in: &context, size: size)

        for i in 0..<70 {
            let point = CGPoint(x: CGFloat(hash(i)) * size.width, y: CGFloat(hash(i + 500)) * horizon * 0.92)
            let twinkle = 0.5 + 0.5 * sin(time * (1.5 + hash(i + 900) * 2) + Double(i))
            let radius = CGFloat(0.6 + hash(i + 300) * 1.1)
            context.fill(circle(point, radius), with: .color(.white.opacity(0.3 + 0.7 * twinkle)))
        }

        let moonCenter = CGPoint(x: size.width * 0.78, y: size.height * 0.24)
        let moonRadius = size.height * 0.08
        context.drawLayer { layer in
            layer.fill(circle(moonCenter, moonRadius), with: .color(rgb(0.96, 0.94, 0.86)))
            layer.blendMode = .destinationOut
            layer.fill(circle(CGPoint(x: moonCenter.x + moonRadius * 0.45, y: moonCenter.y - moonRadius * 0.15), moonRadius * 0.92), with: .color(.black))
        }

        if local >= 2.5 && local <= 3.3 {
            let q = (local - 2.5) / 0.8
            let head = CGPoint(x: size.width * CGFloat(0.15 + q * 0.35), y: size.height * CGFloat(0.12 + q * 0.18))
            let tail = CGPoint(x: head.x - 34, y: head.y - 17)
            var streak = Path()
            streak.move(to: tail)
            streak.addLine(to: head)
            context.stroke(
                streak,
                with: .linearGradient(Gradient(colors: [.white.opacity(0), .white.opacity(1 - q * 0.6)]), startPoint: tail, endPoint: head),
                style: StrokeStyle(lineWidth: 1.6, lineCap: .round)
            )
        }

        var hills = Path()
        hills.move(to: CGPoint(x: 0, y: size.height))
        hills.addLine(to: CGPoint(x: 0, y: horizon))
        hills.addCurve(
            to: CGPoint(x: size.width, y: horizon + 6),
            control1: CGPoint(x: size.width * 0.3, y: horizon - 22),
            control2: CGPoint(x: size.width * 0.62, y: horizon + 20)
        )
        hills.addLine(to: CGPoint(x: size.width, y: size.height))
        hills.closeSubpath()
        context.fill(hills, with: .color(rgb(0.02, 0.03, 0.08)))
    }
}
