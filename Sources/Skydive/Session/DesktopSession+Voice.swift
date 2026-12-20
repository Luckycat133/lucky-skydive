import AccessibilitySupport
import AVFoundation
import DesktopCapture
import DesktopControl
import Foundation
import os
import SkyPermissions
import SkydiveSupport
import SkydiveTransceiver

private let voiceAudioLogger = Logger(subsystem: "com.skydive.clone", category: "VoiceAudio")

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
        permissions.refresh()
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
        localVoiceGeneration &+= 1
        audioEngine.stopAsync()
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
                  self.isVoiceActive,
                  !self.isLocalVoiceMode else { return }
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

                guard self.teardownGuard.shouldExecuteTeardown(forCapturedGeneration: startGeneration),
                      self.isVoiceActive,
                      !self.isLocalVoiceMode else { return }
                try await self.audioEngine.startAsync(
                    targetSampleRate: profile.provider.audioSampleRate,
                    enableVoiceProcessing: self.preferences.localVoiceASR.enableVoiceProcessing
                )
                switch VoiceStartLifecyclePolicy.completionDisposition(
                    isGenerationCurrent: self.teardownGuard.shouldExecuteTeardown(forCapturedGeneration: startGeneration),
                    isVoiceActive: self.isVoiceActive,
                    matchesExpectedMode: !self.isLocalVoiceMode
                ) {
                case .proceed:
                    break
                case .stopAudioAndIgnore:
                    self.audioEngine.stopAsync()
                    return
                case .ignoreWithoutStoppingAudio:
                    return
                }
                try await transceiver.connect(systemPrompt: systemPrompt, pictureSize: frame.primaryViewportSize) { [weak self] event in
                    Task { @MainActor in
                        self?.handleRealtimeEvent(event)
                    }
                }
            } catch is CancellationError {
                if VoiceStartLifecyclePolicy.cancellationDisposition(
                    isGenerationCurrent: self.teardownGuard.shouldExecuteTeardown(forCapturedGeneration: startGeneration),
                    isVoiceActive: self.isVoiceActive,
                    matchesExpectedMode: !self.isLocalVoiceMode
                ) == .resetCurrentVoiceSession {
                    self.stopVoiceMode(playSound: false)
                }
                return
            } catch {
                guard self.teardownGuard.shouldExecuteTeardown(forCapturedGeneration: startGeneration),
                      !self.isLocalVoiceMode else { return }
                self.stopVoiceMode(playSound: false)
                self.permissions.refresh()
                let detail = Self.detailedAudioErrorDescription(error)
                let hwSummary = DesktopAudioEngine.audioInputDiagnosticsSummary()
                voiceAudioLogger.error("Realtime voice startup failed: \(detail, privacy: .public) | \(hwSummary, privacy: .public)")
                if let skydiveError = error as? SkydiveError, case .permissionDenied(let msg) = skydiveError {
                    self.noticeMessage = msg
                } else if let skydiveError = error as? SkydiveError,
                          case .apple(let msg, _) = skydiveError,
                          msg.localizedCaseInsensitiveContains("no active microphone") {
                    self.noticeMessage = msg
                } else {
                    self.noticeMessage = "Couldn’t start voice: \(detail)"
                }
                self.runState = .error
                self.log.append(channel: .error, title: "Voice startup failed", detail: "\(detail) (\(hwSummary))")
            }
        }
    }

    func startLocalQwenVoiceMode() {
        localVoiceGeneration &+= 1
        let generation = localVoiceGeneration
        audioEngine.stopAsync()
        let wasWorking = (runState == .working)
        utteranceAccumulator.reset()
        utteranceAccumulator.updateSilenceCommitMs(preferences.localVoiceASR.silenceCommitMs)
        isVoiceActive = true
        isLocalVoiceMode = true
        isTranscribingLocalVoice = false
        if !wasWorking {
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
            guard self.localVoiceGeneration == generation, self.isVoiceActive, self.isLocalVoiceMode else { return }
            do {
                try await self.audioEngine.startAsync(
                    targetSampleRate: 16_000,
                    enablePlayback: false,
                    enableVoiceProcessing: asrSettings.enableVoiceProcessing
                )
                switch VoiceStartLifecyclePolicy.completionDisposition(
                    isGenerationCurrent: self.localVoiceGeneration == generation,
                    isVoiceActive: self.isVoiceActive,
                    matchesExpectedMode: self.isLocalVoiceMode
                ) {
                case .proceed:
                    break
                case .stopAudioAndIgnore:
                    self.audioEngine.stopAsync()
                    return
                case .ignoreWithoutStoppingAudio:
                    return
                }
                if self.runState != .working {
                    self.runState = .listening
                    self.statusHeadline = L10n.t("status.listening", lang: self.preferences.appLanguage)
                }
                self.sounds.play(.voiceStart)
                let vpioLabel = self.audioEngine.isVoiceProcessingActive ? " · Apple Voice Isolation ON" : ""
                self.log.append(
                    channel: .system,
                    title: "Local Qwen3-ASR voice listening",
                    detail: "Endpoint: \(asrSettings.baseURL) (\(asrSettings.model)) → \(activeModelName)\(vpioLabel)"
                )
            } catch is CancellationError {
                if VoiceStartLifecyclePolicy.cancellationDisposition(
                    isGenerationCurrent: self.localVoiceGeneration == generation,
                    isVoiceActive: self.isVoiceActive,
                    matchesExpectedMode: self.isLocalVoiceMode
                ) == .resetCurrentVoiceSession {
                    self.stopVoiceMode(playSound: false)
                }
                return
            } catch {
                guard self.localVoiceGeneration == generation, self.isLocalVoiceMode else { return }
                self.stopVoiceMode(playSound: false)
                self.permissions.refresh()
                let detail = Self.detailedAudioErrorDescription(error)
                let hwSummary = DesktopAudioEngine.audioInputDiagnosticsSummary()
                voiceAudioLogger.error("Local voice startup failed: \(detail, privacy: .public) | \(hwSummary, privacy: .public)")
                if let skydiveError = error as? SkydiveError, case .permissionDenied(let msg) = skydiveError {
                    self.noticeMessage = msg
                } else if let skydiveError = error as? SkydiveError,
                          case .apple(let msg, _) = skydiveError,
                          msg.localizedCaseInsensitiveContains("no active microphone") {
                    self.noticeMessage = msg
                } else {
                    self.noticeMessage = "Couldn’t start microphone: \(detail)"
                }
                if !wasWorking {
                    self.runState = .error
                }
                self.log.append(channel: .error, title: "Local voice startup failed", detail: "\(detail) (\(hwSummary))")
                return
            }

            // Proactively verify / auto-start local Qwen3-ASR server so transcription never fails silently after speaking.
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

    func handleLocalVoiceUtterance(
        _ pcm16Data: Data,
        sampleRate: Int,
        capturedVoiceGeneration: UInt64? = nil,
        manualFlushTeardownGeneration: UInt64? = nil
    ) async {
        guard !pcm16Data.isEmpty else { return }
        let capturedGen = capturedVoiceGeneration ?? localVoiceGeneration
        let activeTranscriptionGen = localVoiceGeneration
        let isManualFlush = manualFlushTeardownGeneration != nil
        let priorHeadline = statusHeadline
        isTranscribingLocalVoice = true
        if runState != .working {
            statusHeadline = L10n.t("status.transcribing", lang: preferences.appLanguage)
        }
        // Speculative parallel screen-capture warmup: start capture while Qwen3-ASR transcribes (~200ms)
        // so the live screenshot is already hot in memory the millisecond ASR returns.
        if screenCapture.currentLatestFrame == nil {
            let warmupCfg = preferences.captureSettings
            Task { @MainActor [weak self] in
                guard let self, self.screenCapture.currentLatestFrame == nil else { return }
                try? await self.screenCapture.start(settings: warmupCfg)
            }
        }
        defer {
            if localVoiceGeneration == activeTranscriptionGen {
                isTranscribingLocalVoice = false
            }
        }

        do {
            let learnedHotwords = await adaptiveMemory.topHotwords(limit: 18)
            let asrContextPrompt = LocalVoiceCommitPolicy.buildASRContextPrompt(
                runningAppsSummary: MacAppFocusController.runningGUIAppsPromptSummary(),
                activeWindowTitle: FocusTracker.captureCurrentFocus()?.windowTitle,
                activeModelName: preferences.activeProfile.model,
                learnedHotwords: learnedHotwords
            )
            let rawTranscript = try await localASRClient.transcribe(
                pcm16Data: pcm16Data,
                sampleRate: sampleRate,
                settings: preferences.localVoiceASR,
                contextPrompt: asrContextPrompt,
                apiKey: preferences.sttAPIKey()
            )
            let transcript = await adaptiveMemory.applyASRCorrections(to: rawTranscript)
            let teardownValid = manualFlushTeardownGeneration.map {
                teardownGuard.shouldExecuteTeardown(forCapturedGeneration: $0)
            } ?? true
            guard Self.shouldCommitLocalVoiceTranscript(
                isVoiceActive: isVoiceActive,
                isLocalVoiceMode: isLocalVoiceMode,
                currentVoiceGeneration: localVoiceGeneration,
                capturedVoiceGeneration: capturedGen,
                isManualFlush: isManualFlush,
                teardownStillValid: teardownValid
            ) else {
                return
            }
            if localVoiceGeneration == activeTranscriptionGen {
                isTranscribingLocalVoice = false
            }
            commitFilteredLocalVoiceTranscript(transcript, priorHeadline: priorHeadline)
        } catch {
            let teardownValid = manualFlushTeardownGeneration.map {
                teardownGuard.shouldExecuteTeardown(forCapturedGeneration: $0)
            } ?? true
            guard Self.shouldCommitLocalVoiceTranscript(
                isVoiceActive: isVoiceActive,
                isLocalVoiceMode: isLocalVoiceMode,
                currentVoiceGeneration: localVoiceGeneration,
                capturedVoiceGeneration: capturedGen,
                isManualFlush: isManualFlush,
                teardownStillValid: teardownValid
            ) else {
                return
            }

            var appleSpeechAuthorized = false
            if preferences.localVoiceASR.allowAppleOfflineFallback {
                if AppleOfflineSpeechRecognizer.authorizationStatus() == .notDetermined {
                    appleSpeechAuthorized = await AppleOfflineSpeechRecognizer.requestAuthorizationIfNeeded()
                    let postAuthTeardownValid = manualFlushTeardownGeneration.map {
                        teardownGuard.shouldExecuteTeardown(forCapturedGeneration: $0)
                    } ?? true
                    guard Self.shouldCommitLocalVoiceTranscript(
                        isVoiceActive: isVoiceActive,
                        isLocalVoiceMode: isLocalVoiceMode,
                        currentVoiceGeneration: localVoiceGeneration,
                        capturedVoiceGeneration: capturedGen,
                        isManualFlush: isManualFlush,
                        teardownStillValid: postAuthTeardownValid
                    ) else {
                        return
                    }
                } else {
                    appleSpeechAuthorized = AppleOfflineSpeechRecognizer.isAuthorized()
                }
            }

            if preferences.localVoiceASR.allowAppleOfflineFallback && appleSpeechAuthorized {
                if runState != .working {
                    statusHeadline = L10n.t("status.transcribing", lang: preferences.appLanguage)
                }
                let wavData = WAVAudioEncoder.encodePCM16Mono(pcm16Data, sampleRate: sampleRate)
                do {
                    let fallbackTranscript = try await appleSpeechRecognizer.transcribe(
                        wavData: wavData,
                        language: preferences.localVoiceASR.language
                    )
                    let postFallbackTeardownValid = manualFlushTeardownGeneration.map {
                        teardownGuard.shouldExecuteTeardown(forCapturedGeneration: $0)
                    } ?? true
                    guard Self.shouldCommitLocalVoiceTranscript(
                        isVoiceActive: isVoiceActive,
                        isLocalVoiceMode: isLocalVoiceMode,
                        currentVoiceGeneration: localVoiceGeneration,
                        capturedVoiceGeneration: capturedGen,
                        isManualFlush: isManualFlush,
                        teardownStillValid: postFallbackTeardownValid
                    ) else {
                        return
                    }
                    log.append(
                        channel: .system,
                        title: "Qwen3-ASR unavailable — fell back to Apple On-Device Speech",
                        detail: "Primary error: \(error.localizedDescription)"
                    )
                    let rawFallback = fallbackTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
                    let trimmed = await adaptiveMemory.applyASRCorrections(to: rawFallback)
                    if localVoiceGeneration == activeTranscriptionGen {
                        isTranscribingLocalVoice = false
                    }
                    commitFilteredLocalVoiceTranscript(trimmed, priorHeadline: priorHeadline)
                    return
                } catch let fallbackError {
                    let catchTeardownValid = manualFlushTeardownGeneration.map {
                        teardownGuard.shouldExecuteTeardown(forCapturedGeneration: $0)
                    } ?? true
                    guard Self.shouldCommitLocalVoiceTranscript(
                        isVoiceActive: isVoiceActive,
                        isLocalVoiceMode: isLocalVoiceMode,
                        currentVoiceGeneration: localVoiceGeneration,
                        capturedVoiceGeneration: capturedGen,
                        isManualFlush: isManualFlush,
                        teardownStillValid: catchTeardownValid
                    ) else {
                        return
                    }
                    if !(fallbackError is CancellationError) {
                        noticeMessage = fallbackError.localizedDescription
                        log.append(
                            channel: .error,
                            title: "Qwen3-ASR & Apple Speech fallback failed",
                            detail: "Qwen3-ASR: \(error.localizedDescription) · Apple Speech: \(fallbackError.localizedDescription)"
                        )
                    }
                    if isVoiceActive && runState != .working {
                        statusHeadline = L10n.t("status.listening", lang: preferences.appLanguage)
                    } else if runState == .working {
                        statusHeadline = priorHeadline
                    }
                    return
                }
            }

            noticeMessage = error.localizedDescription
            log.append(channel: .error, title: "Qwen3-ASR transcription failed", detail: error.localizedDescription)
            if isVoiceActive && runState != .working {
                statusHeadline = L10n.t("status.listening", lang: preferences.appLanguage)
            } else if runState == .working {
                statusHeadline = priorHeadline
            }
        }
    }

    public func stopVoiceMode(playSound: Bool = true, preserveTeardownGeneration: Bool = false) {
        localVoiceGeneration &+= 1
        let isTaskRunning = (runState == .working)
        let teardownGeneration: UInt64? = (isTaskRunning || preserveTeardownGeneration) ? nil : teardownGuard.advance()
        localSpeaker.stop()
        isAssistantSpeaking = false
        audioEngine.meter.setAssistantSpeaking(false)
        isVoiceActive = false
        isLocalVoiceMode = false
        isTranscribingLocalVoice = false
        speechLevel = 0
        isUserSpeaking = false
        utteranceAccumulator.reset()
        audioEngine.stopAsync()
        if playSound { sounds.play(.voiceEnd) }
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

    func handleRealtimeEvent(_ event: RealtimeEvent) {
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

    func enqueueVoiceToolCall(_ call: ProposedToolCall) {
        if voiceToolsSuspended {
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

    func drainVoiceToolQueue(workerID: UUID) async {
        defer {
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
        }
    }

    func cancelQueuedVoiceToolCalls(reason message: String) {
        voiceToolsSuspended = true
        let dropped = pendingVoiceToolCalls.map(\.call)
        pendingVoiceToolCalls.removeAll()
        if !dropped.isEmpty {
            log.append(channel: .safety, title: "Cancelled \(dropped.count) queued voice action\(dropped.count == 1 ? "" : "s")")
            sendCancelledVoiceToolOutputs(dropped, message: message)
        }
    }

    func sendCancelledVoiceToolOutputs(_ calls: [ProposedToolCall], message: String) {
        guard !calls.isEmpty, realtimeProvider == .openAIRealtime, let transceiver = realtimeTransceiver else { return }
        Task {
            for call in calls {
                await transceiver.sendToolOutput(callID: call.id, name: call.name, output: message, triggerResponse: false)
            }
        }
    }

    func dropVoiceToolQueue() {
        pendingVoiceToolCalls.removeAll()
        voiceToolWorkerTask?.cancel()
        voiceToolWorkerTask = nil
        voiceToolWorkerID = nil
        isExecutingVoiceTool = false
        refreshAgentActing()
    }

    static func detailedAudioErrorDescription(_ error: Error) -> String {
        if let skydiveError = error as? SkydiveError {
            return skydiveError.localizedDescription
        }
        let nsError = error as NSError
        let base = nsError.localizedDescription
        if base.contains("\(nsError.code)") {
            return base
        }
        return "\(base) [\(nsError.domain) \(nsError.code)]"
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
