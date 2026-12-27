import AppKit
import SkydiveSupport
import SkydiveTransceiver
import SwiftUI
import UniformTypeIdentifiers

extension GlassComposerView {
    func presentFileAttachmentPicker() {
        let panel = NSOpenPanel()
        panel.title = "Attach Files to Skydive"
        panel.prompt = "Attach"
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.level = .floating
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            session.attachFiles(panel.urls)
        }
    }

    func handleComposerDrop(_ providers: [NSItemProvider]) -> Bool {
        var accepted = false
        let imageTypes: [UTType] = [.png, .jpeg, .tiff, .image]

        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                accepted = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    let resolvedURL: URL?
                    if let url = item as? URL {
                        resolvedURL = url
                    } else if let data = item as? Data {
                        resolvedURL = URL(dataRepresentation: data, relativeTo: nil)
                    } else if let str = item as? String {
                        resolvedURL = URL(string: str)
                    } else {
                        resolvedURL = nil
                    }
                    guard let resolvedURL else { return }
                    Task { @MainActor in
                        session.attachFiles([resolvedURL])
                    }
                }
            } else if let matchedType = imageTypes.first(where: { provider.hasItemConformingToTypeIdentifier($0.identifier) }) {
                accepted = true
                let suggestedName = provider.suggestedName
                provider.loadDataRepresentation(forTypeIdentifier: matchedType.identifier) { data, _ in
                    guard let data, !data.isEmpty else { return }
                    Task { @MainActor in
                        _ = session.attachImageData(data, name: suggestedName)
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.utf8PlainText.identifier) {
                accepted = true
                let suggestedName = provider.suggestedName
                provider.loadDataRepresentation(forTypeIdentifier: UTType.utf8PlainText.identifier) { data, _ in
                    guard let data, let text = String(data: data, encoding: .utf8) else { return }
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    Task { @MainActor in
                        if let url = URL(string: trimmed), url.isFileURL {
                            session.attachFiles([url])
                        } else if trimmed.contains("\n") || trimmed.count > 160 {
                            _ = session.attachTextSnippet(trimmed, name: suggestedName)
                        } else if session.draftText.isEmpty {
                            session.draftText = trimmed
                        } else {
                            session.draftText += " " + trimmed
                        }
                    }
                }
            }
        }
        return accepted
    }

    private var quickModelChoices: [DiscoveredCatalogModel] {
        let active = session.preferences.activeProfile
        let fallbackActive = DiscoveredCatalogModel(
            id: active.model,
            displayName: active.model,
            effortLevels: active.availableEffortLevels
        )
        guard let discovered = session.preferences.discoveredModelsByProfile[active.id], !discovered.isEmpty else {
            return [fallbackActive]
        }
        let isOpenRouterFree = active.baseURL.lowercased().contains("openrouter.ai")
            && (active.model.hasSuffix(":free") || active.model == "openrouter/free")
        let filtered: [DiscoveredCatalogModel]
        if isOpenRouterFree {
            let freeOnly = discovered.filter { $0.id.hasSuffix(":free") || $0.id == "openrouter/free" }
            filtered = freeOnly.isEmpty ? discovered : freeOnly
        } else {
            filtered = discovered
        }
        // Keep the floating Composer menu crisp and fast (max 12 items, active model always included).
        var limited = Array(filtered.prefix(12))
        if !limited.contains(where: { $0.id == active.model }) {
            let activeEntry = filtered.first(where: { $0.id == active.model }) ?? fallbackActive
            limited.insert(activeEntry, at: 0)
            if limited.count > 12 { limited.removeLast() }
        }
        return limited
    }

    var reasoningGaugeMenu: some View {
        let active = session.preferences.activeProfile
        let iconImage = ReasoningGaugeIcon.menuImage(for: currentReasoningEffort)
        let availableEfforts = active.availableEffortLevels
        let models = quickModelChoices
        return Menu {
            if availableEfforts.count > 1 || availableEfforts != [.none] {
                Section("Reasoning Effort") {
                    ForEach(availableEfforts) { effort in
                        Button {
                            setReasoningEffort(effort)
                        } label: {
                            if effort == currentReasoningEffort {
                                Label(effort.displayName, systemImage: "checkmark")
                            } else {
                                Text(effort.displayName)
                            }
                        }
                    }
                }
                Divider()
            }

            Section("Provider Profile") {
                ForEach(session.preferences.profiles) { profile in
                    let label = profile.name.hasSuffix(profile.model)
                        ? profile.name
                        : "\(profile.name) (\(profile.model))"
                    Button {
                        if session.preferences.selectedProfileID != profile.id {
                            session.preferences.selectedProfileID = profile.id
                            session.log.resetConnectionHealth()
                            if session.runState == .error {
                                session.runState = .idle
                                session.statusHeadline = "Ready"
                                session.noticeMessage = nil
                            }
                        }
                        Task { await session.preferences.refreshModelsForActiveProfile() }
                    } label: {
                        if profile.id == active.id {
                            Label(label, systemImage: "checkmark")
                        } else {
                            Text(label)
                        }
                    }
                }
            }

            Divider()

            Section("Model (\(active.name))") {
                ForEach(models) { item in
                    Button {
                        if item.id != active.model {
                            session.preferences.applyDiscoveredModel(item, toProfileID: active.id)
                            session.log.resetConnectionHealth()
                            if session.runState == .error {
                                session.runState = .idle
                                session.statusHeadline = "Ready"
                                session.noticeMessage = nil
                            }
                        }
                    } label: {
                        if item.id == active.model {
                            Label(item.displayName, systemImage: "checkmark")
                        } else {
                            Text(item.displayName)
                        }
                    }
                }
                Button {
                    Task { await session.preferences.refreshModelsForActiveProfile() }
                } label: {
                    Label("Refresh Models…", systemImage: "arrow.clockwise")
                }
            }
        } label: {
            Image(nsImage: iconImage)
                .frame(width: 24, height: 24)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("\(active.name) · \(active.model) · Effort: \(currentReasoningEffort.displayName)")
        .accessibilityLabel("Reasoning Effort: \(currentReasoningEffort.displayName)")
    }

    // MARK: - Context Menu (keeps main capsule 100% uncluttered)

    @ViewBuilder
    var composerContextMenu: some View {
        Menu("Model: \(session.preferences.activeProfile.name)") {
            ForEach(session.preferences.profiles) { profile in
                Button {
                    session.preferences.selectedProfileID = profile.id
                } label: {
                    if profile.id == session.preferences.selectedProfileID {
                        Label(profile.name, systemImage: "checkmark")
                    } else {
                        Text(profile.name)
                    }
                }
            }
        }

        Menu("Reasoning: \(currentReasoningEffort.displayName)") {
            ForEach(session.preferences.activeProfile.availableEffortLevels) { effort in
                Button {
                    setReasoningEffort(effort)
                } label: {
                    if effort == currentReasoningEffort {
                        Label(effort.displayName, systemImage: "checkmark")
                    } else {
                        Text(effort.displayName)
                    }
                }
            }
        }

        Menu("Safety: \(session.preferences.safetyStrictness.rawValue.capitalized)") {
            ForEach(SafetyStrictness.allCases) { level in
                Button {
                    session.preferences.safetyStrictness = level
                } label: {
                    if level == session.preferences.safetyStrictness {
                        Label(level.displayName, systemImage: "checkmark")
                    } else {
                        Text(level.displayName)
                    }
                }
            }
        }

        Divider()

        Button("Attach File…") {
            presentFileAttachmentPicker()
        }
        Button("Paste Image") {
            if !session.pasteAttachmentFromClipboard() {
                session.noticeMessage = "No image or file found on the clipboard."
            }
        }
        if !session.pendingAttachments.isEmpty {
            Button("Clear Attachments (\(session.pendingAttachments.count))") {
                session.clearAttachments()
            }
        }

        Divider()

        if session.isVoiceActive {
            Button(session.isMicrophoneMuted ? "Unmute Microphone" : "Mute Microphone") {
                session.toggleMicrophoneMute()
            }
        }
        if session.runState == .working && canSubmit {
            Button("Queue Draft as Next Task") {
                session.queuePromptForNextTask()
            }
        }
        Button("New Conversation") {
            session.startNewConversation()
        }
        Button(session.showsUsagePlatter ? "Hide Session Usage Pill" : "Show Session Usage Pill") {
            session.showsUsagePlatter.toggle()
        }
        Button("Collapse to Blossom") { session.glassForm = .collapsed }
        if session.annotationCount > 0 {
            Button("Clear Screen Annotations") { session.clearAnnotations() }
        }

        Divider()

        Button("Memory & Notes…", action: onOpenNotes)
        Button("Session Inspector…", action: onOpenInspector)
        Button("Settings…", action: onOpenSettings)
    }
}
