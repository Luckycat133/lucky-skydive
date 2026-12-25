import AccessibilitySupport
import AppKit
import AVFoundation
import DesktopCapture
import DesktopControl
import Foundation
import Observation
import SkyPermissions
import SkydiveSupport
import SkydiveTransceiver

public enum GlassForm: String, Sendable {
    case orb
    case collapsed
    case expanded
}

public enum SessionRunState: String, Sendable {
    case idle
    case connecting
    case listening
    case working
    case paused
    case error
}

/// Central Skydive desktop session coordinator mirroring `Skydive.DesktopSession`.
@MainActor
@Observable
public final class DesktopSession {
    public var preferences: SkydivePreferences
    public var permissions: PermissionManager
    public var log: WebSocketLogModel
    public let sounds = ComposerVoiceSounds()
    public let agentLink = AgentLink()

    public var glassForm: GlassForm = .expanded
    public var runState: SessionRunState = .idle
    public var isComposerVisible: Bool = false
    public var draftText: String = ""
    public var promptHistory: [String] = []
    public var pendingAttachments: [ComposerAttachment] = []
    public var showsUsagePlatter: Bool = false

    /// Active profile's reasoning effort level, persisted back into `preferences.profiles`.
    public var activeReasoningEffort: ReasoningEffort {
        get { preferences.activeProfile.effectiveReasoningEffort }
        set {
            let idx = preferences.profiles.firstIndex(where: { $0.id == preferences.selectedProfileID })
                ?? (preferences.profiles.isEmpty ? nil : 0)
            guard let idx, preferences.profiles[idx].reasoningEffort != newValue else { return }
            preferences.profiles[idx].reasoningEffort = newValue
        }
    }

    // Live audio / Blossom surface reactive state
    public var isVoiceActive: Bool = false
    public var isLocalVoiceMode: Bool = false
    public var isTranscribingLocalVoice: Bool = false
    public var isMicrophoneMuted: Bool = false
    public var speechLevel: Float = 0
    public var isUserSpeaking: Bool = false
    public var isAssistantSpeaking: Bool = false

    // Live HUD activity state
    public var activeTask: SessionTaskRecord?
    public var queuedTasks: [SessionTaskRecord] = []
    public var pausedTasks: [SessionTaskRecord] = []
    public var recentTasks: [SessionTaskRecord] = []
    public var savedNotes: [NoteFileRecord] = []
    public var statusHeadline: String = "Ready"
    public var lastAssistantReply: String = ""
    public var noticeMessage: String?
    public var pendingIssueRecovery: ComposerIssueRecovery?
    public var annotationCount: Int = 0
    public var statistics = EngineStatisticsSnapshot()

    /// Compact live session usage summary (`ProductUsage` / `SessionUsage`) derived from
    /// engine telemetry and the active provider model.
    public var sessionUsageSummary: SessionUsageSummary {
        let timingSeconds = statistics.recentTimings.suffix(64).reduce(0.0) { $0 + ($1.totalMs / 1000.0) }
        let inFlightSeconds = activeTurnStartedAt.map { max(0, Date().timeIntervalSince($0)) } ?? 0
        let activeSeconds = max(accumulatedActiveSeconds + inFlightSeconds, timingSeconds)
        return SessionUsageSummary.from(
            statistics: statistics,
            modelName: preferences.activeProfile.model,
            cachedTokens: accumulatedCachedTokens,
            estimatedActiveSeconds: activeSeconds
        )
    }

    // Interactive safety & click pacing prompts
    public var pendingGuardianAssessment: GuardianAssessment?
    public var pendingClickReview: PendingClickReview?

    /// True while Skydive is driving the desktop: during a text-vision loop **or** while the
    /// realtime voice tool worker is executing tool calls. Physical takeover keys off this
    /// (not just `runState == .working`, which is never set in voice mode).
    public internal(set) var isAgentActing: Bool = false

    // Core subsystems (internal where shared with `DesktopSession+Voice.swift`)
    let screenCapture = ScreenCaptureEngine()
    let audioEngine = DesktopAudioEngine()
    let recorder = DesktopRecording()
    let desktopInput = DesktopInput()
    let drawingOverlay = DesktopDrawingOverlay()
    let cursorOverlay = SkydiveCursorOverlay()
    let physicalMonitor = PhysicalInputMonitor()
    let axInspector = UIElementTreeInspector()
    let guardianClient = GuardianDecisionClient()
    let localASRClient = LocalQwenASRClient()
    let utteranceAccumulator = VoiceUtteranceAccumulator(sampleRate: 16_000, silenceCommitMs: 850)
    let localSpeaker = LocalVoiceSpeaker()
    let metadataBuilder = PromptMetadataBuilder()
    public let borrowedFocus = BorrowedFocusController()

