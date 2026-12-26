import SwiftUI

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

