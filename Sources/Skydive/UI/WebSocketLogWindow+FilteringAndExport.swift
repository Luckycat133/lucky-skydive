import AppKit
import SkydiveSupport
import SkydiveTransceiver
import SwiftUI

enum InspectorTab: String, CaseIterable, Identifiable {
    case events
    case context
    case health

    var id: String { rawValue }

    var title: String {
        switch self {
        case .events: return "Event Stream"
        case .context: return "Context Window"
        case .health: return "Latency & Health"
        }
    }
}

// MARK: - Event Stream

struct EventStreamTab: View {
    let log: WebSocketLogModel
    let searchText: String

    var body: some View {
        let visible = log.filteredEntries(matching: searchText)
        if visible.isEmpty {
            if log.entries.isEmpty {
                ContentUnavailableView(
                    "No Session Activity Yet",
                    systemImage: "waveform.path.ecg",
                    description: Text("Submit an instruction or start Voice Mode to inspect live frames, model reasoning, commands, and AVAS latency timings.")
                )
            } else {
                ContentUnavailableView.search(text: searchText)
            }
        } else {
            ScrollViewReader { proxy in
                List(visible) { entry in
                    TimelineLogRow(entry: entry, showTiming: log.showTimings, rawMode: log.rawMode)
                        .id(entry.id)
                }
                .listStyle(.inset)
                .onChange(of: log.entries.count) { _, _ in
                    guard searchText.isEmpty, let last = log.filteredEntries.last else { return }
                    withAnimation {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
        }
    }
}

struct TimelineLogRow: View {
    let entry: SessionLogEntry
    let showTiming: Bool
    let rawMode: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(entry.channel.badgeColor)
                .frame(width: 8, height: 8)
                .padding(.top, 5)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    ChannelBadge(channel: entry.channel)

                    Text(entry.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .textSelection(.enabled)
                        .lineLimit(rawMode ? 1 : nil)

                    Spacer()

                    Text(entry.timestamp, format: .dateTime.hour().minute().second())
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }

                if rawMode {
                    Text(entry.rawRepresentation)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                } else if !entry.detail.isEmpty {
                    Text(entry.detail)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }

                if let thumbnail = entry.thumbnailJPEG {
                    FrameThumbnailButton(
                        jpeg: thumbnail,
                        cacheKey: entry.id.uuidString,
                        caption: entry.title,
                        timestamp: entry.timestamp,
                        size: CGSize(width: 128, height: 80)
                    )
                }

                if showTiming, let t = entry.timing {
                    AVASTimingBar(sample: t)
                }
            }
        }
        .padding(.vertical, 4)
    }
}


struct FilterPill: View {
    let title: String
    let systemImage: String
    let tint: Color
    @Binding var isOn: Bool

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            Label(title, systemImage: systemImage)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 9)
                .padding(.vertical, 3.5)
                .foregroundStyle(isOn ? tint : Color.secondary)
                .background(isOn ? tint.opacity(0.16) : Color.primary.opacity(0.05), in: Capsule())
                .overlay(Capsule().strokeBorder(isOn ? tint.opacity(0.35) : Color.clear))
        }
        .buttonStyle(.plain)
        .help(isOn ? "Hide \(title)" : "Show \(title)")
    }
}

struct InspectorSearchField: View {
    @Binding var text: String

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            TextField("Search", text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 11.5))
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

struct MetricPill: View {
    let label: String
    let value: String
    let tint: Color

    var body: some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(tint == .secondary ? Color.primary : tint)
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(Color.primary.opacity(0.06), in: Capsule())
    }
}

struct ChannelBadge: View {
    let channel: SessionLogChannel

    var body: some View {
        Text(channel.rawValue.uppercased())
            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
            .foregroundStyle(channel.badgeColor)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(channel.badgeColor.opacity(0.14), in: Capsule())
    }
}

