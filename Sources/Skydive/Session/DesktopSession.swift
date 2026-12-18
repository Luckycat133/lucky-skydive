import AccessibilitySupport
import AppKit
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
    public var isComposerVisible: Bool = true
    public var draftText: String = ""
    public var promptHistory: [String] = []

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

    // Interactive safety & click pacing prompts
    public var pendingGuardianAssessment: GuardianAssessment?
    public var pendingClickReview: PendingClickReview?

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
    private var realtimeTransceiver: RealtimeVoiceTransceiver?
    private var activeRunTask: Task<Void, Never>?
    private var guardianContinuation: CheckedContinuation<Bool, Never>?
    private var lastFrameSentAt: Date = .distantPast
    private var currentGoalPrompt: String = ""
    private var latestAXContext: String = ""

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
        applyPreferencesToSubsystems()
        agentLink.register(launcher: preferences.launcherShortcut, stop: preferences.stopShortcut)
        _ = physicalMonitor.start()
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
                self?.cursorOverlay.updatePosition(pt)
            }
        }
        desktopInput.onCursorClick = { [weak self] pt, btn in
            Task { @MainActor in
                self?.cursorOverlay.triggerClickRipple(at: pt, button: btn)
            }
        }
        desktopInput.onDrawingCommand = { [weak self] drawing in
            Task { @MainActor in
                self?.drawingOverlay.addDrawing(drawing)
            }
        }
        desktopInput.onInkCommand = { [weak self] stroke in
            Task { @MainActor in
                guard let self else { return }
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
        audioEngine.onPCM16Chunk = { [weak self] chunk, rate in
            guard let self else { return }
            Task { @MainActor in
                if self.isLocalVoiceMode {
                    guard !self.isTranscribingLocalVoice else { return }
                    if let completedPCM = self.utteranceAccumulator.append(pcm16Chunk: chunk, isSpeaking: self.isUserSpeaking) {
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

    // MARK: - User Actions & Multi-Task Queue

    public func submitPrompt(_ rawText: String? = nil) {
        let text = (rawText ?? draftText).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }

        guard text.utf8.count <= SkydiveConstants.maxInputUTF8Bytes else {
            noticeMessage = "Skydive input exceeds the 8192-byte limit."
            return
        }

        draftText = ""
        noticeMessage = nil
        if promptHistory.last != text {
            promptHistory.append(text)
        }

        // If native realtime voice session is already connected, steer it directly
        if isVoiceActive && !isLocalVoiceMode, let realtime = realtimeTransceiver {
            log.append(channel: .user, title: text)
            statusHeadline = "Steering live session…"
            Task {
                let frame = try? await screenCapture.captureSingleFrame(settings: preferences.captureSettings)
                await realtime.sendTextPrompt(text, latestFrame: frame)
            }
            return
        }

        // Multi-task priority queue: if a task is currently running, queue the new request cleanly
        if runState == .working {
            Task {
                if let queued = try? await taskStore?.createTask(
                    title: String(text.prefix(64)),
                    request: text,
                    state: .queued
                ) {
                    await reloadTasksAndNotes()
                    log.append(channel: .system, title: "Queued task #\(queued.id)", detail: text)
                    noticeMessage = "Queued next: \"\(queued.title)\""
                }
            }
            return
        }

        startTextVisionTask(prompt: text, existingTask: nil)
    }

    public func resumeTask(_ task: SessionTaskRecord) {
        guard runState != .working else {
            noticeMessage = "Wait for the current task to finish or stop it before resuming."
            return
        }
        startTextVisionTask(prompt: task.request, existingTask: task)
    }

    public func cancelQueuedTask(_ task: SessionTaskRecord) {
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

    public func continuePendingClick() {
        sounds.play(.confirm)
        desktopInput.continuePendingReview()
    }

    public func cancelPendingClick() {
        desktopInput.cancelAndReleaseAll()
    }

    public func approveGuardianAction() {
        sounds.play(.confirm)
        let cont = guardianContinuation
        guardianContinuation = nil
        pendingGuardianAssessment = nil
        cont?.resume(returning: true)
    }

    public func denyGuardianAction() {
        sounds.play(.stop)
        let cont = guardianContinuation
        guardianContinuation = nil
        pendingGuardianAssessment = nil
        cont?.resume(returning: false)
    }

    public func pauseForUserInterruption(reason: String) {
        guard runState == .working else { return }
        desktopInput.cancelAndReleaseAll()
        physicalMonitor.isAgentOperating = false
        cursorOverlay.hide()
        runState = .paused
        statusHeadline = "Paused — \(reason)"
        noticeMessage = "Control returned to you (\(reason))."
        log.append(channel: .safety, title: "User took control", detail: reason)

        activeRunTask?.cancel()
        activeRunTask = nil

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

        if let cont = guardianContinuation {
            guardianContinuation = nil
            pendingGuardianAssessment = nil
            cont.resume(returning: false)
        }

        desktopInput.cancelAndReleaseAll()
        physicalMonitor.isAgentOperating = false
        physicalMonitor.isClickReviewPending = false
        cursorOverlay.hide()

        if isVoiceActive {
            stopVoiceMode(playSound: false)
        }

        Task {
            await screenCapture.stop()
            _ = await recorder.finish()
            if let active = activeTask {
                try? await taskStore?.updateTask(id: active.id, state: .paused, completionSummary: reason)
                await reloadTasksAndNotes()
            }
        }

        runState = .idle
        statusHeadline = reason
        log.append(channel: .system, title: "Session stopped", detail: reason)
    }

    // MARK: - Vision + Tool Execution Loop

    private func startTextVisionTask(prompt: String, existingTask: SessionTaskRecord?) {
        activeRunTask?.cancel()
        applyPreferencesToSubsystems()

        let profile = preferences.activeProfile
        let apiKey = preferences.apiKey(for: profile.id)
        let isLocal = profile.baseURL.contains("127.0.0.1") || profile.baseURL.contains("localhost")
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

        runState = .working
        glassForm = .collapsed
        currentGoalPrompt = prompt
        statusHeadline = prompt
        lastAssistantReply = ""
        desktopInput.resetCancellation()
        log.append(channel: .user, title: prompt)

        let client = VisionTurnClient(profile: profile, apiKey: apiKey)
        self.visionClient = client

        activeRunTask = Task { [weak self] in
            guard let self else { return }
            await self.runVisionLoop(prompt: prompt, profile: profile, client: client, existingTask: existingTask)
        }
    }

    private func runVisionLoop(
        prompt: String,
        profile: EngineProfile,
        client: VisionTurnClient,
        existingTask: SessionTaskRecord?
    ) async {
        do {
            let taskRec: SessionTaskRecord?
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

            if preferences.cursorTreatment != .system {
                cursorOverlay.show()
            }

            var pendingToolFeedback: [(callID: String, name: String, result: String)] = []
            var stepPrompt: String? = prompt

            for step in 1...max(1, profile.maxStepsPerTurn) {
                if Task.isCancelled { break }

                statusHeadline = step == 1 ? "Observing screen…" : "Step \(step) — Thinking…"
                let captureTs = SessionTimestamp()
                let frame = try await screenCapture.captureSingleFrame(settings: preferences.captureSettings)
                desktopInput.updateGeometry(displayBounds: frame.displayBounds, pictureSize: frame.primaryViewportSize)
                statistics.sentFrames += 1

                let axPresentation = preferences.includeAccessibilityTree
                    ? axInspector.captureFrontmostPresentation()
                    : AccessibilityTreePresentation(text: "Accessibility context disabled.", focus: FocusTracker.captureCurrentFocus(), nodeCount: 0)
                latestAXContext = axPresentation.text

                let memoryText = await taskStore?.memoryPromptSummary() ?? ""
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
                    turnMetadata: buildTurnMetadata(for: frame)
                )

                metadataBuilder.beginTurn()
                let turnStartedAt = Date()
                let promptForRecord = stepPrompt ?? prompt
                let turn = try await client.sendTurn(
                    systemPrompt: systemPrompt,
                    input: ConversationStepInput(
                        userPrompt: stepPrompt,
                        frame: frame,
                        accessibilityText: axPresentation.text,
                        toolFeedback: pendingToolFeedback
                    )
                )
                stepPrompt = nil
                pendingToolFeedback.removeAll()

                let readyTs = SessionTimestamp()
                let turnLatencyMs = captureTs.elapsedMilliseconds(to: readyTs)
                statistics.turns += 1
                statistics.inputTokens += turn.inputTokens
                statistics.outputTokens += turn.outputTokens
                metadataBuilder.addTokens(turn.inputTokens + turn.outputTokens)
                log.recordConnectionLatency(turnLatencyMs, kind: .modelRoundTrip)

                if let reasoning = turn.reasoningText, !reasoning.isEmpty {
                    log.append(channel: .thinking, title: "Model reasoning", detail: reasoning)
                }
                if !turn.assistantText.isEmpty {
                    lastAssistantReply = turn.assistantText
                    log.append(
                        channel: .assistant,
                        title: turn.assistantText,
                        thumbnailJPEG: frame.jpegData
                    )
                    await taskStore?.appendHistory(taskID: taskRec?.id, role: "assistant", channel: "text", text: turn.assistantText)
                }
                let plannedSummaries = !turn.toolCalls.isEmpty
                    ? turn.toolCalls.map(\.action.humanSummary)
                    : turn.inlineActions.map(\.humanSummary)
                log.recordContextTurn(
                    userPrompt: promptForRecord,
                    assistantReply: turn.assistantText,
                    thumbnailJPEG: frame.jpegData,
                    inputTokens: turn.inputTokens,
                    outputTokens: turn.outputTokens,
                    toolSummaries: plannedSummaries,
                    timestamp: turnStartedAt,
                    completedAt: Date()
                )

                // Collect actions from tool calls or inline skydive DSL
                if turn.toolCalls.isEmpty && turn.inlineActions.isEmpty {
                    await finishTaskSuccessfully(taskRec: taskRec, summary: turn.assistantText.isEmpty ? "Completed" : turn.assistantText)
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
                        if result.didStop {
                            shouldStop = true
                            stopSummary = result.stopSummary
                            break
                        }
                    }
                } else {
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
                        if result.didStop {
                            shouldStop = true
                            stopSummary = result.stopSummary
                            break
                        }
                    }
                }

                if shouldStop {
                    await finishTaskSuccessfully(taskRec: taskRec, summary: stopSummary ?? lastAssistantReply)
                    return
                }

                // Brief settle pause before capturing the next visual state
                try await Task.sleep(for: .milliseconds(260))
            }

            await finishTaskSuccessfully(taskRec: taskRec, summary: "Reached step limit (\(profile.maxStepsPerTurn) steps).")
        } catch is CancellationError {
            // Handled by stop/interruption
        } catch let err as SkydiveError where err.localizedDescription == SkydiveError.cancelled.localizedDescription {
            // Handled by stop/interruption
        } catch {
            physicalMonitor.isAgentOperating = false
            cursorOverlay.hide()
            runState = .error
            noticeMessage = error.localizedDescription
            statusHeadline = "Error"
            log.append(channel: .error, title: "Execution failed", detail: error.localizedDescription)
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
        }
        activeTask = nil
        await reloadTasksAndNotes()

        // Optional local spoken summary when using Qwen ASR Voice Mode
        if isLocalVoiceMode && preferences.localVoiceASR.speakReplies && !summary.isEmpty {
            localSpeaker.speak(summary)
        }

        // Auto-promote the next queued task if present
        if let nextTask = await taskStore?.nextQueuedTask() {
            log.append(channel: .system, title: "Starting next queued task #\(nextTask.id)", detail: nextTask.title)
            startTextVisionTask(prompt: nextTask.request, existingTask: nextTask)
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

        // If click targets a bottom multi-display thumbnail slot, switch active display smoothly
        if case .click(_, _, let maybePt) = action,
           let pt = maybePt,
           let slot = latestFrame?.multiDisplayLayout?.hitTestThumbnail(atPicturePoint: pt) {
            let msg = switchActiveDisplay(identifier: slot.displayUUID)
            log.append(channel: .command, title: "Switched display via thumbnail", detail: msg)
            return ActionOutcome(message: msg, didStop: false, stopSummary: nil)
        }

        // Two-Layer Safety Guardian evaluation
        let willCallLLMGuardian = preferences.safetyStrictness != .off
            && preferences.guardianModel.enabled
            && SafetyGuardian.isMutatingAction(action)
        if willCallLLMGuardian {
            statusHeadline = "Checking this action for safety…"
        }

        let guardianKey = preferences.apiKey(for: preferences.selectedProfileID)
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

        let startTs = SessionTimestamp()
        statusHeadline = action.humanSummary
        physicalMonitor.isAgentOperating = true
        defer { physicalMonitor.isAgentOperating = false }

        do {
            try await desktopInput.execute(action)
            let endTs = SessionTimestamp()
            let sample = CommandTimingSample(
                id: callID,
                commandSummary: action.humanSummary,
                captureToReadyMs: captureTs.elapsedMilliseconds(to: readyTs),
                readyToStartMs: readyTs.elapsedMilliseconds(to: startTs),
                executionMs: startTs.elapsedMilliseconds(to: endTs)
            )
            statistics.completedActions += 1
            statistics.recentTimings.append(sample)
            if statistics.recentTimings.count > 100 {
                statistics.recentTimings.removeFirst()
            }
            metadataBuilder.recordCommand(action.humanSummary)
            log.append(channel: .command, title: action.humanSummary, timing: sample)
            return ActionOutcome(message: "OK: executed \(action.humanSummary)", didStop: false, stopSummary: nil)
        } catch {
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

        preferences.captureSettings.preferredDisplayUUID = target.uuid
        if let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == target.id
        }) {
            drawingOverlay.attach(to: screen)
        }
        return "Switched active display to \(target.name) (\(Int(target.bounds.width))×\(Int(target.bounds.height)))."
    }

    private func requestGuardianApproval(_ assessment: GuardianAssessment) async -> Bool {
        pendingGuardianAssessment = assessment
        return await withCheckedContinuation { continuation in
            guardianContinuation = continuation
        }
    }

    private func handleVFSCommand(_ cmd: VFSCommandKind, taskID: Int?) async -> String {
        guard let taskStore else { return "Task storage unavailable." }
        let scopeID: (String) -> (Int, String) = { path in
            if path.hasPrefix("task"), let slash = path.firstIndex(of: "/") {
                let numStr = path[path.index(path.startIndex, offsetBy: 4)..<slash]
                if let n = Int(numStr) {
                    return (n, String(path[path.index(after: slash)...]))
                }
            }
            return (0, path)
        }

        switch cmd {
        case .list:
            let notes = await taskStore.listNotes()
            return notes.map { $0.taskID == 0 ? $0.path : "task\($0.taskID)/\($0.path)" }.joined(separator: "\n")

        case .read(let path):
            let (tid, rel) = scopeID(path)
            return await taskStore.readNote(taskID: tid, path: rel) ?? "(file not found: \(path))"

        case .write(let path, let content):
            let (tid, rel) = scopeID(path)
            do {
                try await taskStore.writeNote(taskID: tid, path: rel, content: content)
                await reloadTasksAndNotes()
                return "Saved \(path)"
            } catch {
                return "Failed to write \(path): \(error.localizedDescription)"
            }

        case .append(let path, let content):
            let (tid, rel) = scopeID(path)
            do {
                try await taskStore.appendNote(taskID: tid, path: rel, content: content)
                await reloadTasksAndNotes()
                return "Appended to \(path)"
            } catch {
                return "Failed to append \(path): \(error.localizedDescription)"
            }

        case .search(let query):
            let notes = await taskStore.listNotes()
            let hits = notes.filter { $0.content.localizedCaseInsensitiveContains(query) || $0.path.localizedCaseInsensitiveContains(query) }
            return hits.isEmpty ? "No matches for \(query)" : hits.map { "\($0.path): \($0.content.prefix(160))" }.joined(separator: "\n")
        }
    }

    // MARK: - Live Voice Mode (Native Realtime WebSocket OR Local Qwen3-ASR + Hydrogen)

    public func startVoiceMode() {
        applyPreferencesToSubsystems()
        let profile = preferences.activeProfile

        guard permissions.snapshot.microphone else {
            permissions.request(.microphone)
            noticeMessage = "Allow microphone access to use voice."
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

        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.screenCapture.start(settings: self.preferences.captureSettings)
                let frame = try await self.screenCapture.captureSingleFrame(settings: self.preferences.captureSettings)
                self.desktopInput.updateGeometry(displayBounds: frame.displayBounds, pictureSize: frame.primaryViewportSize)

                let memoryText = await self.taskStore?.memoryPromptSummary() ?? ""
                let systemPrompt = SkydiveSystemPrompt.build(
                    pictureSize: frame.primaryViewportSize,
                    displayBounds: frame.displayBounds,
                    cursorSpeed: self.preferences.inputSettings.cursorSpeed,
                    symbolicHotKeysEnabled: self.preferences.inputSettings.symbolicHotKeysEnabled,
                    customInstructions: profile.customInstructions,
                    memorySummary: memoryText,
                    activeTasksSummary: "",
                    multiDisplaySummary: frame.multiDisplayLayout?.promptDescription() ?? ""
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
        sounds.play(.voiceStart)
        utteranceAccumulator.reset()
        utteranceAccumulator.updateSilenceCommitMs(preferences.localVoiceASR.silenceCommitMilliseconds)
        isVoiceActive = true
        isLocalVoiceMode = true
        isTranscribingLocalVoice = false
        runState = .listening
        glassForm = .collapsed
        statusHeadline = "Listening (Qwen3-ASR)…"
        noticeMessage = nil
        desktopInput.resetCancellation()

        do {
            try audioEngine.start(targetSampleRate: 16_000)
            log.append(
                channel: .system,
                title: "Local Qwen3-ASR voice listening",
                detail: "Endpoint: \(preferences.localVoiceASR.baseURL) (\(preferences.localVoiceASR.model)) → \(preferences.activeProfile.model)"
            )
        } catch {
            stopVoiceMode(playSound: false)
            noticeMessage = "Couldn’t start microphone: \(error.localizedDescription)"
            runState = .error
            log.append(channel: .error, title: "Local voice startup failed", detail: error.localizedDescription)
        }
    }

    private func handleLocalVoiceUtterance(_ pcm16Data: Data, sampleRate: Int) async {
        guard !pcm16Data.isEmpty else { return }
        isTranscribingLocalVoice = true
        statusHeadline = "Transcribing voice (Qwen3-ASR)…"
        defer { isTranscribingLocalVoice = false }

        do {
            let transcript = try await localASRClient.transcribe(
                pcm16Data: pcm16Data,
                sampleRate: sampleRate,
                settings: preferences.localVoiceASR,
                contextPrompt: preferences.activeProfile.name
            )
            guard !transcript.isEmpty else {
                if isVoiceActive && runState != .working {
                    statusHeadline = "Listening (Qwen3-ASR)…"
                }
                return
            }
            log.append(channel: .user, title: "🎙️ \(transcript)")
            submitPrompt(transcript)
        } catch {
            noticeMessage = error.localizedDescription
            log.append(channel: .error, title: "Qwen3-ASR transcription failed", detail: error.localizedDescription)
            if isVoiceActive && runState != .working {
                statusHeadline = "Listening (Qwen3-ASR)…"
            }
        }
    }

    public func stopVoiceMode(playSound: Bool = true) {
        if playSound { sounds.play(.voiceEnd) }
        isVoiceActive = false
        isLocalVoiceMode = false
        isTranscribingLocalVoice = false
        speechLevel = 0
        isUserSpeaking = false
        utteranceAccumulator.reset()
        localSpeaker.stop()
        audioEngine.stop()
        cursorOverlay.hide()
        Task {
            await realtimeTransceiver?.disconnect()
            realtimeTransceiver = nil
            await screenCapture.stop()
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
            statusHeadline = "Listening…"

        case .speechStopped:
            statusHeadline = "Thinking…"

        case .userTranscript(let text):
            log.append(channel: .user, title: text)

        case .assistantTranscriptDelta(let delta):
            lastAssistantReply += delta

        case .audioDeltaPCM16(let pcm, let rate):
            audioEngine.enqueuePlaybackPCM16(pcm, sampleRate: rate)

        case .toolCall(let call):
            Task {
                let focus = FocusTracker.captureCurrentFocus()
                let now = SessionTimestamp()
                let outcome = await executeGuardedAction(
                    call.action,
                    callID: call.id,
                    captureTs: now,
                    readyTs: now,
                    focus: focus,
                    latestFrame: screenCapture.currentLatestFrame,
                    taskID: activeTask?.id
                )
                await realtimeTransceiver?.sendToolOutput(callID: call.id, name: call.name, output: outcome.message)
                if outcome.didStop {
                    statusHeadline = outcome.stopSummary ?? "Done"
                }
            }

        case .turnCompleted:
            if !lastAssistantReply.isEmpty {
                log.append(channel: .assistant, title: lastAssistantReply)
            }
            if isVoiceActive {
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

    // MARK: - Memory & Persistence Helpers

    public func reloadTasksAndNotes() async {
        guard let taskStore else { return }
        let allTasks = await taskStore.listTasks(limit: 50)
        recentTasks = allTasks
        queuedTasks = allTasks.filter { $0.state == .queued }.reversed()
        pausedTasks = allTasks.filter { $0.state == .paused }
        savedNotes = await taskStore.listNotes()
    }

    public func saveNote(taskID: Int, path: String, content: String) async {
        try? await taskStore?.writeNote(taskID: taskID, path: path, content: content)
        await reloadTasksAndNotes()
    }

    public func resetMemory() async {
        try? await taskStore?.resetMemoryAndCompletedTasks()
        await reloadTasksAndNotes()
        log.append(channel: .system, title: "Memory and completed tasks reset")
    }
}
