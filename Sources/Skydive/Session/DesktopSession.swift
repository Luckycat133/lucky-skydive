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
    public var isMicrophoneMuted: Bool = false
    public var speechLevel: Float = 0
    public var isUserSpeaking: Bool = false

    // Live HUD activity state
    public var activeTask: SessionTaskRecord?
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

    private var taskStore: TaskStore?
    private var visionClient: VisionTurnClient?
    private var realtimeTransceiver: RealtimeVoiceTransceiver?
    private var activeRunTask: Task<Void, Never>?
    private var guardianContinuation: CheckedContinuation<Bool, Never>?
    private var frameForwardTask: Task<Void, Never>?
    private var lastFrameSentAt: Date = .distantPast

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
                let pic = self.screenCapture.currentLatestFrame?.pictureSize ?? self.desktopInput.pictureSize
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
                self?.speechLevel = reading.level
                self?.isUserSpeaking = reading.isSpeaking
            }
        }
        audioEngine.onPCM16Chunk = { [weak self] chunk, rate in
            guard let self else { return }
            Task {
                await self.realtimeTransceiver?.sendMicrophonePCM16(chunk, sampleRate: rate)
            }
        }

        screenCapture.onSampleBuffer = { [weak self] sampleBuffer in
            self?.recorder.appendVideoSample(sampleBuffer)
        }
        screenCapture.onFrame = { [weak self] frame in
            guard let self else { return }
            Task { @MainActor in
                self.desktopInput.updateGeometry(displayBounds: frame.displayBounds, pictureSize: frame.pictureSize)
                if self.isVoiceActive, Date().timeIntervalSince(self.lastFrameSentAt) >= 1.0 {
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

    // MARK: - User Actions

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

        // If realtime voice session is already connected, steer it directly
        if isVoiceActive, let realtime = realtimeTransceiver {
            log.append(channel: .user, title: text)
            statusHeadline = "Steering live session…"
            Task {
                let frame = try? await screenCapture.captureSingleFrame(settings: preferences.captureSettings)
                await realtime.sendTextPrompt(text, latestFrame: frame)
            }
            return
        }

        startTextVisionTask(prompt: text)
    }

    public func toggleVoiceMode() {
        if isVoiceActive {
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
    }

    public func stopEverything(reason: String = "Stopped by user") {
        sounds.play(.stop)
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

    private func startTextVisionTask(prompt: String) {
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
        statusHeadline = prompt
        lastAssistantReply = ""
        desktopInput.resetCancellation()
        log.append(channel: .user, title: prompt)

        let client = VisionTurnClient(profile: profile, apiKey: apiKey)
        self.visionClient = client

        activeRunTask = Task { [weak self] in
            guard let self else { return }
            await self.runVisionLoop(prompt: prompt, profile: profile, client: client)
        }
    }

    private func runVisionLoop(prompt: String, profile: EngineProfile, client: VisionTurnClient) async {
        do {
            let taskRec = try await taskStore?.createTask(
                title: String(prompt.prefix(64)),
                request: prompt,
                state: .active
            )
            self.activeTask = taskRec
            await reloadTasksAndNotes()
            await taskStore?.appendHistory(taskID: taskRec?.id, role: "user", channel: "text", text: prompt)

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
                desktopInput.updateGeometry(displayBounds: frame.displayBounds, pictureSize: frame.pictureSize)
                statistics.sentFrames += 1

                let axPresentation = preferences.includeAccessibilityTree
                    ? axInspector.captureFrontmostPresentation()
                    : AccessibilityTreePresentation(text: "Accessibility context disabled.", focus: FocusTracker.captureCurrentFocus(), nodeCount: 0)

                let memoryText = await taskStore?.memoryPromptSummary() ?? ""
                let systemPrompt = SkydiveSystemPrompt.build(
                    pictureSize: frame.pictureSize,
                    displayBounds: frame.displayBounds,
                    cursorSpeed: preferences.inputSettings.cursorSpeed,
                    symbolicHotKeysEnabled: preferences.inputSettings.symbolicHotKeysEnabled,
                    customInstructions: profile.customInstructions,
                    memorySummary: memoryText,
                    activeTasksSummary: taskRec.map { "#\($0.id): \($0.title)" } ?? ""
                )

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
                statistics.turns += 1
                statistics.inputTokens += turn.inputTokens
                statistics.outputTokens += turn.outputTokens

                if let reasoning = turn.reasoningText, !reasoning.isEmpty {
                    log.append(channel: .thinking, title: "Model reasoning", detail: reasoning)
                }
                if !turn.assistantText.isEmpty {
                    lastAssistantReply = turn.assistantText
                    log.append(channel: .assistant, title: turn.assistantText)
                    await taskStore?.appendHistory(taskID: taskRec?.id, role: "assistant", channel: "text", text: turn.assistantText)
                }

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
            await reloadTasksAndNotes()
        }
        runState = .idle
        statusHeadline = summary.isEmpty ? "Done" : String(summary.prefix(80))
        if !summary.isEmpty {
            lastAssistantReply = summary
        }
        sounds.play(.confirm)
    }

    // MARK: - Guarded Single Action Execution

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

        // Evaluate with SafetyGuardian
        let assessment = SafetyGuardian.evaluate(
            action: action,
            focus: focus,
            strictness: preferences.safetyStrictness
        )

        if assessment.verdict == .requiresApproval {
            statusHeadline = "Checking action for safety…"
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
            log.append(channel: .command, title: action.humanSummary, timing: sample)
            return ActionOutcome(message: "OK: executed \(action.humanSummary)", didStop: false, stopSummary: nil)
        } catch {
            log.append(channel: .error, title: "Command failed: \(action.humanSummary)", detail: error.localizedDescription)
            return ActionOutcome(message: "Error: \(error.localizedDescription)", didStop: false, stopSummary: nil)
        }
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

    // MARK: - Live Voice + Video Realtime Mode

    public func startVoiceMode() {
        applyPreferencesToSubsystems()
        let profile = preferences.activeProfile
        guard profile.provider.supportsNativeVoiceStream else {
            noticeMessage = "Select OpenAI Realtime or Gemini Live in Settings → Providers for live voice streaming."
            return
        }

        let apiKey = preferences.apiKey(for: profile.id)
        guard !apiKey.isEmpty else {
            noticeMessage = "Add an API key for \(profile.name) in Settings → Providers."
            return
        }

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

        sounds.play(.voiceStart)
        isVoiceActive = true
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
                self.desktopInput.updateGeometry(displayBounds: frame.displayBounds, pictureSize: frame.pictureSize)

                let memoryText = await self.taskStore?.memoryPromptSummary() ?? ""
                let systemPrompt = SkydiveSystemPrompt.build(
                    pictureSize: frame.pictureSize,
                    displayBounds: frame.displayBounds,
                    cursorSpeed: self.preferences.inputSettings.cursorSpeed,
                    symbolicHotKeysEnabled: self.preferences.inputSettings.symbolicHotKeysEnabled,
                    customInstructions: profile.customInstructions,
                    memorySummary: memoryText,
                    activeTasksSummary: ""
                )

                try self.audioEngine.start(targetSampleRate: profile.provider.audioSampleRate)
                try await transceiver.connect(systemPrompt: systemPrompt, pictureSize: frame.pictureSize) { [weak self] event in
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

    public func stopVoiceMode(playSound: Bool = true) {
        if playSound { sounds.play(.voiceEnd) }
        isVoiceActive = false
        speechLevel = 0
        isUserSpeaking = false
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
        recentTasks = await taskStore.listTasks(limit: 40)
        savedNotes = await taskStore.listNotes()
    }

    public func saveNote(taskID: Int, path: String, content: String) async {
        try? await taskStore?.writeNote(taskID: taskID, path: path, content: content)
        await reloadTasksAndNotes()
    }

    public func resetMemory() async {
        try? await taskStore?.resetMemoryAndCompletedTasks()
        await reloadTasksAndNotes()
        log.append(channel: .system, title: "Reset Skydive's memory and completed tasks")
    }
}
