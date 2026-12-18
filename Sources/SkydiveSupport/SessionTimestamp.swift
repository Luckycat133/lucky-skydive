import Foundation
import Darwin

public struct SessionTimestamp: Codable, Hashable, Sendable {
    public let nanoseconds: UInt64
    public let microseconds: UInt64
    public let date: Date

    public init(date: Date = Date(), nanoseconds: UInt64 = DispatchTime.now().uptimeNanoseconds) {
        self.date = date
        self.nanoseconds = nanoseconds
        self.microseconds = nanoseconds / 1_000
    }

    public var ntpMilliseconds: Int64 {
        Int64(date.timeIntervalSince1970 * 1000.0)
    }

    public func elapsedMilliseconds(to end: SessionTimestamp) -> Double {
        guard end.nanoseconds >= nanoseconds else { return 0 }
        return Double(end.nanoseconds - nanoseconds) / 1_000_000.0
    }
}

public enum AVASStage: String, Codable, CaseIterable, Sendable {
    case submitToReady
    case submitToAccepted
    case acceptedToReady
    case captureToReady
    case readyToStart
    case execution
    case videoQueueToSend
    case sendToFirstToken
    case firstToken
    case betweenTokens
}

public struct CommandTimingSample: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let commandSummary: String
    public let captureToReadyMs: Double
    public let readyToStartMs: Double
    public let executionMs: Double
    public let observedAt: Date

    public init(
        id: String,
        commandSummary: String,
        captureToReadyMs: Double,
        readyToStartMs: Double,
        executionMs: Double,
        observedAt: Date = Date()
    ) {
        self.id = id
        self.commandSummary = commandSummary
        self.captureToReadyMs = captureToReadyMs
        self.readyToStartMs = readyToStartMs
        self.executionMs = executionMs
        self.observedAt = observedAt
    }

    public var totalMs: Double {
        captureToReadyMs + readyToStartMs + executionMs
    }
}

public struct EngineStatisticsSnapshot: Codable, Sendable {
    public var inputTokens: Int = 0
    public var reasoningTokens: Int = 0
    public var outputTokens: Int = 0
    public var turns: Int = 0
    public var completedActions: Int = 0
    public var sentFrames: Int = 0
    public var audioSamples: Int = 0
    public var networkRTTMs: Double = 0
    public var averageFirstTokenMs: Double = 0
    public var averageExecutionMs: Double = 0
    public var recentTimings: [CommandTimingSample] = []

    public init() {}
}