    var taskStore: TaskStore?
    var visionClient: VisionTurnClient?
    var realtimeTransceiver: RealtimeVoiceTransceiver?
    var activeRunTask: Task<Void, Never>?
    let guardianGate = GuardianApprovalGate()
    var activeVisionRunToken: UUID?
    var teardownGuard = SessionTeardownGuard()
    var pendingTeardownTask: Task<Void, Never>?
    var localVoiceGeneration: UInt64 = 0

    public let steeringMailbox = SteeringMailbox()
    var pendingRegionCropAttachments: [ComposerAttachment] = []
    var pendingStateSyncNotes: [String] = []
    var interruptedForLiveSteering: Bool = false

    // Serialized realtime voice tool execution (FIFO, single worker).
    struct PendingVoiceToolCall {
        let call: ProposedToolCall
        let receivedAt: SessionTimestamp
    }
    var pendingVoiceToolCalls: [PendingVoiceToolCall] = []
    var voiceToolWorkerTask: Task<Void, Never>?
    var voiceToolWorkerID: UUID?
    var isExecutingVoiceTool = false
    /// Set when the user physically takes over during voice mode; cleared on the next user turn.
    var voiceToolsSuspended = false
    var realtimeProvider: EngineProviderKind?
    private var lastFrameSentAt: Date = .distantPast
    var currentGoalPrompt: String = ""
    var latestAXContext: String = ""
    var queuedTaskAttachments: [Int: [ComposerAttachment]] = [:]
    var accumulatedCachedTokens: Int = 0
    var accumulatedActiveSeconds: TimeInterval = 0
    var activeTurnStartedAt: Date?

    public init(
        preferences: SkydivePreferences? = nil,
        permissions: PermissionManager? = nil,
        log: WebSocketLogModel? = nil
    ) {
        self.preferences = preferences ?? SkydivePreferences()
        self.permissions = permissions ?? PermissionManager()
        self.log = log ?? WebSocketLogModel()

        self.taskStore = try? TaskStore()
        wireSubsystems()
        Task {
            if let recovered = try? await taskStore?.recoverInterruptedTasks(), recovered > 0 {
                self.log.append(
                    channel: .system,
                    title: "Recovered \(recovered) interrupted task\(recovered == 1 ? "" : "s")",
                    detail: "Marked as paused — resume anytime from Memory & Notes."
                )
            }
            await reloadTasksAndNotes()
        }
    }

    public func bootstrap() {
        permissions.refresh()
        NSApp.setActivationPolicy(preferences.showInDock ? .regular : .accessory)
        applyPreferencesToSubsystems()
        agentLink.register(launcher: preferences.launcherShortcut, stop: preferences.stopShortcut)
        _ = physicalMonitor.start()
        if VisionTurnClient.isLocalLoopbackEndpoint(preferences.activeProfile.baseURL) {
            Task { @MainActor [weak self] in
                await self?.preferences.refreshModelsForActiveProfile()
            }
        }
    }

    public func applyPreferencesToSubsystems() {
        desktopInput.settings = preferences.inputSettings
        drawingOverlay.smoothingEnabled = preferences.drawingSmoothing
        drawingOverlay.rasterSpeedMultiplier = preferences.drawingSpeedMultiplier
        cursorOverlay.treatment = preferences.cursorTreatment
        audioEngine.meter.updatePreset(preferences.blossomTiming)
        utteranceAccumulator.updateSilenceCommitMs(preferences.localVoiceASR.silenceCommitMilliseconds)
    }

