import SwiftUI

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

