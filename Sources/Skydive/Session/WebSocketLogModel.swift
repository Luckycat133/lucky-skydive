import Foundation
import Observation
import SkydiveSupport

public enum SessionLogChannel: String, Codable, CaseIterable, Sendable {
    case user
    case assistant
    case thinking
    case command
    case safety
    case system
    case error
}

public struct SessionLogEntry: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let channel: SessionLogChannel
    public let title: String
    public let detail: String
    public let timing: CommandTimingSample?

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        channel: SessionLogChannel,
        title: String,
        detail: String = "",
        timing: CommandTimingSample? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.channel = channel
        self.title = title
        self.detail = detail
        self.timing = timing
    }
}

@MainActor
@Observable
public final class WebSocketLogModel {
    public private(set) var entries: [SessionLogEntry] = []
    public var showReasoning: Bool = true
    public var showCommands: Bool = true
    public var showTimings: Bool = true

    public init() {}

    public var filteredEntries: [SessionLogEntry] {
        entries.filter { entry in
            switch entry.channel {
            case .thinking: return showReasoning
            case .command: return showCommands
            default: return true
            }
        }
    }

    public func append(
        channel: SessionLogChannel,
        title: String,
        detail: String = "",
        timing: CommandTimingSample? = nil
    ) {
        entries.append(SessionLogEntry(channel: channel, title: title, detail: detail, timing: timing))
        if entries.count > 1000 {
            entries.removeFirst(entries.count - 1000)
        }
    }

    public func clear() {
        entries.removeAll()
    }
}
