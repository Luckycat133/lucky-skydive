import AccessibilitySupport
import AVFoundation
import DesktopCapture
import DesktopControl
import Foundation
import SkyPermissions
import SkydiveSupport
import SkydiveTransceiver

/// Voice lifecycle, local Qwen3-ASR live transcription with generation-guarded stop cancellation,
/// and serialized Realtime WebSocket tool execution extracted from `DesktopSession`.
extension DesktopSession {
    public func toggleVoiceMode() {
        if isVoiceActive {
            if isLocalVoiceMode, let buffered = utteranceAccumulator.flushIfSpeech() {
                // Capture the pre-stop teardown generation so manual mic-off still commits the
                // final spoken phrase, while an explicit `stopEverything` cancels it cleanly.
                let flushGen = localVoiceGeneration
                let stopGen = teardownGuard.advance()
                stopVoiceMode(playSound: true, preserveTeardownGeneration: true)
                Task { @MainActor [weak self] in
                    await self?.handleLocalVoiceUtterance(
                        buffered,
                        sampleRate: 16_000,
                        capturedVoiceGeneration: flushGen,
                        manualFlushTeardownGeneration: stopGen
                    )
                }
            } else {
                stopVoiceMode()
            }
        } else {
            startVoiceMode()
        }
    }

    public func toggleMicrophoneMute() {
        isMicrophoneMuted.toggle()
        audioEngine.setMuted(isMicrophoneMuted)
    }

    public func checkLocalQwenASRHealth() async -> LocalQwenASRHealth {
        await localASRClient.checkHealth(baseURL: preferences.localVoiceASR.baseURL)
    }

    public func ensureLocalQwenASRReady() async -> LocalQwenASRHealth {
        var settings = preferences.localVoiceASR
        settings.autoStartLocalServer = true
        return await localASRClient.ensureServerReady(settings: settings)
    }

    // MARK: - Live Voice Mode (Native Realtime WebSocket OR Local Qwen3-ASR)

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

