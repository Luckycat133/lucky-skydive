import Foundation

extension VisionTurnClient {
    /// Determines whether a teardown generation still matches the active session.
    static func isGenerationCurrent(_ captured: UInt64, guardState: SessionTeardownGuard) -> Bool {
        guardState.shouldExecuteTeardown(forCapturedGeneration: captured)
    }
}
