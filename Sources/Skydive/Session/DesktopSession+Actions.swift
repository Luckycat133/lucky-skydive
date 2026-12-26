import AccessibilitySupport
import AppKit
import DesktopCapture
import DesktopControl
import Foundation
import SkyPermissions
import SkydiveSupport
import SkydiveTransceiver

@MainActor
extension DesktopSession {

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
                let steerSource: SteeringMailbox.Source = (source == .voice) ? .voice : .text
                steeringMailbox.enqueue(text, source: steerSource, attachments: attachmentsSnapshot)
                // Interrupt any remaining actions in the current multi-action batch immediately so the model
                // re-observes and steers right away (simulated full-duplex barge-in / REA steering parity).
                interruptedForLiveSteering = true
                desktopInput.cancelAndReleaseAll()
                localSpeaker.stop()
                if currentGoalPrompt.isEmpty {
                    currentGoalPrompt = text
                } else {
                    currentGoalPrompt += "\nLive user follow-up: \(text)"
                }
                statusHeadline = "Steering: \(String(text.prefix(48)))"
                noticeMessage = steeringMailbox.queueReminderText() ?? "Received live update — steering immediately…"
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

        /// Explicitly enqueues a prompt to run after the current task finishes (preserving multi-task queue UX
        /// alongside default live mid-run steering).
        public func queuePromptForNextTask(_ rawText: String? = nil, source: TaskInputSource = .text) {
            let raw = (rawText ?? draftText).trimmingCharacters(in: .whitespacesAndNewlines)
            let attachmentsSnapshot = pendingAttachments
            guard !raw.isEmpty || !attachmentsSnapshot.isEmpty else { return }
            guard runState == .working else {
                submitPrompt(raw, source: source)
                return
            }

            let text = raw.isEmpty ? Self.defaultPromptForAttachments(attachmentsSnapshot) : raw
            guard text.utf8.count <= SkydiveConstants.maxInputUTF8Bytes else {
                noticeMessage = "Skydive input exceeds the 8192-byte limit."
                return
            }

            draftText = ""
            pendingAttachments.removeAll()
            if promptHistory.last != text {
                promptHistory.append(text)
            }

            let attachmentDetail = Self.attachmentLogSummary(attachmentsSnapshot)
            let firstAttachmentThumb = attachmentsSnapshot.first(where: { $0.imageJPEGData != nil })?.imageJPEGData
            let priority = TaskPriorityClassifier.classify(request: text, source: source)
            Task {
                if let queued = try? await taskStore?.createTask(
                    title: String(text.prefix(64)),
                    request: text,
                    state: .queued,
                    priority: priority
                ) {
                    if !attachmentsSnapshot.isEmpty {
                        queuedTaskAttachments[queued.id] = attachmentsSnapshot
                    }
                    await reloadTasksAndNotes()
                    let queueDetail = attachmentDetail.isEmpty ? text : "\(text)\n\(attachmentDetail)"
                    log.append(
                        channel: .system,
                        title: "Queued task #\(queued.id)",
                        detail: queueDetail,
                        thumbnailJPEG: firstAttachmentThumb
                    )
                    noticeMessage = "Queued next: \"\(queued.title)\""
                }
            }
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
        func buildResumeContext(for task: SessionTaskRecord) async -> String? {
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

        public func clearAnnotations() {
            let hadAnnotations = annotationCount > 0
            drawingOverlay.clear(id: nil)
            if hadAnnotations {
                pendingStateSyncNotes.append(
                    "User cleared desktop shapes, labels and ink. Tools reset. Start with absolute coordinates."
                )
            }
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

        func resolveGuardianApproval(_ approved: Bool) {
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
                    do {
                        try await taskStore?.updateTask(id: active.id, state: .paused, completionSummary: "Paused: \(reason)")
                    } catch {
                        let detail = "Task #\(active.id) pause failed: \(error.localizedDescription)"
                        pendingStateSyncNotes.append("Task store state-sync drift: \(detail)")
                        log.append(channel: .system, title: "Task state sync drift", detail: detail)
                    }
                    await reloadTasksAndNotes()
                }
            }
        }

        public func stopEverything(reason: String = "Stopped by user") {
            sounds.play(.stop)
            localSpeaker.stop()
            isAssistantSpeaking = false
            audioEngine.meter.setAssistantSpeaking(false)
            metadataBuilder.reset()
            steeringMailbox.clear()
            pendingRegionCropAttachments.removeAll()
            pendingIssueRecovery = nil
            pendingStateSyncNotes.removeAll()
            interruptedForLiveSteering = false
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
                    do {
                        try await self.taskStore?.updateTask(id: active.id, state: .paused, completionSummary: reason)
                    } catch {
                        let detail = "Task #\(active.id) stop-pause failed: \(error.localizedDescription)"
                        self.pendingStateSyncNotes.append("Task store state-sync drift: \(detail)")
                        self.log.append(channel: .system, title: "Task state sync drift", detail: detail)
                    }
                    await self.reloadTasksAndNotes()
                }
            }

            runState = .idle
            statusHeadline = reason
            log.append(channel: .system, title: "Session stopped", detail: reason)
        }

        // MARK: - Vision + Tool Execution Loop
}
