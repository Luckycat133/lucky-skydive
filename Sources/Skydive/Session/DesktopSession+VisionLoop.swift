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

        func startTextVisionTask(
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
            // Return borrowed focus back to the user's prior app before Step 1 captures AX tree or types/clicks.
            if let returnedTo = borrowedFocus.returnFocusIfAppropriate() {
                log.append(channel: .system, title: "Returned focus to \(returnedTo)")
            }
            pendingIssueRecovery = nil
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

            let client: VisionTurnClient
            if let existingClient = self.visionClient, existingClient.matches(profile: profile, apiKey: apiKey), existingTask == nil {
                client = existingClient
            } else {
                client = VisionTurnClient(profile: profile, apiKey: apiKey)
                self.visionClient = client
            }
            steeringMailbox.clear()
            pendingRegionCropAttachments.removeAll()
            interruptedForLiveSteering = false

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

        func runVisionLoop(
            prompt: String,
            profile: EngineProfile,
            client: VisionTurnClient,
            existingTask: SessionTaskRecord?,
            resumeContext: String? = nil,
            attachments: [ComposerAttachment] = []
        ) async {
            let runToken = UUID()
            activeVisionRunToken = runToken
            let isLocalOnDevice = VisionTurnClient.isLocalLoopbackEndpoint(profile.baseURL)
                && !profile.model.lowercased().hasPrefix("gemini-")
                && !profile.model.lowercased().hasPrefix("claude-")
                && !profile.model.lowercased().hasPrefix("gpt-")
            log.configureConnectionThresholds(isRealtime: false, isLocalOnDeviceModel: isLocalOnDevice)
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
                    do {
                        try await taskStore?.updateTask(id: existingTask.id, state: .active)
                    } catch {
                        let message = "Failed to mark task #\(existingTask.id) active: \(error.localizedDescription)"
                        pendingStateSyncNotes.append("Task store state-sync drift: \(message)")
                        log.append(channel: .system, title: "Task state sync warning", detail: message)
                    }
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
                    do {
                        let firstFrame = try await screenCapture.captureSingleFrame(settings: preferences.captureSettings)
                        do {
                            _ = try recorder.start(configuration: preferences.recordingConfig, videoSize: firstFrame.pictureSize)
                        } catch {
                            let detail = error.localizedDescription
                            pendingStateSyncNotes.append("Recording start failed: \(detail)")
                            log.append(channel: .system, title: "Recording start failed", detail: detail)
                        }
                    } catch {
                        let detail = error.localizedDescription
                        pendingStateSyncNotes.append("Initial capture frame failed: \(detail)")
                        log.append(channel: .system, title: "Initial capture frame failed", detail: detail)
                    }
                    do {
                        try await screenCapture.start(settings: preferences.captureSettings)
                    } catch {
                        let detail = error.localizedDescription
                        pendingStateSyncNotes.append("Screen capture start failed: \(detail)")
                        log.append(channel: .system, title: "Screen capture start failed", detail: detail)
                    }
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

                    if interruptedForLiveSteering {
                        interruptedForLiveSteering = false
                        desktopInput.resetCancellation()
                    }

                    var contextUpdates: [String] = []
                    if !pendingStateSyncNotes.isEmpty {
                        contextUpdates.append(contentsOf: pendingStateSyncNotes)
                        pendingStateSyncNotes.removeAll()
                    }

                    // Drain any live voice/text steering messages that arrived during the previous step.
                    if let batch = steeringMailbox.drainCoalesced() {
                        contextUpdates.append(batch.promptBlock)
                        if !batch.attachments.isEmpty {
                            stepAttachments.append(contentsOf: batch.attachments)
                        }
                        noticeMessage = nil
                    }

                    // Attach any zoomed-in Retina region crops produced by `inspect_region`.
                    if !pendingRegionCropAttachments.isEmpty {
                        stepAttachments.append(contentsOf: pendingRegionCropAttachments)
                        pendingRegionCropAttachments.removeAll()
                    }

                    if !contextUpdates.isEmpty {
                        let joinedUpdates = contextUpdates.joined(separator: "\n\n")
                        if let existingPrompt = stepPrompt, !existingPrompt.isEmpty {
                            stepPrompt = "\(existingPrompt)\n\n\(joinedUpdates)"
                        } else {
                            stepPrompt = joinedUpdates
                        }
                    }

                    statusHeadline = step == 1 ? "Observing screen…" : "Step \(step) — Thinking…"
                    let captureTs = SessionTimestamp()
                    let captureConfig: ScreenCaptureSettings = {
                        var cfg = preferences.captureSettings
                        let tunedCapture = ModelCapabilityEmulator.recommendedLocalCaptureDimension(
                            baseURL: profile.baseURL,
                            model: profile.model,
                            userConfiguredMaxDimension: cfg.maxDimension
                        )
                        cfg.maxDimension = tunedCapture.maxDimension
                        cfg.jpegQuality = min(cfg.jpegQuality, tunedCapture.jpegQuality)
                        return cfg
                    }()
                    let store = taskStore
                    async let capturedFrameTask = screenCapture.captureSingleFrame(settings: captureConfig)
                    async let memorySummaryTask: String = {
                        await store?.memoryPromptSummary() ?? ""
                    }()

                    let axPresentation = preferences.includeAccessibilityTree
                        ? axInspector.captureFrontmostPresentation()
                        : AccessibilityTreePresentation(text: "Accessibility context disabled.", focus: FocusTracker.captureCurrentFocus(), nodeCount: 0)
                    latestAXContext = axPresentation.text
                    let runningAppsSummary = MacAppFocusController.runningGUIAppsPromptSummary()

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

                    let cleanAssistantText = ModelCapabilityEmulator.sanitizeDisplayReply(turn.assistantText)
                    if !cleanAssistantText.isEmpty {
                        lastAssistantReply = cleanAssistantText
                        // In simulated full-duplex local voice mode, speak brief intermediate replies aloud
                        // while executing actions (interrupted instantly if the user barges in).
                        if isLocalVoiceMode && isVoiceActive && preferences.localVoiceASR.speakReplies && !plannedSummaries.isEmpty {
                            localSpeaker.enqueue(cleanAssistantText)
                        }
                        log.append(
                            channel: .assistant,
                            title: cleanAssistantText,
                            detail: plannedSummaries.isEmpty ? "" : plannedSummaries.joined(separator: ", "),
                            thumbnailJPEG: frame.jpegData,
                            rawPayload: rawToolPayload
                        )
                        await taskStore?.appendHistory(taskID: taskRec?.id, role: "assistant", channel: "text", text: cleanAssistantText)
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
                        if !steeringMailbox.isEmpty {
                            continue
                        }
                        let fallbackSummary = !cleanAssistantText.isEmpty
                            ? cleanAssistantText
                            : (executedActionSummaries.isEmpty ? "Completed." : "Completed: \(executedActionSummaries.suffix(3).joined(separator: ", "))")
                        await finishTaskSuccessfully(taskRec: taskRec, summary: fallbackSummary)
                        return
                    }

                    var shouldStop = false
                    var stopSummary: String?

                    if !turn.toolCalls.isEmpty {
                        for call in turn.toolCalls {
                            if Task.isCancelled { break }
                            if interruptedForLiveSteering {
                                pendingToolFeedback.append((
                                    call.id,
                                    call.name,
                                    "Commands interrupted for launcher steering. Earlier commands may already have taken effect. Use this picture to decide what to do next."
                                ))
                                continue
                            }
                            let result = await executeGuardedAction(
                                call.action,
                                callID: call.id,
                                captureTs: captureTs,
                                readyTs: readyTs,
                                focus: axPresentation.focus,
                                latestFrame: frame,
                                taskID: taskRec?.id
                            )
                            if interruptedForLiveSteering {
                                pendingToolFeedback.append((
                                    call.id,
                                    call.name,
                                    "Commands interrupted for launcher steering. Earlier commands may already have taken effect. Use this picture to decide what to do next."
                                ))
                                continue
                            }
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
                            if Task.isCancelled || interruptedForLiveSteering {
                                if interruptedForLiveSteering {
                                    inlineFeedback.append("Commands interrupted for launcher steering. Earlier commands may already have taken effect. Use this picture to decide what to do next.")
                                }
                                break
                            }
                            let result = await executeGuardedAction(
                                action,
                                callID: UUID().uuidString,
                                captureTs: captureTs,
                                readyTs: readyTs,
                                focus: axPresentation.focus,
                                latestFrame: frame,
                                taskID: taskRec?.id
                            )
                            if interruptedForLiveSteering {
                                inlineFeedback.append("Commands interrupted for launcher steering. Earlier commands may already have taken effect. Use this picture to decide what to do next.")
                                break
                            }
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

                    if interruptedForLiveSteering {
                        interruptedForLiveSteering = false
                        desktopInput.resetCancellation()
                        continue
                    }

                    if shouldStop {
                        // Flush final tool results into the retained VisionTurnClient so the next user prompt
                        // continues cleanly in the same multi-turn conversation without dangling tool_calls.
                        if !pendingToolFeedback.isEmpty {
                            await client.recordPendingToolResults(pendingToolFeedback)
                            pendingToolFeedback.removeAll()
                        }
                        // If the user steered us live while the last step was executing, keep going!
                        if !steeringMailbox.isEmpty {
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
                let lowerErr = error.localizedDescription.lowercased()
                let isQuotaError = lowerErr.contains("429") || lowerErr.contains("quota") || lowerErr.contains("rate limit") || lowerErr.contains("daily limit")
                let fallback = ComposerIssueRecovery.selectFallbackProfile(
                    currentID: profile.id,
                    profiles: preferences.profiles,
                    preferLocalOnQuotaError: isQuotaError
                )
                pendingIssueRecovery = ComposerIssueRecovery(
                    failedPrompt: prompt,
                    fallbackProfileID: fallback?.id,
                    fallbackProfileName: fallback?.name
                )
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

        func finishTaskSuccessfully(taskRec: SessionTaskRecord?, summary: String) async {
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
            let cleanSummary = ModelCapabilityEmulator.sanitizeDisplayReply(summary)
            if !cleanSummary.isEmpty {
                lastAssistantReply = cleanSummary
            }
            sounds.play(.confirm)
        }

        // MARK: - Guarded Single Action Execution (Layer 1 + Layer 2 LLM Guardian)
}