        // Route 1: Local Qwen3-ASR Voice Mode for any non-realtime LLM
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
        log.configureConnectionThresholds(isRealtime: true)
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
                    runningAppsSummary: MacAppFocusController.runningGUIAppsPromptSummary()
                )

                // Voice may have been stopped (or restarted) while the screen capture was starting.
                guard self.isRealtimeVoiceStartCurrent(transceiver) else { return }
                // Audio startup runs off the main actor. If this start goes stale while it runs, whoever made it
                // stale (stopVoiceMode / a new start) already queued its own stop or start after this one.
                try await self.audioEngine.startAsync(
                    targetSampleRate: profile.provider.audioSampleRate,
                    enableVoiceProcessing: self.preferences.localVoiceASR.enableVoiceProcessing
                )
                guard self.isRealtimeVoiceStartCurrent(transceiver) else { return }
                try await transceiver.connect(systemPrompt: systemPrompt, pictureSize: frame.primaryViewportSize) { [weak self] event in
                    Task { @MainActor in
                        // Drop late events from a stopped/replaced session (they could otherwise touch the
                        // audio engine while a new session's mic is still starting).
                        guard let self, self.realtimeTransceiver === transceiver else { return }
                        self.handleRealtimeEvent(event)
                    }
                }
            } catch {
                guard self.isRealtimeVoiceStartCurrent(transceiver) else { return }
                self.stopVoiceMode(playSound: false)
                self.pendingIssueRecovery = nil
                self.noticeMessage = "Couldn’t start voice: \(error.localizedDescription)"
                self.runState = .error
                self.log.append(channel: .error, title: "Voice startup failed", detail: error.localizedDescription)
            }
        }
    }

    /// True while `transceiver`'s realtime voice start is still the active one (not stopped or replaced).
    private func isRealtimeVoiceStartCurrent(_ transceiver: RealtimeVoiceTransceiver) -> Bool {
        isVoiceActive && !isLocalVoiceMode && realtimeTransceiver === transceiver
    }

    /// True while the local voice start with `generation` is still the active one (not stopped or replaced).
    private func isLocalVoiceStartCurrent(_ generation: UInt64) -> Bool {
        localVoiceGeneration == generation && isVoiceActive && isLocalVoiceMode
    }

    func startLocalQwenVoiceMode() {
        localVoiceGeneration &+= 1
        let generation = localVoiceGeneration
        let wasWorking = (runState == .working)
        // Play before the mic opens so the chime isn't picked up as speech.
        sounds.play(.voiceStart)
        utteranceAccumulator.reset()
        utteranceAccumulator.updateSilenceCommitMs(preferences.localVoiceASR.silenceCommitMs)
        isVoiceActive = true
        isLocalVoiceMode = true
        isTranscribingLocalVoice = false
        if !wasWorking {
            // Show the capsule right away; the mic can take seconds to open (e.g. Bluetooth HFP).
            runState = .connecting
            statusHeadline = "Starting microphone…"
            glassForm = .collapsed
            desktopInput.resetCancellation()
        }
        noticeMessage = nil

        let asrSettings = preferences.localVoiceASR
        let activeModelName = preferences.activeProfile.model
        Task { @MainActor [weak self] in
            guard let self else { return }
            // Voice may have been stopped before this task ran; checking and enqueueing must stay in one
            // synchronous step. If the start goes stale later, whoever made it stale queues its own stop/start.
            guard self.isLocalVoiceStartCurrent(generation) else { return }
            do {
                try await self.audioEngine.startAsync(
                    targetSampleRate: 16_000,
                    enablePlayback: false,
                    enableVoiceProcessing: asrSettings.enableVoiceProcessing
                )
            } catch {
                guard self.isLocalVoiceStartCurrent(generation) else { return }
                self.stopVoiceMode(playSound: false)
                // Drop any older task-failure recovery so the notice shows a single, unambiguous Retry.
                self.pendingIssueRecovery = nil
                self.noticeMessage = "Couldn’t start microphone: \(error.localizedDescription)"
                if self.runState != .working {
                    self.runState = .error
                }
                self.log.append(channel: .error, title: "Local voice startup failed", detail: error.localizedDescription)
                return
            }
            guard self.isLocalVoiceStartCurrent(generation) else { return }

            if self.runState == .connecting {
                self.runState = .listening
                self.statusHeadline = L10n.t("status.listening", lang: self.preferences.appLanguage)
            }
            let vpioLabel = self.audioEngine.isVoiceProcessingActive ? " · Apple Voice Isolation ON" : ""
            self.log.append(
                channel: .system,
                title: "Local Qwen3-ASR voice listening",
                detail: "Endpoint: \(asrSettings.baseURL) (\(asrSettings.model)) → \(activeModelName)\(vpioLabel)"
            )

            // Proactively verify / auto-start local Qwen3-ASR server so transcription never fails silently after speaking.
            let quickHealth = await self.localASRClient.checkHealth(baseURL: asrSettings.baseURL)
            guard !quickHealth.isReachable else { return }
            guard self.isLocalVoiceStartCurrent(generation) else { return }

            if asrSettings.autoStartLocalServer {
                if self.runState != .working {
                    self.statusHeadline = "Starting Qwen3-ASR…"
                }
                let warmed = await self.localASRClient.ensureServerReady(settings: asrSettings)
                guard self.isLocalVoiceStartCurrent(generation) else { return }
                if warmed.isReachable {
                    if self.runState != .working && !self.isTranscribingLocalVoice {
                        self.statusHeadline = L10n.t("status.listening", lang: self.preferences.appLanguage)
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

    /// Evaluates whether an in-flight local ASR transcription is still authorized to submit a prompt.
    nonisolated public static func shouldCommitLocalVoiceTranscript(
        isVoiceActive: Bool,
        isLocalVoiceMode: Bool,
        currentVoiceGeneration: UInt64,
        capturedVoiceGeneration: UInt64,
        isManualFlush: Bool,
        teardownStillValid: Bool
    ) -> Bool {
        LocalVoiceCommitPolicy.shouldCommitTranscript(
            isVoiceActive: isVoiceActive,
            isLocalVoiceMode: isLocalVoiceMode,
            currentVoiceGeneration: currentVoiceGeneration,
            capturedVoiceGeneration: capturedVoiceGeneration,
            isManualFlush: isManualFlush,
            teardownStillValid: teardownStillValid
        )
    }

    /// Applies speaker-echo rejection and optional wake-word gating before submitting a local voice transcript.
    func commitFilteredLocalVoiceTranscript(_ rawTranscript: String, priorHeadline: String) {
        let trimmed = rawTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        func restoreIdleHeadline() {
            if isVoiceActive && runState != .working {
                statusHeadline = L10n.t("status.listening", lang: preferences.appLanguage)
            } else if runState == .working {
                statusHeadline = priorHeadline
            }
            // No new command was accepted (noise/echo/filler) -> flush any deferred reply once user is silent
            localSpeaker.flushDeferredIfUserSilent()
        }
        guard !trimmed.isEmpty else {
            restoreIdleHeadline()
            return
        }

        let secondsSinceTTS = localSpeaker.isSpeaking
            ? 0
            : Date().timeIntervalSince(localSpeaker.lastSpokeAt)
        if LocalVoiceCommitPolicy.isLikelySelfEcho(
            transcript: trimmed,
            lastAssistantSpokenText: localSpeaker.lastSpokenText,
            secondsSinceAssistantSpoke: secondsSinceTTS
        ) {
            log.append(
                channel: .system,
                title: "Ignored speaker echo",
                detail: "Filtered recent TTS playback: “\(trimmed)”"
            )
            restoreIdleHeadline()
            return
        }

        let expectingConfirmation = pendingGuardianAssessment != nil
            || Date().timeIntervalSince(lastAssistantAskedQuestionAt) < 20
        if LocalVoiceCommitPolicy.isMeaninglessVoiceFiller(trimmed, expectingConfirmation: expectingConfirmation) {
            log.append(
                channel: .system,
                title: "Ignored short voice filler / silence hallucination",
                detail: "Filtered non-command utterance: “\(trimmed)”"
            )
            restoreIdleHeadline()
            return
        }

        let wakeWord = preferences.localVoiceASR.wakeWord
        guard let filtered = LocalVoiceCommitPolicy.applyWakeWordFilter(
            transcript: trimmed,
            wakeWord: wakeWord,
            isWorking: runState == .working
        ) else {
            log.append(
                channel: .system,
                title: "Ignored background voice (wake word required)",
                detail: "Heard “\(trimmed)” without wake word “\(wakeWord)”"
            )
            restoreIdleHeadline()
            return
        }

        log.append(channel: .user, title: "🎙️ \(filtered)")
        submitPrompt(filtered, source: .voice)
    }

    func resumeVoiceToolsAfterUserTurn() {
        guard voiceToolsSuspended else { return }
        voiceToolsSuspended = false
        desktopInput.resetCancellation()
        if runState == .paused {
            runState = .listening
        }
    }
}