extension SessionLogChannel {
    var badgeColor: Color {
        switch self {
        case .user: return Color(red: 53/255, green: 102/255, blue: 240/255)
        case .assistant: return .indigo
        case .thinking: return .purple
        case .command: return .teal
        case .safety: return .orange
        case .system: return .gray
        case .error: return .red
        }
    }
}

// MARK: - Captured frame thumbnails

@MainActor
private enum FrameThumbnailCache {
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 160
        return cache
    }()

    static func image(for key: String, jpeg: Data) -> NSImage? {
        if let cached = cache.object(forKey: key as NSString) { return cached }
        guard let image = NSImage(data: jpeg) else { return nil }
        cache.setObject(image, forKey: key as NSString)
        return image
    }
}

/// Inline clickable captured-frame preview that opens an enlarged popover.
struct FrameThumbnailButton: View {
    let jpeg: Data
    let cacheKey: String
    let caption: String
    let timestamp: Date
    let size: CGSize

    @State private var isEnlarged = false

    var body: some View {
        if let image = FrameThumbnailCache.image(for: cacheKey, jpeg: jpeg) {
            Button {
                isEnlarged = true
            } label: {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size.width, height: size.height)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.15))
                    )
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(4)
                            .background(.black.opacity(0.45), in: Circle())
                            .padding(4)
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Click to enlarge captured frame")
            .popover(isPresented: $isEnlarged, arrowEdge: .trailing) {
                EnlargedFrameView(image: image, caption: caption, timestamp: timestamp)
            }
        } else {
            Label("Frame unavailable (\(jpeg.count) bytes)", systemImage: "photo.badge.exclamationmark")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}

private struct EnlargedFrameView: View {
    let image: NSImage
    let caption: String
    let timestamp: Date

    var body: some View {
        let natural = image.size
        let scale = min(1, 760 / max(1, natural.width), 480 / max(1, natural.height))
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(caption)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer()
                Text(timestamp, format: .dateTime.hour().minute().second())
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Text("\(Int(natural.width))×\(Int(natural.height))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.tertiary)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.writeObjects([image])
                } label: {
                    Label("Copy Image", systemImage: "doc.on.doc")
                }
                .controlSize(.small)
            }
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(
                    width: max(240, natural.width * scale),
                    height: max(150, natural.height * scale)
                )
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .padding(14)
    }
}

// MARK: - AVAS timing bar

private struct AVASTimingBar: View {
    let sample: CommandTimingSample

    var body: some View {
        let total = max(1.0, sample.totalMs)
        let capFrac = max(0.04, sample.captureToReadyMs / total)
        let readyFrac = max(0.04, sample.readyToStartMs / total)
        let execFrac = max(0.04, sample.executionMs / total)
        let norm = capFrac + readyFrac + execFrac

        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { geo in
                HStack(spacing: 2) {
                    RoundedRectangle(cornerRadius: 2.5)
                        .fill(Color.blue.opacity(0.85))
                        .frame(width: geo.size.width * (capFrac / norm))
                    RoundedRectangle(cornerRadius: 2.5)
                        .fill(Color.purple.opacity(0.85))
                        .frame(width: geo.size.width * (readyFrac / norm))
                    RoundedRectangle(cornerRadius: 2.5)
                        .fill(Color.green.opacity(0.85))
                        .frame(width: geo.size.width * (execFrac / norm))
                }
            }
            .frame(height: 5)

            HStack(spacing: 12) {
                Label(String(format: "model %.0fms", sample.captureToReadyMs), systemImage: "circle.fill")
                    .foregroundStyle(.blue)
                Label(String(format: "queue %.0fms", sample.readyToStartMs), systemImage: "circle.fill")
                    .foregroundStyle(.purple)
                Label(String(format: "exec %.0fms", sample.executionMs), systemImage: "circle.fill")
                    .foregroundStyle(.green)
                Spacer()
                Text(String(format: "total %.0fms", sample.totalMs))
                    .foregroundStyle(.secondary)
                    .bold()
            }
            .font(.system(size: 10, design: .monospaced))
        }
        .padding(.top, 2)
    }
}
