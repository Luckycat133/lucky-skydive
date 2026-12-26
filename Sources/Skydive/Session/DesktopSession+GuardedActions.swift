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

        struct ActionOutcome {
            let message: String
            let didStop: Bool
            let stopSummary: String?
        }

        func executeGuardedAction(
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

            if case .task(let taskCmd) = action {
                switch taskCmd {
                case .title(let newTitle):
                    let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        statusHeadline = trimmed
                        if let taskID {
                            try? await taskStore?.updateTask(id: taskID, title: String(trimmed.prefix(64)))
                            await reloadTasksAndNotes()
                        }
                    }
                    log.append(channel: .command, title: action.humanSummary)
                    return ActionOutcome(message: "Updated task title to \"\(trimmed)\".", didStop: false, stopSummary: nil)

                case .queue(let title, let request):
                    let priority = TaskPriorityClassifier.classify(request: request, source: .text)
                    if let created = try? await taskStore?.createTask(
                        title: String(title.prefix(64)),
                        request: request,
                        state: .queued,
                        priority: priority
                    ) {
                        await reloadTasksAndNotes()
                        log.append(channel: .command, title: "Model queued task #\(created.id)", detail: created.title)
                        return ActionOutcome(message: "Queued task #\(created.id): \(created.title)", didStop: false, stopSummary: nil)
                    }
                    return ActionOutcome(message: "Failed to queue task.", didStop: false, stopSummary: nil)

                case .activate(let targetID):
                    try? await taskStore?.updateTask(id: targetID, priority: TaskPriorityClassifier.runNextPromotionPriority)
                    await reloadTasksAndNotes()
                    log.append(channel: .command, title: "Promoted task #\(targetID) to Run Next")
                    return ActionOutcome(message: "Promoted task #\(targetID) to run next.", didStop: false, stopSummary: nil)

                case .stop(let reason, _):
                    return ActionOutcome(message: "Task stopped: \(reason)", didStop: true, stopSummary: reason)
                }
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
                let msg = await MacAppFocusController.focusApplication(named: appName)
                log.append(channel: .command, title: action.humanSummary, detail: msg)
                return ActionOutcome(message: msg, didStop: false, stopSummary: nil)
            }

            if case .inspectRegion(let rx, let ry, let rw, let rh) = action {
                let msg = handleInspectRegion(
                    pictureRect: CGRect(x: rx, y: ry, width: rw, height: rh),
                    latestFrame: latestFrame
                )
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
                let previewJPEG = makeGuardianPreviewCrop(for: action, latestFrame: latestFrame)
                let enriched = assessment.withTargetEvidence(
                    appName: focus?.applicationName,
                    previewJPEG: previewJPEG
                )
                log.append(channel: .safety, title: "Approval required: \(enriched.actionSummary)", detail: enriched.reason)
                let approved = await requestGuardianApproval(enriched)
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

        func buildTurnMetadata(for frame: CapturedFrame) -> PromptMetadata {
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

        func switchActiveDisplay(identifier: String) -> String {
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

        /// Points the per-display annotation board and agent cursor overlay at the screen being captured.
        func attachOverlay(toDisplayID displayID: CGDirectDisplayID, displayUUID: String) {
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
        func requestGuardianApproval(_ assessment: GuardianAssessment) async -> Bool {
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

        func refreshAgentActing() {
            let acting = activeVisionRunToken != nil || isExecutingVoiceTool
            if isAgentActing != acting {
                isAgentActing = acting
            }
        }

        func handleVFSCommand(_ cmd: VFSCommandKind, taskID: Int?) async -> String {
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

            case .learnHotword(let term):
                await adaptiveMemory.learnHotword(term)
                return "Learned hotword: \(term)"

            case .learnCorrection(let misheard, let replacement):
                await adaptiveMemory.learnASRCorrection(misheard: misheard, replacement: replacement)
                return "Learned ASR correction: \(misheard) -> \(replacement)"

            case .learnAlias(let phrase, let target):
                await adaptiveMemory.learnAlias(phrase: phrase, target: target)
                return "Learned alias: \(phrase) -> \(target)"

            case .learnWorkflow(let trigger, let appContext, let steps):
                await adaptiveMemory.recordWorkflow(trigger: trigger, appContext: appContext, steps: steps)
                return "Learned workflow: \(trigger) (\(steps.count) steps)"
            }
        }

        // MARK: - Memory & Persistence Helpers
}