    private func wireSubsystems() {
        desktopInput.onCursorMove = { [weak self] pt in
            Task { @MainActor in
                guard let self, self.runState != .idle, self.runState != .paused else { return }
                self.cursorOverlay.updatePosition(pt)
            }
        }
        desktopInput.onCursorClick = { [weak self] pt, btn in
            Task { @MainActor in
                guard let self, self.runState != .idle, self.runState != .paused else { return }
                self.cursorOverlay.triggerClickRipple(at: pt, button: btn)
            }
        }
        desktopInput.onCursorRestoreRequested = { [weak self] in
            Task { @MainActor in
                self?.cursorOverlay.restoreSystemCursorIfNeeded()
            }
        }
        desktopInput.onDrawingCommand = { [weak self] drawing in
            Task { @MainActor in
                guard let self else { return }
                var normalized = drawing
                if normalized.pictureSize == nil {
                    normalized.pictureSize = self.screenCapture.currentLatestFrame?.primaryViewportSize ?? self.desktopInput.pictureSize
                }
                if let frame = self.screenCapture.currentLatestFrame {
                    self.attachOverlay(toDisplayID: frame.displayID, displayUUID: frame.displayUUID)
                }
                self.drawingOverlay.addDrawing(normalized)
            }
        }
        desktopInput.onInkCommand = { [weak self] stroke in
            Task { @MainActor in
                guard let self else { return }
                if let frame = self.screenCapture.currentLatestFrame {
                    self.attachOverlay(toDisplayID: frame.displayID, displayUUID: frame.displayUUID)
                }
                let pic = self.screenCapture.currentLatestFrame?.primaryViewportSize ?? self.desktopInput.pictureSize
                self.drawingOverlay.addInkStroke(stroke, pictureSize: pic)
            }
        }
        desktopInput.onClearAnnotations = { [weak self] id in
            Task { @MainActor in
                self?.drawingOverlay.clear(id: id)
            }
        }
        desktopInput.onPendingClickReview = { [weak self] review in
            Task { @MainActor in
                self?.pendingClickReview = review
                self?.physicalMonitor.isClickReviewPending = (review != nil)
            }
        }
        drawingOverlay.onAnnotationsChanged = { [weak self] count in
            self?.annotationCount = count
        }

        audioEngine.onMeterReading = { [weak self] reading in
            Task { @MainActor in
                guard let self else { return }
                self.speechLevel = reading.level
                let wasSpeaking = self.isUserSpeaking
                self.isUserSpeaking = reading.isSpeaking
                if !wasSpeaking && reading.isSpeaking {
                    self.localSpeaker.stop()
                }
            }
        }
        localSpeaker.onSpeakingStateChanged = { [weak self] speaking in
            guard let self else { return }
            self.isAssistantSpeaking = speaking
            self.audioEngine.meter.setAssistantSpeaking(speaking)
        }
        audioEngine.onPCM16ChunkWithVAD = { [weak self] chunk, rate, isSpeaking in
            guard let self else { return }
            Task { @MainActor in
                if self.isLocalVoiceMode {
                    guard !self.isTranscribingLocalVoice else { return }
                    let capturedGen = self.localVoiceGeneration
                    if let completedPCM = self.utteranceAccumulator.append(pcm16Chunk: chunk, isSpeaking: isSpeaking) {
                        await self.handleLocalVoiceUtterance(
                            completedPCM,
                            sampleRate: rate,
                            capturedVoiceGeneration: capturedGen
                        )
                    }
                } else {
                    await self.realtimeTransceiver?.sendMicrophonePCM16(chunk, sampleRate: rate)
                }
            }
        }
        audioEngine.onAudioError = { [weak self] err in
            Task { @MainActor in
                self?.log.append(channel: .error, title: "Audio engine error", detail: err.localizedDescription)
            }
        }

        screenCapture.onSampleBuffer = { [weak self] sampleBuffer in
            self?.recorder.appendVideoSample(sampleBuffer)
        }
        screenCapture.onFrame = { [weak self] frame in
            guard let self else { return }
            Task { @MainActor in
                self.desktopInput.updateGeometry(displayBounds: frame.displayBounds, pictureSize: frame.primaryViewportSize)
                self.attachOverlay(toDisplayID: frame.displayID, displayUUID: frame.displayUUID)
                if self.isVoiceActive, !self.isLocalVoiceMode, Date().timeIntervalSince(self.lastFrameSentAt) >= 1.0 {
                    self.lastFrameSentAt = Date()
                    self.statistics.sentFrames += 1
                    await self.realtimeTransceiver?.sendVideoFrame(frame)
                }
            }
        }

        physicalMonitor.onDoubleEscape = { [weak self] in
            self?.stopEverything(reason: "Escape pressed twice")
        }
        physicalMonitor.onPhysicalInterruption = { [weak self] reason in
            self?.pauseForUserInterruption(reason: reason)
        }
        physicalMonitor.onPacingTab = { [weak self] in
            self?.continuePendingClick()
        }

        agentLink.onStopShortcut = { [weak self] in
            self?.stopEverything(reason: "Stop shortcut pressed")
        }
        agentLink.onProblem = { [weak self] msg in
            self?.noticeMessage = msg
        }
    }

