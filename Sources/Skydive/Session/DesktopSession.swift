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

    // Live HUD activity state
    public var activeTask: SessionTaskRecord?
    public var queuedTasks: [SessionTaskRecord] = []
    public var pausedTasks: [SessionTaskRecord] = []
    public var recentTasks: [SessionTaskRecord] = []
    public var savedNotes: [NoteFileRecord] = []
    public var statusHeadline: String = "Ready"
    public var lastAssistantReply: String = ""
    public var noticeMessage: String?
    public var annotationCount: Int = 0
    public var statistics = EngineStatisticsSnapshot()

    /// Compact live session usage summary (`ProductUsage` / `SessionUsage`) derived from
    /// engine telemetry and the active provider model.
    public var sessionUsageSummary: SessionUsageSummary {
        let timingSeconds = statistics.recentTimings.reduce(0.0) { $0 + ($1.totalMs / 1000.0) }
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
    public private(set) var isAgentActing: Bool = false

    // Core subsystems
    private let screenCapture = ScreenCaptureEngine()
    private let audioEngine = DesktopAudioEngine()
    private let recorder = DesktopRecording()
    private let desktopInput = DesktopInput()
    private let drawingOverlay = DesktopDrawingOverlay()
    private let cursorOverlay = SkydiveCursorOverlay()
    private let physicalMonitor = PhysicalInputMonitor()
    private let axInspector = UIElementTreeInspector()
    private let guardianClient = GuardianDecisionClient()
    private let localASRClient = LocalQwenASRClient()
    private let utteranceAccumulator = VoiceUtteranceAccumulator(sampleRate: 16_000, silenceCommitMs: 850)
    private let localSpeaker = LocalVoiceSpeaker()
    private let metadataBuilder = PromptMetadataBuilder()

    private var taskStore: TaskStore?
    private var visionClient: VisionTurnClient?
    private var visionClientSignature: String?
    private var realtimeTransceiver: RealtimeVoiceTransceiver?
    private var activeRunTask: Task<Void, Never>?
    private let guardianGate = GuardianApprovalGate()
    private var activeVisionRunToken: UUID?
    private var teardownGuard = SessionTeardownGuard()
    private var pendingTeardownTask: Task<Void, Never>?
    private var localVoiceGeneration: UInt64 = 0

    private struct LiveSteerInput {
        let text: String
        let source: TaskInputSource
        let attachments: [ComposerAttachment]
    }
    private var pendingLiveSteerInputs: [LiveSteerInput] = []

    // Serialized realtime voice tool execution (FIFO, single worker).
    private struct PendingVoiceToolCall {
        let call: ProposedToolCall
        let receivedAt: SessionTimestamp
    }
    private var pendingVoiceToolCalls: [PendingVoiceToolCall] = []
    private var voiceToolWorkerTask: Task<Void, Never>?
    private var voiceToolWorkerID: UUID?
    private var isExecutingVoiceTool = false
    /// Set when the user physically takes over during voice mode; cleared on the next user turn.
    private var voiceToolsSuspended = false
    private var realtimeProvider: EngineProviderKind?
    private var lastFrameSentAt: Date = .distantPast
    private var currentGoalPrompt: String = ""
    private var latestAXContext: String = ""
    private var queuedTaskAttachments: [Int: [ComposerAttachment]] = [:]
    private var accumulatedCachedTokens: Int = 0
    private var accumulatedActiveSeconds: TimeInterval = 0
    private var activeTurnStartedAt: Date?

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
        audioEngine.onPCM16ChunkWithVAD = { [weak self] chunk, rate, isSpeaking in
            guard let self else { return }
            Task { @MainActor in
                if self.isLocalVoiceMode {
                    guard !self.isTranscribingLocalVoice else { return }
                    if let completedPCM = self.utteranceAccumulator.append(pcm16Chunk: chunk, isSpeaking: isSpeaking) {
                        await self.handleLocalVoiceUtterance(completedPCM, sampleRate: rate)
                    }
                } else {
                    await self.realtimeTransceiver?.sendMicrophonePCM16(chunk, sampleRate: rate)
                }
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

    private static func defaultPromptForAttachments(_ attachments: [ComposerAttachment]) -> String {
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

    private static func attachmentLogSummary(_ attachments: [ComposerAttachment]) -> String {
        guard !attachments.isEmpty else { return "" }
        let items = attachments.map { "\($0.displayName) (\($0.kind.rawValue), \($0.formattedByteCount))" }
        return "Attachments (\(attachments.count)): " + items.joined(separator: ", ")
    }

    /// Recognizes short explicit spoken stop/cancel phrases so users can halt an active run by voice
    /// while keeping local Qwen3-ASR listening for the next instruction.
    public static func isVoiceStopCommand(_ raw: String) -> Bool {
        let trimmed = raw
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            .lowercased()
        guard !trimmed.isEmpty, trimmed.count <= 16 else { return false }
        let stopPhrases: Set<String> = [
            "停", "停下", "停止", "先停", "先停下", "暂停", "别动", "取消", "算了",
            "stop", "stop it", "halt", "pause", "cancel", "never mind"
        ]
        return stopPhrases.contains(trimmed)
    }

    public func startNewConversation() {
        visionClient = nil
        visionClientSignature = nil
        pendingLiveSteerInputs.removeAll()
        metadataBuilder.reset()
        lastAssistantReply = ""
        noticeMessage = nil
        if runState != .working {
            statusHeadline = isVoiceActive ? (isLocalVoiceMode ? "Listening (Qwen3-ASR)…" : "Listening…") : "Ready"
        }
        log.append(channel: .system, title: "Started new conversation", detail: "Cleared multi-turn chat history.")
    }

    /// Stops only the currently running desktop task while preserving an active voice session
    /// so the user can keep talking immediately without restarting the microphone.
    public func stopCurrentTaskKeepVoice(reason: String = "Stopped task") {
        sounds.play(.stop)
        localSpeaker.stop()
        pendingLiveSteerInputs.removeAll()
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

    public func submitPrompt(_ rawText: String? = nil, source: TaskInputSource = .text) {
        let raw = (rawText ?? draftText).trimmingCharacters(in: .whitespacesAndNewlines)
        let attachmentsSnapshot = pendingAttachments
        guard !raw.isEmpty || !attachmentsSnapshot.isEmpty else { return }

        let text = raw.isEmpty ? Self.defaultPromptForAttachments(attachmentsSnapshot) : raw
        guard text.utf8.count <= SkydiveConstants.maxInputUTF8Bytes else {
            noticeMessage = "Skydive input exceeds the 8192-byte limit."
            return
        }

        draftText = ""
        pendingAttachments.removeAll()
        noticeMessage = nil
        if promptHistory.last != text {
            promptHistory.append(text)
        }

        let attachmentDetail = Self.attachmentLogSummary(attachmentsSnapshot)
        let firstAttachmentThumb = attachmentsSnapshot.first(where: { $0.imageJPEGData != nil })?.imageJPEGData

        // If native realtime voice session is already connected, steer it directly
        if isVoiceActive && !isLocalVoiceMode, let realtime = realtimeTransceiver {
            log.append(
                channel: .user,
                title: text,
                detail: attachmentDetail,
                thumbnailJPEG: firstAttachmentThumb
            )
            statusHeadline = "Steering live session…"
            resumeVoiceToolsAfterUserTurn()
            var realtimeText = text
            let textAttachmentBlocks = attachmentsSnapshot
                .filter { !$0.isImage }
                .map { VisionTurnClient.formatAttachedFileBlock(for: $0) }
            if !textAttachmentBlocks.isEmpty {
                realtimeText += "\n\n" + textAttachmentBlocks.joined(separator: "\n\n")
            }
            Task {
                let frame = try? await screenCapture.captureSingleFrame(settings: preferences.captureSettings)
                await realtime.sendTextPrompt(realtimeText, latestFrame: frame)
            }
            return
        }

        // Live mid-run conversation & steering: while a task is working, spoken or typed follow-ups
        // steer the active agent directly on the next step instead of waiting in a separate contextless queue.
        if runState == .working {
            if source == .voice && Self.isVoiceStopCommand(text) {
                stopCurrentTaskKeepVoice(reason: "Stopped by voice: \(text)")
                noticeMessage = "Stopped — still listening."
                return
            }
            pendingLiveSteerInputs.append(LiveSteerInput(text: text, source: source, attachments: attachmentsSnapshot))
            if currentGoalPrompt.isEmpty {
                currentGoalPrompt = text
            } else {
                currentGoalPrompt += "\nLive user follow-up: \(text)"
            }
            statusHeadline = "Steering: \(String(text.prefix(48)))"
            noticeMessage = "Received live update — steering next step…"
            if source != .voice {
                log.append(
                    channel: .user,
                    title: text,
                    detail: attachmentDetail.isEmpty ? "Live steering while running" : "\(attachmentDetail) · Live steering",
                    thumbnailJPEG: firstAttachmentThumb
                )
            }
            let currentTaskID = activeTask?.id
            Task {
                await taskStore?.appendHistory(
                    taskID: currentTaskID,
                    role: "user",
                    channel: source == .voice ? "voice" : "text",
                    text: text
                )
            }
            return
        }

        startTextVisionTask(prompt: text, existingTask: nil, attachments: attachmentsSnapshot)
    }

    public func resumeTask(_ task: SessionTaskRecord) {
        guard runState != .working else {
            noticeMessage = "Wait for the current task to finish or stop it before resuming."
            return
        }
        Task {
            let context = await buildResumeContext(for: task)
            guard self.runState != .working else {
                self.noticeMessage = "Wait for the current task to finish or stop it before resuming."
                return
            }
            self.startTextVisionTask(prompt: task.request, existingTask: task, resumeContext: context)
        }
    }

    /// Compact replay of a paused task's prior conversation and task-scoped notes, so a resumed
    /// run continues where it left off instead of starting from scratch.
    private func buildResumeContext(for task: SessionTaskRecord) async -> String? {
        guard let taskStore else { return nil }
        let history = await taskStore.listHistory(
            taskID: task.id,
            limit: TaskResumeContextBuilder.defaultMaxHistoryEntries
        )
        let notes = await taskStore.listNotes(taskID: task.id)
        return TaskResumeContextBuilder.build(for: task, history: history, notes: notes)
    }

    public func promoteQueuedTask(_ task: SessionTaskRecord) {
        let promoted = TaskPriorityClassifier.runNextPromotionPriority
        Task {
            try? await taskStore?.updateTask(id: task.id, priority: promoted)
            await reloadTasksAndNotes()
            log.append(channel: .system, title: "Promoted queued task #\(task.id) to Run Next", detail: task.title)
            noticeMessage = "Run Next: \"\(task.title)\""
        }
    }

    public func cancelQueuedTask(_ task: SessionTaskRecord) {
        queuedTaskAttachments.removeValue(forKey: task.id)
        Task {
            try? await taskStore?.deleteTask(id: task.id)
            await reloadTasksAndNotes()
            log.append(channel: .system, title: "Removed queued task #\(task.id)", detail: task.title)
        }
    }

    public func toggleVoiceMode() {
        if isVoiceActive {
            if isLocalVoiceMode, let buffered = utteranceAccumulator.flushIfSpeech() {
                Task {
                    await handleLocalVoiceUtterance(buffered, sampleRate: 16_000)
                }
            }
            stopVoiceMode()
        } else {
            startVoiceMode()
        }
    }

    public func toggleMicrophoneMute() {
        isMicrophoneMuted.toggle()
        audioEngine.setMuted(isMicrophoneMuted)
    }

    public func clearAnnotations() {
        drawingOverlay.clear(id: nil)
        log.append(channel: .system, title: "Cleared screen annotations")
    }

    /// Safe interactive sandbox demo for Onboarding & Practice (draws a native Liquid Glass platter,
    /// glowing highlight ring, and animated ink stroke with hover-to-close support).
    public func runOverlaySandboxDemo() {
        let screenSize = NSScreen.main?.frame.size ?? CGSize(width: 1440, height: 900)
        let cx = screenSize.width * 0.5
        let cy = screenSize.height * 0.34
        drawingOverlay.addDrawing(DesktopDrawing(
            id: "sandbox-platter",
            kind: .platter,
            points: [CGPoint(x: cx - 170, y: cy - 34), CGPoint(x: cx + 170, y: cy + 34)],
            fillColor: "#3566F0",
            radius: 20,
            text: "Hover any overlay to dismiss with ×",
            pictureSize: screenSize
        ))
        drawingOverlay.addInkStroke(
            InkStrokeCommand(
                id: "sandbox-ink",
                tool: .pen,
                points: [
                    CGPoint(x: cx - 150, y: cy + 56),
                    CGPoint(x: cx - 40, y: cy + 44),
                    CGPoint(x: cx + 60, y: cy + 62),
                    CGPoint(x: cx + 150, y: cy + 48)
                ],
                color: "#3566F0",
                size: 5.5
            ),
            pictureSize: screenSize
        )
        sounds.play(.confirm)
    }

    public func checkLocalQwenASRHealth() async -> LocalQwenASRHealth {
        await localASRClient.checkHealth(baseURL: preferences.localVoiceASR.baseURL)
    }

    public func ensureLocalQwenASRReady() async -> LocalQwenASRHealth {
        var settings = preferences.localVoiceASR
        settings.autoStartLocalServer = true
        return await localASRClient.ensureServerReady(settings: settings)
    }

    public func continuePendingClick() {
        sounds.play(.confirm)
        desktopInput.continuePendingReview()
    }

    public func cancelPendingClick() {
        desktopInput.cancelAndReleaseAll()
    }

    public func approveGuardianAction() {
        sounds.play(.confirm)
        resolveGuardianApproval(true)
    }

    public func denyGuardianAction() {
        sounds.play(.stop)
        resolveGuardianApproval(false)
    }

    private func resolveGuardianApproval(_ approved: Bool) {
        pendingGuardianAssessment = nil
        guardianGate.resolve(approved: approved)
    }

    public func pauseForUserInterruption(reason: String) {
        guard runState == .working || isAgentActing else { return }
        desktopInput.cancelAndReleaseAll()
        physicalMonitor.isAgentOperating = false
        cursorOverlay.hide()
        cursorOverlay.restoreSystemCursorIfNeeded()
        runState = .paused
        statusHeadline = "Paused — \(reason)"
        noticeMessage = "Control returned to you (\(reason))."
        log.append(channel: .safety, title: "User took control", detail: reason)

        // Never leave an approval prompt (and its awaiting task) dangling.
        resolveGuardianApproval(false)

        activeRunTask?.cancel()
        activeRunTask = nil
        activeVisionRunToken = nil
        refreshAgentActing()

        if isVoiceActive && !isLocalVoiceMode {
            cancelQueuedVoiceToolCalls(reason: "Interrupted: the user took physical control (\(reason)). Wait for new instructions.")
            Task { await realtimeTransceiver?.cancelResponse() }
        }

        if let active = activeTask {
            Task {
                try? await taskStore?.updateTask(id: active.id, state: .paused, completionSummary: "Paused: \(reason)")
                await reloadTasksAndNotes()
            }
        }
    }

    public func stopEverything(reason: String = "Stopped by user") {
        sounds.play(.stop)
        localSpeaker.stop()
        metadataBuilder.reset()
        activeRunTask?.cancel()
        activeRunTask = nil

        resolveGuardianApproval(false)
        activeVisionRunToken = nil
        dropVoiceToolQueue()

        desktopInput.cancelAndReleaseAll()
        physicalMonitor.isAgentOperating = false
        physicalMonitor.isClickReviewPending = false
        cursorOverlay.hide()
        cursorOverlay.restoreSystemCursorIfNeeded()

        if isVoiceActive {
            stopVoiceMode(playSound: false)
        }

        let teardownGeneration = teardownGuard.advance()
        let priorTeardown = pendingTeardownTask
        let taskToPause = activeTask

        pendingTeardownTask = Task { [weak self] in
            await priorTeardown?.value
            guard let self else { return }
            if self.teardownGuard.shouldExecuteTeardown(forCapturedGeneration: teardownGeneration) {
                await self.screenCapture.stop()
                _ = await self.recorder.finish()
            }
            if let active = taskToPause {
                try? await self.taskStore?.updateTask(id: active.id, state: .paused, completionSummary: reason)
                await self.reloadTasksAndNotes()
            }
        }

        runState = .idle
        statusHeadline = reason
        log.append(channel: .system, title: "Session stopped", detail: reason)
    }

    // MARK: - Vision + Tool Execution Loop

    private func startTextVisionTask(
        prompt: String,
        existingTask: SessionTaskRecord?,
        resumeContext: String? = nil,
        attachments: [ComposerAttachment] = []
    ) {
        activeRunTask?.cancel()
        applyPreferencesToSubsystems()

        let profile = preferences.activeProfile
        let apiKey = preferences.apiKey(for: profile.id)
        let isLocal = VisionTurnClient.isLocalLoopbackEndpoint(profile.baseURL)
        if apiKey.isEmpty && !isLocal {
            noticeMessage = "Add an API key for \(profile.name) in Settings → Providers."
            runState = .error
            return
        }

        guard permissions.snapshot.screenRecording else {
            permissions.request(.screenRecording)
            noticeMessage = "Allow Screen Recording to see your screen."
            return
        }

        _ = teardownGuard.advance()
        runState = .working
        glassForm = .collapsed
        currentGoalPrompt = prompt
        statusHeadline = prompt
        lastAssistantReply = ""
        desktopInput.resetCancellation()
        let attachmentDetail = Self.attachmentLogSummary(attachments)
        let firstAttachmentThumb = attachments.first(where: { $0.imageJPEGData != nil })?.imageJPEGData
        log.append(
            channel: .user,
            title: prompt,
            detail: attachmentDetail,
            thumbnailJPEG: firstAttachmentThumb
        )

        let desiredSignature = "\(profile.id.uuidString)|\(profile.provider.rawValue)|\(profile.baseURL)|\(profile.model)|\(apiKey.hashValue)"
        let client: VisionTurnClient
        if let existingClient = self.visionClient, self.visionClientSignature == desiredSignature, existingTask == nil {
            client = existingClient
        } else {
            client = VisionTurnClient(profile: profile, apiKey: apiKey)
            self.visionClient = client
            self.visionClientSignature = desiredSignature
        }
        pendingLiveSteerInputs.removeAll()

        activeRunTask = Task { [weak self] in
            guard let self else { return }
            await self.runVisionLoop(
                prompt: prompt,
                profile: profile,
                client: client,
                existingTask: existingTask,
                resumeContext: resumeContext,
                attachments: attachments
            )
        }
    }

    private func runVisionLoop(
        prompt: String,
        profile: EngineProfile,
        client: VisionTurnClient,
        existingTask: SessionTaskRecord?,
        resumeContext: String? = nil,
        attachments: [ComposerAttachment] = []
    ) async {
        let runToken = UUID()
        activeVisionRunToken = runToken
        refreshAgentActing()
        defer {
            activeTurnStartedAt = nil
            if activeVisionRunToken == runToken {
                activeVisionRunToken = nil
            }
            refreshAgentActing()
        }

        await pendingTeardownTask?.value
        guard !Task.isCancelled, activeVisionRunToken == runToken else { return }

        var taskRec: SessionTaskRecord?
        do {
            if let existingTask {
                try? await taskStore?.updateTask(id: existingTask.id, state: .active)
                taskRec = existingTask
            } else {
                taskRec = try await taskStore?.createTask(
                    title: String(prompt.prefix(64)),
                    request: prompt,
                    state: .active
                )
            }
            self.activeTask = taskRec
            await reloadTasksAndNotes()
            await taskStore?.appendHistory(taskID: taskRec?.id, role: "user", channel: isLocalVoiceMode ? "voice" : "text", text: prompt)

            // Start recording if enabled
            if preferences.recordingConfig.enabled {
                if let firstFrame = try? await screenCapture.captureSingleFrame(settings: preferences.captureSettings) {
                    _ = try? recorder.start(configuration: preferences.recordingConfig, videoSize: firstFrame.pictureSize)
                }
                try? await screenCapture.start(settings: preferences.captureSettings)
            }

            var pendingToolFeedback: [(callID: String, name: String, result: String)] = []
            var stepPrompt: String? = prompt
            var stepAttachments: [ComposerAttachment] = attachments
            var executedActionSummaries: [String] = []
            if let resumeContext, !resumeContext.isEmpty {
                stepPrompt = "\(resumeContext)\n\nContinue the task: \(prompt)"
            }
            var loggedModelFallback = false

            for step in 1...max(1, profile.maxStepsPerTurn) {
                if Task.isCancelled { break }

                // Drain any live voice/text steering messages that arrived during the previous step.
                if !pendingLiveSteerInputs.isEmpty {
                    let drained = pendingLiveSteerInputs
                    pendingLiveSteerInputs.removeAll()
                    let steerText = drained.map { item -> String in
                        let prefix = item.source == .voice ? "[Live voice]" : "[Live message]"
                        return "\(prefix) \(item.text)"
                    }.joined(separator: "\n")
                    if let existingPrompt = stepPrompt, !existingPrompt.isEmpty {
                        stepPrompt = "\(existingPrompt)\n\nLive user follow-up:\n\(steerText)"
                    } else {
                        stepPrompt = "Live user follow-up while running (adapt your next action immediately):\n\(steerText)"
                    }
                    for item in drained where !item.attachments.isEmpty {
                        stepAttachments.append(contentsOf: item.attachments)
                    }
                    noticeMessage = nil
                }

                statusHeadline = step == 1 ? "Observing screen…" : "Step \(step) — Thinking…"
                let captureTs = SessionTimestamp()
                let captureConfig = preferences.captureSettings
                let store = taskStore
                async let capturedFrameTask = screenCapture.captureSingleFrame(settings: captureConfig)
                async let memorySummaryTask: String = {
                    await store?.memoryPromptSummary() ?? ""
                }()

                let axPresentation = preferences.includeAccessibilityTree
                    ? axInspector.captureFrontmostPresentation()
                    : AccessibilityTreePresentation(text: "Accessibility context disabled.", focus: FocusTracker.captureCurrentFocus(), nodeCount: 0)
                latestAXContext = axPresentation.text
                let runningAppsSummary = runningGUIAppsPromptSummary()

                let frame = try await capturedFrameTask
                let memoryText = await memorySummaryTask
                desktopInput.updateGeometry(displayBounds: frame.displayBounds, pictureSize: frame.primaryViewportSize)
                attachOverlay(toDisplayID: frame.displayID, displayUUID: frame.displayUUID)
                statistics.sentFrames += 1
                let queuedLines = queuedTasks.map { "- Queued #\($0.id): \($0.title)" }.joined(separator: "\n")
                let activeSummary = [
                    taskRec.map { "- Active #\($0.id): \($0.title)" },
                    queuedLines.isEmpty ? nil : queuedLines
                ].compactMap { $0 }.joined(separator: "\n")

                let systemPrompt = SkydiveSystemPrompt.build(
                    pictureSize: frame.primaryViewportSize,
                    displayBounds: frame.displayBounds,
                    cursorSpeed: preferences.inputSettings.cursorSpeed,
                    symbolicHotKeysEnabled: preferences.inputSettings.symbolicHotKeysEnabled,
                    customInstructions: profile.customInstructions,
                    memorySummary: memoryText,
                    activeTasksSummary: activeSummary,
                    multiDisplaySummary: frame.multiDisplayLayout?.promptDescription() ?? "",
                    runningAppsSummary: runningAppsSummary,
                    turnMetadata: buildTurnMetadata(for: frame)
                )

                metadataBuilder.beginTurn()
                let turnStartedAt = Date()
                activeTurnStartedAt = turnStartedAt
                var promptForRecord = stepPrompt ?? "(Step \(step) — visual observation after tool execution)"
                if !stepAttachments.isEmpty {
                    promptForRecord += "\n[\(Self.attachmentLogSummary(stepAttachments))]"
                }
                let turn = try await client.sendTurn(
                    systemPrompt: systemPrompt,
                    input: ConversationStepInput(
                        userPrompt: stepPrompt,
                        frame: frame,
                        accessibilityText: axPresentation.text,
                        toolFeedback: pendingToolFeedback,
                        attachments: stepAttachments
                    )
                )
                stepPrompt = nil
                stepAttachments.removeAll()
                pendingToolFeedback.removeAll()

                let readyTs = SessionTimestamp()
                let turnLatencyMs = captureTs.elapsedMilliseconds(to: readyTs)
                accumulatedActiveSeconds += max(0, Date().timeIntervalSince(turnStartedAt))
                activeTurnStartedAt = nil
                statistics.turns += 1
                statistics.inputTokens += turn.inputTokens
                statistics.outputTokens += turn.outputTokens
                accumulatedCachedTokens += turn.cachedTokens
                metadataBuilder.addTokens(turn.inputTokens + turn.outputTokens)
                log.recordConnectionLatency(turnLatencyMs, kind: .modelRoundTrip)

                if !loggedModelFallback, !turn.effectiveModel.isEmpty, turn.effectiveModel != profile.model {
                    loggedModelFallback = true
                    log.append(
                        channel: .system,
                        title: "Model fallback: \(profile.model) → \(turn.effectiveModel)",
                        detail: "Primary model \(profile.model) was unavailable; switched automatically to \(turn.effectiveModel)."
                    )
                }

                if let reasoning = turn.reasoningText, !reasoning.isEmpty {
                    log.append(channel: .thinking, title: "Model reasoning", detail: reasoning)
                }
                let plannedSummaries = !turn.toolCalls.isEmpty
                    ? turn.toolCalls.map(\.action.humanSummary)
                    : turn.inlineActions.map(\.humanSummary)
                let rawToolPayload: String? = turn.toolCalls.isEmpty
                    ? nil
                    : turn.toolCalls.map { "\($0.name)(\($0.rawArgumentsJSON))" }.joined(separator: "\n")

                if !turn.assistantText.isEmpty {
                    lastAssistantReply = turn.assistantText
                    log.append(
                        channel: .assistant,
                        title: turn.assistantText,
                        detail: plannedSummaries.isEmpty ? "" : plannedSummaries.joined(separator: ", "),
                        thumbnailJPEG: frame.jpegData,
                        rawPayload: rawToolPayload
                    )
                    await taskStore?.appendHistory(taskID: taskRec?.id, role: "assistant", channel: "text", text: turn.assistantText)
                } else if !plannedSummaries.isEmpty {
                    let summaryTitle = "Planned: \(plannedSummaries.joined(separator: ", "))"
                    log.append(
                        channel: .assistant,
                        title: summaryTitle,
                        detail: "Model \(turn.effectiveModel.isEmpty ? profile.model : turn.effectiveModel) · \(turn.inputTokens)→\(turn.outputTokens) tok",
                        thumbnailJPEG: frame.jpegData,
                        rawPayload: rawToolPayload
                    )
                }

                for badCall in turn.unparsedToolCalls {
                    log.append(channel: .error, title: "Unparsed tool call: \(badCall.name)", detail: badCall.error)
                    pendingToolFeedback.append((badCall.id, badCall.name, "Error: \(badCall.error)"))
                }

                log.recordContextTurn(
                    userPrompt: promptForRecord,
                    assistantReply: turn.assistantText.isEmpty ? plannedSummaries.joined(separator: ", ") : turn.assistantText,
                    thumbnailJPEG: frame.jpegData,
                    inputTokens: turn.inputTokens,
                    outputTokens: turn.outputTokens,
                    toolSummaries: plannedSummaries,
                    timestamp: turnStartedAt,
                    completedAt: Date()
                )

                // Collect actions from tool calls or inline skydive DSL
                if turn.toolCalls.isEmpty && turn.inlineActions.isEmpty {
                    if !turn.unparsedToolCalls.isEmpty {
                        try await Task.sleep(for: .milliseconds(200))
                        continue
                    }
                    // If the user sent a live steering message while the model was thinking, continue immediately.
                    if !pendingLiveSteerInputs.isEmpty {
                        continue
                    }
                    let fallbackSummary = !turn.assistantText.isEmpty
                        ? turn.assistantText
                        : (executedActionSummaries.isEmpty ? "Completed." : "Completed: \(executedActionSummaries.suffix(3).joined(separator: ", "))")
                    await finishTaskSuccessfully(taskRec: taskRec, summary: fallbackSummary)
                    return
                }

                var shouldStop = false
                var stopSummary: String?

                if !turn.toolCalls.isEmpty {
                    for call in turn.toolCalls {
                        if Task.isCancelled { break }
                        let result = await executeGuardedAction(
                            call.action,
                            callID: call.id,
                            captureTs: captureTs,
                            readyTs: readyTs,
                            focus: axPresentation.focus,
                            latestFrame: frame,
                            taskID: taskRec?.id
                        )
                        pendingToolFeedback.append((call.id, call.name, result.message))
                        if !result.didStop {
                            executedActionSummaries.append(call.action.humanSummary)
                        }
                        if result.didStop {
                            shouldStop = true
                            stopSummary = result.stopSummary
                            break
                        }
                    }
                } else {
                    // Inline DSL actions have no tool-call IDs, so their noteworthy outcomes
                    // (VFS output, display switches, errors, safety blocks/denials) are fed back
                    // as text in the next turn's prompt.
                    var inlineFeedback: [String] = []
                    defer {
                        if !inlineFeedback.isEmpty {
                            stepPrompt = "Results of your previous inline actions:\n" + inlineFeedback.joined(separator: "\n")
                        }
                    }
                    for action in turn.inlineActions {
                        if Task.isCancelled { break }
                        let result = await executeGuardedAction(
                            action,
                            callID: UUID().uuidString,
                            captureTs: captureTs,
                            readyTs: readyTs,
                            focus: axPresentation.focus,
                            latestFrame: frame,
                            taskID: taskRec?.id
                        )
                        let message = result.message.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !result.didStop {
                            executedActionSummaries.append(action.humanSummary)
                        }
                        if !result.didStop, !message.isEmpty, !message.hasPrefix("OK: executed") {
                            inlineFeedback.append("- \(action.humanSummary) → \(String(message.prefix(1_200)))")
                        }
                        if result.didStop {
                            shouldStop = true
                            stopSummary = result.stopSummary
                            break
                        }
                    }
                }

                if shouldStop {
                    // Flush final tool results into the retained VisionTurnClient so the next user prompt
                    // continues cleanly in the same multi-turn conversation without dangling tool_calls.
                    if !pendingToolFeedback.isEmpty {
                        await client.recordPendingToolResults(pendingToolFeedback)
                        pendingToolFeedback.removeAll()
                    }
                    // If the user steered us live while the last step was executing, keep going!
                    if !pendingLiveSteerInputs.isEmpty {
                        continue
                    }
                    let nonEmptyStop = stopSummary?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let resolvedSummary: String = {
                        if let nonEmptyStop, !nonEmptyStop.isEmpty { return nonEmptyStop }
                        let replyTrimmed = lastAssistantReply.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !replyTrimmed.isEmpty { return replyTrimmed }
                        if !executedActionSummaries.isEmpty {
                            return "Completed: \(executedActionSummaries.suffix(3).joined(separator: ", "))"
                        }
                        return "Completed."
                    }()
                    await finishTaskSuccessfully(taskRec: taskRec, summary: resolvedSummary)
                    return
                }

                // Brief settle pause before capturing the next visual state (skip for pure overlay drawings)
                let executedActions: [DesktopAction] = !turn.toolCalls.isEmpty
                    ? turn.toolCalls.map(\.action)
                    : turn.inlineActions
                let needsDesktopSettle = executedActions.contains { action in
                    switch action {
                    case .draw, .ink, .clearAnnotations, .vfs, .stop:
                        return false
                    default:
                        return true
                    }
                }
                if needsDesktopSettle {
                    try await Task.sleep(for: .milliseconds(140))
                }
            }

            await finishTaskSuccessfully(taskRec: taskRec, summary: "Reached step limit (\(profile.maxStepsPerTurn) steps).")
        } catch is CancellationError {
            // Handled by stop/interruption
        } catch let err as SkydiveError where err.localizedDescription == SkydiveError.cancelled.localizedDescription {
            // Handled by stop/interruption
        } catch {
            if Task.isCancelled || (error as? URLError)?.code == .cancelled {
                return
            }
            physicalMonitor.isAgentOperating = false
            desktopInput.releaseAllHeldInputs()
            cursorOverlay.hide()
            runState = .error
            noticeMessage = error.localizedDescription
            statusHeadline = "Error"
            log.append(channel: .error, title: "Execution failed", detail: error.localizedDescription)

            // Failed tasks must never stay stuck as `.active`: park them as paused so they can be resumed.
            _ = await recorder.finish()
            if !isVoiceActive {
                await screenCapture.stop()
            }
            if let failed = activeTask ?? taskRec {
                try? await taskStore?.updateTask(
                    id: failed.id,
                    state: .paused,
                    completionSummary: "Error: \(error.localizedDescription)"
                )
            }
            activeTask = nil
            await reloadTasksAndNotes()
        }
    }

    private func finishTaskSuccessfully(taskRec: SessionTaskRecord?, summary: String) async {
        desktopInput.releaseAllHeldInputs()
        physicalMonitor.isAgentOperating = false
        cursorOverlay.hide()
        await screenCapture.stop()
        _ = await recorder.finish()

        if let taskRec {
            try? await taskStore?.updateTask(id: taskRec.id, state: .done, completionSummary: summary)
            if !summary.isEmpty && lastAssistantReply != summary {
                await taskStore?.appendHistory(taskID: taskRec.id, role: "assistant", channel: "text", text: summary)
            }
        }
        activeTask = nil
        await reloadTasksAndNotes()

        // Optional local spoken summary when using Qwen ASR Voice Mode
        if isLocalVoiceMode && preferences.localVoiceASR.speakReplies && !summary.isEmpty {
            localSpeaker.speak(summary)
        }

        // Auto-promote the next queued task if present
        if let nextTask = await taskStore?.nextQueuedTask() {
            activeRunTask = nil
            let nextAttachments = queuedTaskAttachments.removeValue(forKey: nextTask.id) ?? []
            log.append(channel: .system, title: "Starting next queued task #\(nextTask.id)", detail: nextTask.title)
            startTextVisionTask(prompt: nextTask.request, existingTask: nextTask, attachments: nextAttachments)
            return
        }

        if isLocalVoiceMode && isVoiceActive {
            runState = .listening
            statusHeadline = "Listening (Qwen3-ASR)…"
        } else {
            runState = .idle
            statusHeadline = summary.isEmpty ? "Done" : String(summary.prefix(80))
        }
        if !summary.isEmpty {
            lastAssistantReply = summary
        }
        sounds.play(.confirm)
    }

    // MARK: - Guarded Single Action Execution (Layer 1 + Layer 2 LLM Guardian)

    private struct ActionOutcome {
        let message: String
        let didStop: Bool
        let stopSummary: String?
    }

    private func executeGuardedAction(
        _ action: DesktopAction,
        callID: String,
        captureTs: SessionTimestamp,
        readyTs: SessionTimestamp,
        focus: FocusedAppSnapshot?,
        latestFrame: CapturedFrame?,
        taskID: Int?
    ) async -> ActionOutcome {
        if case .stop(let summary) = action {
            return ActionOutcome(message: "Task finished.", didStop: true, stopSummary: summary)
        }

        if case .vfs(let vfsCmd) = action {
            let output = await handleVFSCommand(vfsCmd, taskID: taskID)
            log.append(channel: .command, title: action.humanSummary, detail: output)
            return ActionOutcome(message: output, didStop: false, stopSummary: nil)
        }

        if case .switchDisplay(let identifier) = action {
            let msg = switchActiveDisplay(identifier: identifier)
            log.append(channel: .command, title: action.humanSummary, detail: msg)
            return ActionOutcome(message: msg, didStop: false, stopSummary: nil)
        }

        if case .focusApp(let appName) = action {
            let msg = await focusApplication(named: appName)
            log.append(channel: .command, title: action.humanSummary, detail: msg)
            return ActionOutcome(message: msg, didStop: false, stopSummary: nil)
        }

        // If click targets a bottom multi-display thumbnail slot, switch active display smoothly
        if case .click(_, _, let maybePt) = action,
           let pt = maybePt,
           let slot = latestFrame?.multiDisplayLayout?.hitTestThumbnail(atPicturePoint: pt) {
            // Temporary 15 s peek — never overwrites the user's permanent preferred display.
            screenCapture.setTemporaryPeek(displayUUID: slot.displayUUID, durationSeconds: 15)
            if let info = DisplaySelection.currentDisplays().first(where: { $0.uuid == slot.displayUUID }) {
                attachOverlay(toDisplayID: info.id, displayUUID: info.uuid)
            }
            let msg = "Peeking at display \"\(slot.displayName)\" for 15 seconds; the next screenshot shows it. Capture returns to the preferred display afterwards."
            log.append(channel: .command, title: "Peeked display via thumbnail", detail: msg)
            return ActionOutcome(message: msg, didStop: false, stopSummary: nil)
        }

        // Two-Layer Safety Guardian evaluation (only flash safety status when Layer 2 LLM will actually run)
        let willCallLLMGuardian = SafetyGuardian.shouldInvokeSemanticGuardian(
            action: action,
            focus: focus,
            accessibilityContext: latestAXContext,
            strictness: preferences.safetyStrictness,
            config: preferences.guardianModel
        )
        if willCallLLMGuardian {
            statusHeadline = "Checking this action for safety…"
        }

        // Dedicated Guardian credential — never the main provider's key.
        let guardianKey = preferences.guardianAPIKey()
        let assessment = await guardianClient.assess(
            action: action,
            userGoal: currentGoalPrompt,
            focus: focus,
            accessibilityContext: latestAXContext,
            latestFrame: latestFrame,
            strictness: preferences.safetyStrictness,
            config: preferences.guardianModel,
            apiKey: guardianKey
        )

        if assessment.source == .semanticLLM, let ms = assessment.latencyMs {
            log.append(
                channel: .safety,
                title: "Guardian [\(assessment.verdict.rawValue)] (\(Int(ms))ms)",
                detail: "\(assessment.actionSummary) — \(assessment.reason)"
            )
        } else if assessment.verdict != .allowed {
            log.append(
                channel: .safety,
                title: "Safety Layer 1 [\(assessment.verdict.rawValue)]",
                detail: "\(assessment.actionSummary) — \(assessment.reason)"
            )
        }

        if assessment.verdict == .requiresApproval {
            statusHeadline = "Safety check required…"
            log.append(channel: .safety, title: "Approval required: \(assessment.actionSummary)", detail: assessment.reason)
            let approved = await requestGuardianApproval(assessment)
            if !approved {
                log.append(channel: .safety, title: "Action denied by user", detail: assessment.actionSummary)
                return ActionOutcome(message: "Blocked: user denied this action for safety (\(assessment.reason)).", didStop: false, stopSummary: nil)
            }
        } else if assessment.verdict == .blocked {
            log.append(channel: .safety, title: "Action blocked", detail: assessment.reason)
            return ActionOutcome(message: "Blocked by safety guardian: \(assessment.reason)", didStop: false, stopSummary: nil)
        }

        let resolvedAction: DesktopAction
        if case .draw(var drawing) = action {
            if drawing.pictureSize == nil {
                drawing.pictureSize = latestFrame?.primaryViewportSize ?? desktopInput.pictureSize
            }
            resolvedAction = .draw(drawing)
        } else {
            resolvedAction = action
        }

        let startTs = SessionTimestamp()
        statusHeadline = resolvedAction.humanSummary
        physicalMonitor.isAgentOperating = true
        defer { physicalMonitor.isAgentOperating = false }

        do {
            try await desktopInput.execute(resolvedAction)
            let endTs = SessionTimestamp()
            let sample = CommandTimingSample(
                id: callID,
                commandSummary: resolvedAction.humanSummary,
                captureToReadyMs: captureTs.elapsedMilliseconds(to: readyTs),
                readyToStartMs: readyTs.elapsedMilliseconds(to: startTs),
                executionMs: startTs.elapsedMilliseconds(to: endTs)
            )
            statistics.completedActions += 1
            statistics.recentTimings.append(sample)
            if statistics.recentTimings.count > 100 {
                statistics.recentTimings.removeFirst()
            }
            metadataBuilder.recordCommand(resolvedAction.humanSummary)
            log.append(channel: .command, title: resolvedAction.humanSummary, timing: sample)
            return ActionOutcome(message: "OK: executed \(resolvedAction.humanSummary)", didStop: false, stopSummary: nil)
        } catch {
            if Task.isCancelled || error is CancellationError {
                return ActionOutcome(message: "Cancelled.", didStop: true, stopSummary: nil)
            }
            if case SkydiveError.cancelled = error {
                return ActionOutcome(message: "Cancelled.", didStop: true, stopSummary: nil)
            }
            log.append(channel: .error, title: "Command failed: \(action.humanSummary)", detail: error.localizedDescription)
            return ActionOutcome(message: "Error: \(error.localizedDescription)", didStop: false, stopSummary: nil)
        }
    }

    private func buildTurnMetadata(for frame: CapturedFrame) -> PromptMetadata {
        let vp = frame.primaryViewportSize
        let bounds = frame.displayBounds
        let mousePic: CGPoint?
        if bounds.width > 0, bounds.height > 0 {
            let nx = (frame.cursorLocation.x - bounds.minX) / bounds.width
            let ny = (frame.cursorLocation.y - bounds.minY) / bounds.height
            mousePic = CGPoint(x: nx * vp.width, y: ny * vp.height)
        } else {
            mousePic = nil
        }

        let flags = NSEvent.modifierFlags
        var mods: [String] = []
        if flags.contains(.control) { mods.append("ctrl") }
        if flags.contains(.option) { mods.append("opt") }
        if flags.contains(.shift) { mods.append("shift") }
        if flags.contains(.command) { mods.append("cmd") }
        if flags.contains(.capsLock) { mods.append("capslock") }

        return metadataBuilder.snapshot(
            mousePosition: mousePic,
            heldModifiers: mods,
            activeAnnotationCount: annotationCount,
            clickPacingMs: preferences.inputSettings.clickReviewMilliseconds
        )
    }

    private func switchActiveDisplay(identifier: String) -> String {
        let displays = DisplaySelection.currentDisplays()
        guard !displays.isEmpty else { return "No displays available." }

        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        let matched: LocalDisplayInfo?
        if let idx = Int(trimmed), idx >= 1, idx <= displays.count {
            matched = displays[idx - 1]
        } else if let byUUID = displays.first(where: { $0.uuid.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            matched = byUUID
        } else {
            matched = displays.first(where: { $0.name.localizedCaseInsensitiveContains(trimmed) })
        }

        guard let target = matched else {
            return "Display \"\(trimmed)\" not found. Available: \(displays.map(\.name).joined(separator: ", "))"
        }

        screenCapture.setTemporaryPeek(displayUUID: target.uuid, durationSeconds: 15)
        attachOverlay(toDisplayID: target.id, displayUUID: target.uuid)
        return "Peeking at display \"\(target.name)\" (\(Int(target.bounds.width))×\(Int(target.bounds.height))) for 15 seconds; capture returns to the preferred/pointer display afterwards."
    }

    /// Compact summary of currently running regular macOS GUI applications (with bundle IDs when
    /// helpful, e.g. `ChatGPT (com.openai.codex)`), so the model can focus apps reliably in 1 step.
    private func runningGUIAppsPromptSummary() -> String {
        let selfBundle = Bundle.main.bundleIdentifier
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.bundleIdentifier != selfBundle
        }
        guard !apps.isEmpty else { return "" }
        let items: [String] = apps.prefix(30).compactMap { app in
            let name = app.localizedName ?? app.bundleURL?.deletingPathExtension().lastPathComponent ?? ""
            guard !name.isEmpty else { return nil }
            let bid = app.bundleIdentifier ?? ""
            let frontTag = app.isActive ? " [frontmost]" : ""
            if !bid.isEmpty, !bid.lowercased().contains(name.lowercased().replacingOccurrences(of: " ", with: "")) {
                return "\(name) (\(bid))\(frontTag)"
            }
            return "\(name)\(frontTag)"
        }
        return items.joined(separator: ", ")
    }

    /// Brings a running macOS app to the foreground (unhiding, unminimizing via Accessibility, and
    /// switching macOS Spaces via `NSWorkspace.openApplication`), or launches it from `/Applications`.
    private func focusApplication(named query: String) async -> String {
        let raw = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return "Error: app name was empty." }
        let needle = raw.lowercased()
        let selfBundle = Bundle.main.bundleIdentifier

        let regularApps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.bundleIdentifier != selfBundle
        }

        func matchScore(for app: NSRunningApplication) -> Int {
            let name = (app.localizedName ?? "").lowercased()
            let bundle = (app.bundleIdentifier ?? "").lowercased()
            let stem = (app.bundleURL?.deletingPathExtension().lastPathComponent ?? "").lowercased()
            let bundleTokens = bundle.split { !$0.isLetter && !$0.isNumber }.map(String.init)
            if name == needle || bundle == needle || stem == needle { return 100 }
            if bundleTokens.contains(needle) { return 90 }
            if name.hasPrefix(needle) || stem.hasPrefix(needle) { return 80 }
            if name.contains(needle) || bundle.contains(needle) || stem.contains(needle) { return 70 }
            let compactNeedle = needle.replacingOccurrences(of: " ", with: "")
            if !compactNeedle.isEmpty && (name.replacingOccurrences(of: " ", with: "").contains(compactNeedle) || bundle.contains(compactNeedle)) {
                return 60
            }
            return 0
        }

        if let best = regularApps
            .map({ ($0, matchScore(for: $0)) })
            .filter({ $0.1 > 0 })
            .max(by: { $0.1 < $1.1 })?.0 {
            best.unhide()
            unminimizeAndRaiseWindows(for: best.processIdentifier)

            if let bundleURL = best.bundleURL {
                let cfg = NSWorkspace.OpenConfiguration()
                cfg.activates = true
                cfg.createsNewApplicationInstance = false
                _ = try? await NSWorkspace.shared.openApplication(at: bundleURL, configuration: cfg)
            }
            best.activate(options: [.activateAllWindows])
            try? await Task.sleep(for: .milliseconds(180))

            let displayName = best.localizedName ?? raw
            let bundleInfo = best.bundleIdentifier.map { " (\($0))" } ?? ""
            let frontName = NSWorkspace.shared.frontmostApplication?.localizedName ?? displayName
            return "OK: activated \(displayName)\(bundleInfo). Frontmost app is now \(frontName)."
        }

        // Not currently running — search standard macOS app directories and launch it.
        let searchDirs = [
            URL(fileURLWithPath: "/Applications"),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications"),
            URL(fileURLWithPath: "/System/Applications"),
            URL(fileURLWithPath: "/System/Applications/Utilities")
        ]
        var matchedBundleURL: URL?
        for dir in searchDirs {
            guard let contents = try? FileManager.default.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else { continue }
            for url in contents where url.pathExtension.lowercased() == "app" {
                let stem = url.deletingPathExtension().lastPathComponent.lowercased()
                let bid = (Bundle(url: url)?.bundleIdentifier ?? "").lowercased()
                if stem == needle || bid == needle || stem.contains(needle) || bid.contains(needle) {
                    matchedBundleURL = url
                    break
                }
            }
            if matchedBundleURL != nil { break }
        }

        if let appURL = matchedBundleURL {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            do {
                let launched = try await NSWorkspace.shared.openApplication(at: appURL, configuration: cfg)
                try? await Task.sleep(for: .milliseconds(250))
                return "OK: launched and focused \(launched.localizedName ?? appURL.deletingPathExtension().lastPathComponent)."
            } catch {
                return "Error launching \(appURL.lastPathComponent): \(error.localizedDescription)"
            }
        }

        let available = regularApps.compactMap(\.localizedName).prefix(20).joined(separator: ", ")
        return "App \"\(raw)\" was not found among running or installed apps. Currently running: \(available)."
    }

    private func unminimizeAndRaiseWindows(for pid: pid_t) {
        guard AXIsProcessTrusted() else { return }
        let appEl = AXUIElementCreateApplication(pid)
        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let windows = windowsRef as? [AXUIElement] else {
            return
        }
        for win in windows {
            var minimizedRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(win, kAXMinimizedAttribute as CFString, &minimizedRef) == .success,
               let isMin = minimizedRef as? Bool, isMin {
                AXUIElementSetAttributeValue(win, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            }
            AXUIElementPerformAction(win, kAXRaiseAction as CFString)
        }
    }

    /// Points the per-display annotation board and agent cursor overlay at the screen being captured.
    private func attachOverlay(toDisplayID displayID: CGDirectDisplayID, displayUUID: String) {
        let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
        }) ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen else { return }
        drawingOverlay.attach(to: screen, displayUUID: displayUUID)
        if isAgentActing && preferences.cursorTreatment != .system {
            cursorOverlay.show(on: screen)
        } else {
            cursorOverlay.attach(to: screen)
        }
    }

    /// Single-flight: a concurrent request can never overwrite an active continuation (which would
    /// strand the first caller forever). A second request while one is pending is denied (fail closed).
    private func requestGuardianApproval(_ assessment: GuardianAssessment) async -> Bool {
        if guardianGate.hasPendingApproval || Task.isCancelled {
            log.append(
                channel: .safety,
                title: "Approval denied: another approval is already pending",
                detail: assessment.actionSummary
            )
            return false
        }
        let approved = await guardianGate.requestApproval(for: assessment) { [weak self] presented in
            Task { @MainActor [weak self] in
                guard let self, self.guardianGate.currentAssessment?.id == presented.id else { return }
                self.pendingGuardianAssessment = presented
            }
        }
        if pendingGuardianAssessment?.id == assessment.id {
            pendingGuardianAssessment = nil
        }
        return approved
    }

    private func refreshAgentActing() {
        let acting = activeVisionRunToken != nil || isExecutingVoiceTool
        if isAgentActing != acting {
            isAgentActing = acting
        }
    }

    private func handleVFSCommand(_ cmd: VFSCommandKind, taskID: Int?) async -> String {
        guard let taskStore else { return "Task storage unavailable." }

        switch cmd {
        case .list:
            let notes = await taskStore.listNotes()
            return notes.map { $0.taskID == 0 ? $0.path : "task\($0.taskID)/\($0.path)" }.joined(separator: "\n")

        case .read(let path):
            let target = TaskVFSScopeResolver.resolve(path: path, activeTaskID: taskID)
            return await taskStore.readNote(taskID: target.taskID, path: target.relativePath) ?? "(file not found: \(path))"

        case .write(let path, let content):
            let target = TaskVFSScopeResolver.resolve(path: path, activeTaskID: taskID)
            do {
                try await taskStore.writeNote(taskID: target.taskID, path: target.relativePath, content: content)
                await reloadTasksAndNotes()
                return "Saved \(target.scopedDisplayPath)"
            } catch {
                return "Failed to write \(path): \(error.localizedDescription)"
            }

        case .append(let path, let content):
            let target = TaskVFSScopeResolver.resolve(path: path, activeTaskID: taskID)
            do {
                try await taskStore.appendNote(taskID: target.taskID, path: target.relativePath, content: content)
                await reloadTasksAndNotes()
                return "Appended to \(target.scopedDisplayPath)"
            } catch {
                return "Failed to append \(path): \(error.localizedDescription)"
            }

        case .search(let query):
            let notes = await taskStore.listNotes()
            let hits = notes.filter { $0.content.localizedCaseInsensitiveContains(query) || $0.path.localizedCaseInsensitiveContains(query) }
            return hits.isEmpty ? "No matches for \(query)" : hits.map {
                let displayPath = $0.taskID == 0 ? $0.path : "task\($0.taskID)/\($0.path)"
                return "\(displayPath): \($0.content.prefix(160))"
            }.joined(separator: "\n")
        }
    }

    // MARK: - Live Voice Mode (Native Realtime WebSocket OR Local Qwen3-ASR + Hydrogen)

    public func startVoiceMode() {
        applyPreferencesToSubsystems()
        let profile = preferences.activeProfile

        guard permissions.snapshot.microphone else {
            let status = AVCaptureDevice.authorizationStatus(for: .audio)
            if status == .notDetermined {
                AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                    Task { @MainActor in
                        guard let self else { return }
                        self.permissions.refresh()
                        if granted {
                            self.noticeMessage = nil
                            self.startVoiceMode()
                        } else {
                            self.noticeMessage = "Allow microphone access in System Settings to use voice."
                        }
                    }
                }
                noticeMessage = "Confirm macOS microphone access to start speaking…"
            } else {
                permissions.request(.microphone)
                noticeMessage = "Allow microphone access to use voice."
            }
            return
        }

        guard permissions.snapshot.screenRecording else {
            permissions.request(.screenRecording)
            noticeMessage = "Allow Screen Recording to see your screen."
            return
        }

        // Route 1: Local Qwen3-ASR Voice Mode for any non-realtime LLM (e.g. Gemini Hydrogen / OpenRouter Free)
        if !profile.provider.supportsNativeVoiceStream {
            guard preferences.localVoiceASR.enabled else {
                noticeMessage = "Enable Local Qwen3-ASR Voice in Settings → Local Mac, or choose a Realtime voice model."
                return
            }
            startLocalQwenVoiceMode()
            return
        }

        // Route 2: Native Realtime WebSocket (OpenAI Realtime / Gemini Live)
        let apiKey = preferences.apiKey(for: profile.id)
        guard !apiKey.isEmpty else {
            noticeMessage = "Add an API key for \(profile.name) in Settings → Providers."
            return
        }

        let startGeneration = teardownGuard.advance()
        sounds.play(.voiceStart)
        isVoiceActive = true
        isLocalVoiceMode = false
        runState = .connecting
        glassForm = .collapsed
        statusHeadline = "Starting voice…"
        noticeMessage = nil
        desktopInput.resetCancellation()

        let transceiver = RealtimeVoiceTransceiver(profile: profile, apiKey: apiKey)
        self.realtimeTransceiver = transceiver
        self.realtimeProvider = profile.provider
        dropVoiceToolQueue()
        voiceToolsSuspended = false

        Task { [weak self] in
            guard let self else { return }
            await self.pendingTeardownTask?.value
            guard self.teardownGuard.shouldExecuteTeardown(forCapturedGeneration: startGeneration),
                  self.isVoiceActive else { return }
            do {
                try await self.screenCapture.start(settings: self.preferences.captureSettings)
                let frame = try await self.screenCapture.captureSingleFrame(settings: self.preferences.captureSettings)
                self.desktopInput.updateGeometry(displayBounds: frame.displayBounds, pictureSize: frame.primaryViewportSize)
                self.attachOverlay(toDisplayID: frame.displayID, displayUUID: frame.displayUUID)

                let memoryText = await self.taskStore?.memoryPromptSummary() ?? ""
                let systemPrompt = SkydiveSystemPrompt.build(
                    pictureSize: frame.primaryViewportSize,
                    displayBounds: frame.displayBounds,
                    cursorSpeed: self.preferences.inputSettings.cursorSpeed,
                    symbolicHotKeysEnabled: self.preferences.inputSettings.symbolicHotKeysEnabled,
                    customInstructions: profile.customInstructions,
                    memorySummary: memoryText,
                    activeTasksSummary: "",
                    multiDisplaySummary: frame.multiDisplayLayout?.promptDescription() ?? "",
                    runningAppsSummary: self.runningGUIAppsPromptSummary()
                )

                try self.audioEngine.start(targetSampleRate: profile.provider.audioSampleRate)
                try await transceiver.connect(systemPrompt: systemPrompt, pictureSize: frame.primaryViewportSize) { [weak self] event in
                    Task { @MainActor in
                        self?.handleRealtimeEvent(event)
                    }
                }
            } catch {
                self.stopVoiceMode(playSound: false)
                self.noticeMessage = "Couldn’t start voice: \(error.localizedDescription)"
                self.runState = .error
                self.log.append(channel: .error, title: "Voice startup failed", detail: error.localizedDescription)
            }
        }
    }

    private func startLocalQwenVoiceMode() {
        localVoiceGeneration &+= 1
        let generation = localVoiceGeneration
        let wasWorking = (runState == .working)
        sounds.play(.voiceStart)
        utteranceAccumulator.reset()
        utteranceAccumulator.updateSilenceCommitMs(preferences.localVoiceASR.silenceCommitMilliseconds)
        isVoiceActive = true
        isLocalVoiceMode = true
        isTranscribingLocalVoice = false
        if !wasWorking {
            runState = .listening
            statusHeadline = "Listening (Qwen3-ASR)…"
            glassForm = .collapsed
            desktopInput.resetCancellation()
        }
        noticeMessage = nil

        do {
            try audioEngine.start(targetSampleRate: 16_000, enablePlayback: false)
            log.append(
                channel: .system,
                title: "Local Qwen3-ASR voice listening",
                detail: "Endpoint: \(preferences.localVoiceASR.baseURL) (\(preferences.localVoiceASR.model)) → \(preferences.activeProfile.model)"
            )
        } catch {
            stopVoiceMode(playSound: false)
            noticeMessage = "Couldn’t start microphone: \(error.localizedDescription)"
            if !wasWorking {
                runState = .error
            }
            log.append(channel: .error, title: "Local voice startup failed", detail: error.localizedDescription)
            return
        }

        // Proactively verify / auto-start local Qwen3-ASR server so transcription never fails silently after speaking.
        let asrSettings = preferences.localVoiceASR
        Task { @MainActor [weak self] in
            guard let self else { return }
            let quickHealth = await self.localASRClient.checkHealth(baseURL: asrSettings.baseURL)
            guard !quickHealth.isReachable else { return }
            guard self.localVoiceGeneration == generation, self.isVoiceActive, self.isLocalVoiceMode else { return }

            if asrSettings.autoStartLocalServer {
                if self.runState != .working {
                    self.statusHeadline = "Starting Qwen3-ASR…"
                }
                let warmed = await self.localASRClient.ensureServerReady(settings: asrSettings)
                guard self.localVoiceGeneration == generation, self.isVoiceActive, self.isLocalVoiceMode else { return }
                if warmed.isReachable {
                    if self.runState != .working && !self.isTranscribingLocalVoice {
                        self.statusHeadline = "Listening (Qwen3-ASR)…"
                    }
                    self.log.append(channel: .system, title: "Qwen3-ASR ready", detail: warmed.detail)
                } else {
                    self.noticeMessage = warmed.detail
                    self.log.append(channel: .error, title: "Qwen3-ASR unavailable", detail: warmed.detail)
                }
            } else {
                self.noticeMessage = "\(quickHealth.detail) — enable Auto-Start in Settings → Local Mac or run `qwen-asr serve --port 8990`."
                self.log.append(channel: .error, title: "Qwen3-ASR offline", detail: quickHealth.detail)
            }
        }
    }

    private func handleLocalVoiceUtterance(_ pcm16Data: Data, sampleRate: Int) async {
        guard !pcm16Data.isEmpty else { return }
        let priorHeadline = statusHeadline
        isTranscribingLocalVoice = true
        if runState != .working {
            statusHeadline = "Transcribing voice (Qwen3-ASR)…"
        }
        defer { isTranscribingLocalVoice = false }

        do {
            let transcript = try await localASRClient.transcribe(
                pcm16Data: pcm16Data,
                sampleRate: sampleRate,
                settings: preferences.localVoiceASR,
                contextPrompt: ""
            )
            guard !transcript.isEmpty else {
                if isVoiceActive && runState != .working {
                    statusHeadline = "Listening (Qwen3-ASR)…"
                } else if runState == .working {
                    statusHeadline = priorHeadline
                }
                return
            }
            log.append(channel: .user, title: "🎙️ \(transcript)")
            submitPrompt(transcript, source: .voice)
        } catch {
            noticeMessage = error.localizedDescription
            log.append(channel: .error, title: "Qwen3-ASR transcription failed", detail: error.localizedDescription)
            if isVoiceActive && runState != .working {
                statusHeadline = "Listening (Qwen3-ASR)…"
            } else if runState == .working {
                statusHeadline = priorHeadline
            }
        }
    }

    public func stopVoiceMode(playSound: Bool = true) {
        localVoiceGeneration &+= 1
        let isTaskRunning = (runState == .working)
        let teardownGeneration = isTaskRunning ? nil : teardownGuard.advance()
        if playSound { sounds.play(.voiceEnd) }
        isVoiceActive = false
        isLocalVoiceMode = false
        isTranscribingLocalVoice = false
        speechLevel = 0
        isUserSpeaking = false
        utteranceAccumulator.reset()
        localSpeaker.stop()
        audioEngine.stop()
        if !isTaskRunning {
            cursorOverlay.hide()
            cursorOverlay.restoreSystemCursorIfNeeded()
        }
        dropVoiceToolQueue()

        let staleTransceiver = realtimeTransceiver
        realtimeTransceiver = nil
        if staleTransceiver != nil || teardownGeneration != nil {
            let priorTeardown = pendingTeardownTask
            pendingTeardownTask = Task { [weak self] in
                await priorTeardown?.value
                await staleTransceiver?.disconnect()
                guard let self, let teardownGeneration else { return }
                if self.teardownGuard.shouldExecuteTeardown(forCapturedGeneration: teardownGeneration),
                   self.runState != .working {
                    await self.screenCapture.stop()
                }
            }
        }
        if runState == .listening || runState == .connecting {
            runState = .idle
            statusHeadline = "Ready"
        }
    }

    private func handleRealtimeEvent(_ event: RealtimeEvent) {
        switch event {
        case .connected(let sid):
            runState = .listening
            statusHeadline = "Listening — Speak to Skydive"
            log.append(channel: .system, title: "Realtime voice connected", detail: "Session ID: \(sid)")

        case .speechStarted:
            audioEngine.interruptPlayback()
            resumeVoiceToolsAfterUserTurn()
            statusHeadline = "Listening…"

        case .speechStopped:
            statusHeadline = "Thinking…"

        case .userTranscript(let text):
            resumeVoiceToolsAfterUserTurn()
            log.append(channel: .user, title: text)

        case .assistantTranscriptDelta(let delta):
            lastAssistantReply += delta

        case .audioDeltaPCM16(let pcm, let rate):
            audioEngine.enqueuePlaybackPCM16(pcm, sampleRate: rate)

        case .toolCall(let call):
            enqueueVoiceToolCall(call)

        case .turnCompleted:
            if !lastAssistantReply.isEmpty {
                log.append(channel: .assistant, title: lastAssistantReply)
            }
            if isVoiceActive && !isAgentActing && pendingVoiceToolCalls.isEmpty {
                runState = .listening
                statusHeadline = "Listening…"
            }

        case .error(let msg):
            noticeMessage = msg
            log.append(channel: .error, title: "Realtime error", detail: msg)

        case .disconnected(let reason):
            if isVoiceActive {
                stopVoiceMode(playSound: false)
                noticeMessage = "Voice disconnected: \(reason)"
            }
        }
    }

    // MARK: - Serialized Realtime Voice Tool Queue

    private func enqueueVoiceToolCall(_ call: ProposedToolCall) {
        if voiceToolsSuspended {
            // The user took control; answer stale calls without letting the model act or reply.
            log.append(channel: .safety, title: "Dropped voice tool call after takeover", detail: call.action.humanSummary)
            sendCancelledVoiceToolOutputs([call], message: "Cancelled: the user took physical control. Wait for new instructions.")
            return
        }
        pendingVoiceToolCalls.append(PendingVoiceToolCall(call: call, receivedAt: SessionTimestamp()))
        guard voiceToolWorkerTask == nil else { return }
        let workerID = UUID()
        voiceToolWorkerID = workerID
        voiceToolWorkerTask = Task { [weak self] in
            await self?.drainVoiceToolQueue(workerID: workerID)
        }
    }

    /// Executes queued voice tool calls strictly one at a time (FIFO). Every output is sent with
    /// `triggerResponse: false`; a single `createResponse()` is issued once the batch drains, so the
    /// model replies once per batch instead of once per call (unless the user interrupted).
    private func drainVoiceToolQueue(workerID: UUID) async {
        defer {
            // A cancelled worker finishing late must not clobber a newer worker's state.
            if voiceToolWorkerID == workerID {
                voiceToolWorkerID = nil
                voiceToolWorkerTask = nil
                isExecutingVoiceTool = false
                refreshAgentActing()
            }
        }

        while !pendingVoiceToolCalls.isEmpty, !voiceToolsSuspended, !Task.isCancelled {
            var sentOutputs = 0
            while !pendingVoiceToolCalls.isEmpty, !voiceToolsSuspended, !Task.isCancelled {
                let item = pendingVoiceToolCalls.removeFirst()
                isExecutingVoiceTool = true
                refreshAgentActing()

                let focus = FocusTracker.captureCurrentFocus()
                let readyTs = SessionTimestamp()
                let outcome = await executeGuardedAction(
                    item.call.action,
                    callID: item.call.id,
                    captureTs: item.receivedAt,
                    readyTs: readyTs,
                    focus: focus,
                    latestFrame: screenCapture.currentLatestFrame,
                    taskID: activeTask?.id
                )
                guard voiceToolWorkerID == workerID, !Task.isCancelled else { return }
                isExecutingVoiceTool = false
                refreshAgentActing()
                log.recordConnectionLatency(item.receivedAt.elapsedMilliseconds(to: SessionTimestamp()), kind: .modelRoundTrip)

                guard let transceiver = realtimeTransceiver else {
                    pendingVoiceToolCalls.removeAll()
                    return
                }
                if voiceToolsSuspended {
                    // Interrupted mid-execution: report it, but never trigger a new response.
                    sendCancelledVoiceToolOutputs([item.call], message: "Interrupted: the user took physical control. Wait for new instructions.")
                    return
                }
                await transceiver.sendToolOutput(
                    callID: item.call.id,
                    name: item.call.name,
                    output: outcome.message,
                    triggerResponse: false
                )
                sentOutputs += 1
                if outcome.didStop {
                    statusHeadline = outcome.stopSummary ?? "Done"
                }
            }

            if sentOutputs > 0, !voiceToolsSuspended, !Task.isCancelled {
                await realtimeTransceiver?.createResponse()
            }
            // Calls that arrived while `createResponse()` was in flight are drained by the outer loop.
        }
    }

    /// Clears queued (not yet started) voice tool calls after a takeover, answering them with
    /// `message`, and suspends further tool execution until the user's next turn.
    private func cancelQueuedVoiceToolCalls(reason message: String) {
        voiceToolsSuspended = true
        let dropped = pendingVoiceToolCalls.map(\.call)
        pendingVoiceToolCalls.removeAll()
        if !dropped.isEmpty {
            log.append(channel: .safety, title: "Cancelled \(dropped.count) queued voice action\(dropped.count == 1 ? "" : "s")")
            sendCancelledVoiceToolOutputs(dropped, message: message)
        }
    }

    /// Tool outputs for cancelled calls. Only sent to OpenAI Realtime, where they keep the
    /// conversation consistent without triggering a reply; Gemini Live would resume generation.
    private func sendCancelledVoiceToolOutputs(_ calls: [ProposedToolCall], message: String) {
        guard !calls.isEmpty, realtimeProvider == .openAIRealtime, let transceiver = realtimeTransceiver else { return }
        Task {
            for call in calls {
                await transceiver.sendToolOutput(callID: call.id, name: call.name, output: message, triggerResponse: false)
            }
        }
    }

    private func dropVoiceToolQueue() {
        pendingVoiceToolCalls.removeAll()
        voiceToolWorkerTask?.cancel()
        voiceToolWorkerTask = nil
        voiceToolWorkerID = nil
        isExecutingVoiceTool = false
        refreshAgentActing()
    }

    /// A new user turn (speech, transcript, or typed steering) re-arms voice tool execution.
    private func resumeVoiceToolsAfterUserTurn() {
        guard voiceToolsSuspended else { return }
        voiceToolsSuspended = false
        desktopInput.resetCancellation()
        if runState == .paused {
            runState = .listening
        }
    }

    // MARK: - Memory & Persistence Helpers

    public func reloadTasksAndNotes() async {
        guard let taskStore else { return }
        let allTasks = await taskStore.listTasks(limit: 50)
        recentTasks = allTasks
        queuedTasks = allTasks
            .filter { $0.state == .queued }
            .sorted { lhs, rhs in
                if lhs.priority != rhs.priority {
                    return lhs.priority > rhs.priority
                }
                if lhs.createdAt != rhs.createdAt {
                    return lhs.createdAt < rhs.createdAt
                }
                return lhs.id < rhs.id
            }
        pausedTasks = allTasks.filter { $0.state == .paused }
        savedNotes = await taskStore.listNotes()
    }

    public func saveNote(taskID: Int, path: String, content: String) async {
        try? await taskStore?.writeNote(taskID: taskID, path: path, content: content)
        await reloadTasksAndNotes()
    }

    public func resetMemory() async {
        startNewConversation()
        try? await taskStore?.resetMemoryAndCompletedTasks()
        await reloadTasksAndNotes()
        log.append(channel: .system, title: "Memory and completed tasks reset")
    }
}