    // MARK: - Composer Attachments (`PendingAppAttachments`)

    public func attachFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        var queue = ComposerAttachmentQueue(items: pendingAttachments)
        var addedCount = 0
        var duplicateCount = 0
        var unreadableCount = 0
        var limitMessage: String?

        for url in urls {
            guard let attachment = ComposerAttachment.fromFileURL(url) else {
                unreadableCount += 1
                continue
            }
            switch queue.add(attachment) {
            case .added:
                addedCount += 1
            case .duplicate:
                duplicateCount += 1
            case .maxCountReached(let maxCount):
                limitMessage = "You can attach up to \(maxCount) files at once."
            case .maxTotalBytesReached(let maxBytes):
                limitMessage = "Attachments exceed the \(ComposerAttachment.formatByteCount(maxBytes)) limit."
            }
        }

        pendingAttachments = queue.items
        if let limitMessage {
            noticeMessage = limitMessage
        } else if addedCount == 0 && unreadableCount > 0 {
            noticeMessage = unreadableCount == 1
                ? "Couldn’t attach that item (folders and unreadable files aren’t supported)."
                : "Couldn’t attach \(unreadableCount) items."
        } else if addedCount == 0 && duplicateCount > 0 {
            noticeMessage = duplicateCount == 1 ? "That file is already attached." : "Those files are already attached."
        } else if addedCount > 0 {
            noticeMessage = nil
        }
    }

    @discardableResult
    public func attachImageData(_ data: Data, name: String? = nil) -> Bool {
        let resolvedName: String
        if let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            resolvedName = name
        } else {
            let nextIndex = pendingAttachments.filter(\.isImage).count + 1
            resolvedName = nextIndex == 1 ? "Pasted Image.jpg" : "Pasted Image \(nextIndex).jpg"
        }
        guard let attachment = ComposerAttachment.fromImageData(data, name: resolvedName) else {
            noticeMessage = "Couldn’t decode image attachment."
            return false
        }
        return enqueueSingleAttachment(attachment)
    }

    @discardableResult
    public func attachTextSnippet(_ text: String, name: String? = nil) -> Bool {
        let resolvedName: String
        if let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            resolvedName = name
        } else {
            let nextIndex = pendingAttachments.filter(\.isText).count + 1
            resolvedName = nextIndex == 1 ? "Snippet.txt" : "Snippet \(nextIndex).txt"
        }
        guard let attachment = ComposerAttachment.fromTextSnippet(text, name: resolvedName) else {
            return false
        }
        return enqueueSingleAttachment(attachment)
    }

    public func pasteAttachmentFromClipboard() -> Bool {
        let pasteboard = NSPasteboard.general

        // 1. File URLs copied in Finder or other apps
        if let urls = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL], !urls.isEmpty {
            attachFiles(urls)
            return true
        }

        // 2. Image payloads copied to clipboard (PNG, JPEG, HEIC, TIFF)
        let imageTypes: [(NSPasteboard.PasteboardType, String)] = [
            (.png, "png"),
            (NSPasteboard.PasteboardType("public.jpeg"), "jpg"),
            (NSPasteboard.PasteboardType("public.heic"), "heic"),
            (.tiff, "tiff")
        ]
        for (pbType, _) in imageTypes {
            if let data = pasteboard.data(forType: pbType), !data.isEmpty {
                return attachImageData(data)
            }
        }
        if let image = NSImage(pasteboard: pasteboard),
           let tiff = image.tiffRepresentation, !tiff.isEmpty {
            return attachImageData(tiff)
        }

        return false
    }

    public func removeAttachment(id: UUID) {
        var queue = ComposerAttachmentQueue(items: pendingAttachments)
        queue.remove(id: id)
        pendingAttachments = queue.items
    }

    public func clearAttachments() {
        pendingAttachments.removeAll()
    }

    private func enqueueSingleAttachment(_ attachment: ComposerAttachment) -> Bool {
        var queue = ComposerAttachmentQueue(items: pendingAttachments)
        switch queue.add(attachment) {
        case .added:
            pendingAttachments = queue.items
            noticeMessage = nil
            return true
        case .duplicate:
            noticeMessage = "That item is already attached."
            return false
        case .maxCountReached(let maxCount):
            noticeMessage = "You can attach up to \(maxCount) files at once."
            return false
        case .maxTotalBytesReached(let maxBytes):
            noticeMessage = "Attachments exceed the \(ComposerAttachment.formatByteCount(maxBytes)) limit."
            return false
        }
    }

    static func defaultPromptForAttachments(_ attachments: [ComposerAttachment]) -> String {
        guard !attachments.isEmpty else { return "" }
        if attachments.count == 1 {
            let item = attachments[0]
            return item.isImage
                ? "Inspect the attached image (\(item.displayName))."
                : "Inspect the attached file (\(item.displayName))."
        }
        let imageCount = attachments.filter(\.isImage).count
        if imageCount == attachments.count {
            return "Inspect the \(attachments.count) attached images."
        }
        return "Inspect the \(attachments.count) attached files."
    }

    static func attachmentLogSummary(_ attachments: [ComposerAttachment]) -> String {
        guard !attachments.isEmpty else { return "" }
        let items = attachments.map { "\($0.displayName) (\($0.kind.rawValue), \($0.formattedByteCount))" }
        return "Attachments (\(attachments.count)): " + items.joined(separator: ", ")
    }

    /// Recognizes short explicit spoken stop/cancel phrases so users can halt an active run by voice
    /// while keeping local Qwen3-ASR listening for the next instruction.
    public static func isVoiceStopCommand(_ raw: String) -> Bool {
        LocalVoiceCommitPolicy.isVoiceStopCommand(raw)
    }

    public func captureBorrowedFocusBeforeSummon() {
        borrowedFocus.captureCurrentFrontmostIfExternal()
    }

    public func startNewConversation() {
        visionClient = nil
        steeringMailbox.clear()
        pendingRegionCropAttachments.removeAll()
        pendingStateSyncNotes.removeAll()
        interruptedForLiveSteering = false
        metadataBuilder.reset()
        lastAssistantReply = ""
        noticeMessage = nil
        pendingIssueRecovery = nil
        if runState != .working {
            statusHeadline = isVoiceActive ? (isLocalVoiceMode ? "Listening (Qwen3-ASR)…" : "Listening…") : "Ready"
        }
        log.append(channel: .system, title: "Started new conversation", detail: "Cleared multi-turn chat history.")
    }

    public func retryLastFailedTask() {
        guard let recovery = pendingIssueRecovery, runState != .working else { return }
        pendingIssueRecovery = nil
        noticeMessage = nil
        startTextVisionTask(prompt: recovery.failedPrompt, existingTask: nil)
    }

    public func switchToFallbackModelAndRetry() {
        guard let recovery = pendingIssueRecovery, runState != .working else { return }
        if let fallbackID = recovery.fallbackProfileID,
           preferences.profiles.contains(where: { $0.id == fallbackID }) {
            preferences.selectedProfileID = fallbackID
            visionClient = nil
            applyPreferencesToSubsystems()
            log.append(
                channel: .system,
                title: "Switched profile for retry → \(recovery.fallbackProfileName ?? "alternate")",
                detail: "User invoked Switch Model & Retry from Composer issue banner."
            )
        }
        pendingIssueRecovery = nil
        noticeMessage = nil
        startTextVisionTask(prompt: recovery.failedPrompt, existingTask: nil)
    }

    /// Stops only the currently running desktop task while preserving an active voice session
    /// so the user can keep talking immediately without restarting the microphone.
    public func stopCurrentTaskKeepVoice(reason: String = "Stopped task") {
        sounds.play(.stop)
        localSpeaker.stop()
        steeringMailbox.clear()
        pendingRegionCropAttachments.removeAll()
        activeRunTask?.cancel()
        activeRunTask = nil
        resolveGuardianApproval(false)
        activeVisionRunToken = nil
        desktopInput.cancelAndReleaseAll()
        physicalMonitor.isAgentOperating = false
        physicalMonitor.isClickReviewPending = false
        cursorOverlay.hide()
        cursorOverlay.restoreSystemCursorIfNeeded()
        refreshAgentActing()

        if let active = activeTask {
            activeTask = nil
            Task {
                try? await taskStore?.updateTask(id: active.id, state: .paused, completionSummary: reason)
                await reloadTasksAndNotes()
            }
        }

        if isVoiceActive {
            runState = .listening
            statusHeadline = isLocalVoiceMode ? "Listening (Qwen3-ASR)…" : "Listening…"
        } else {
            runState = .idle
            statusHeadline = reason
        }
        log.append(channel: .system, title: "Task stopped", detail: reason)
    }

    // MARK: - User Actions & Multi-Task Queue
}
