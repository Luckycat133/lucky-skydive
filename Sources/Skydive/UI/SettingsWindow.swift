import AppKit
import DesktopCapture
import Security
import DesktopControl
import SkyPermissions
import SkydiveSupport
import SkydiveTransceiver
import SwiftUI

enum SettingsPage: String, CaseIterable, Identifiable {
    case general
    case localMac
    case recordings
    case providers
    case appearance

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .localMac: return "Local Mac"
        case .recordings: return "Recordings"
        case .providers: return "Providers"
        case .appearance: return "Appearance"
        }
    }

    var icon: String {
        switch self {
        case .general: return "gearshape.fill"
        case .localMac: return "laptopcomputer"
        case .recordings: return "record.circle"
        case .providers: return "cpu.fill"
        case .appearance: return "sparkles"
        }
    }

    var iconTint: Color {
        switch self {
        case .general: return .gray
        case .localMac: return Color(red: 53/255, green: 102/255, blue: 240/255)
        case .recordings: return .red
        case .providers: return .purple
        case .appearance: return .cyan
        }
    }
}

struct SkydiveSettingsView: View {
    @Bindable var session: DesktopSession
    var onOpenOnboarding: () -> Void

    @State private var selectedPage: SettingsPage? = .general
    @State private var showResetMemoryAlert = false

    private var activePage: SettingsPage {
        selectedPage ?? .general
    }

    var body: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            List(selection: Binding<SettingsPage?>(
                get: { activePage },
                set: { newValue in
                    if let newValue {
                        selectedPage = newValue
                    }
                }
            )) {
                ForEach(SettingsPage.allCases) { page in
                    HStack(spacing: 10) {
                        Image(systemName: page.icon)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 24, height: 24)
                            .background(page.iconTint.gradient, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        Text(page.title)
                            .font(.system(size: 13, weight: .medium))
                    }
                    .padding(.vertical, 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .accessibilityLabel(page.title)
                    .tag(page)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 185, ideal: 205, max: 230)
        } detail: {
            Group {
                switch activePage {
                case .general:
                    GeneralSettingsTab(session: session, onOpenOnboarding: onOpenOnboarding, showResetMemoryAlert: $showResetMemoryAlert)
                case .localMac:
                    LocalMacSettingsTab(session: session)
                case .recordings:
                    RecordingsSettingsTab(session: session)
                case .providers:
                    ProvidersSettingsTab(session: session)
                case .appearance:
                    AppearanceSettingsTab(session: session)
                }
            }
            .navigationTitle(activePage.title)
        }
        .frame(minWidth: 740, minHeight: 540)
        .alert("Reset Skydive's Memory?", isPresented: $showResetMemoryAlert) {
            Button("Cancel", role: .cancel) {}
            Button("Reset", role: .destructive) {
                Task { await session.resetMemory() }
            }
        } message: {
            Text("This permanently deletes shared notes, completed tasks, and session history on this Mac. Unfinished tasks are kept.")
        }
    }
}

// MARK: - General

private struct GeneralSettingsTab: View {
    @Bindable var session: DesktopSession
    var onOpenOnboarding: () -> Void
    @Binding var showResetMemoryAlert: Bool
    @State private var editingGuardianKey: String = ""
    @State private var guardianKeySavedBadge = false

    private var guardianEndpointIsLocal: Bool {
        let url = session.preferences.guardianModel.baseURL
        return url.contains("127.0.0.1") || url.contains("localhost")
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Show / Hide Composer") {
                    ShortcutCaptureButton(
                        shortcut: Binding(
                            get: { session.preferences.launcherShortcut },
                            set: { newVal in
                                session.preferences.launcherShortcut = newVal
                                session.agentLink.register(launcher: newVal, stop: session.preferences.stopShortcut)
                            }
                        )
                    )
                }

                LabeledContent("Emergency Stop") {
                    ShortcutCaptureButton(
                        shortcut: Binding(
                            get: { session.preferences.stopShortcut },
                            set: { newVal in
                                session.preferences.stopShortcut = newVal
                                session.agentLink.register(launcher: session.preferences.launcherShortcut, stop: newVal)
                            }
                        )
                    )
                }

                Toggle("Start in Voice Mode when summoned by shortcut", isOn: $session.preferences.opensWithVoice)
            } header: {
                Label("Shortcuts & Activation", systemImage: "command")
            } footer: {
                Text("Double-pressing Escape also stops Skydive immediately and releases all held keys or mouse buttons.")
            }

            Section {
                Picker("Safety confirmation policy", selection: $session.preferences.safetyStrictness) {
                    ForEach(SafetyStrictness.allCases) { level in
                        Text(level.displayName).tag(level)
                    }
                }

                Toggle("Semantic AI Decision Model (Layer 2 Guardian)", isOn: $session.preferences.guardianModel.enabled)
                    .disabled(session.preferences.safetyStrictness == .off)

                if session.preferences.guardianModel.enabled && session.preferences.safetyStrictness != .off {
                    Picker("Layer 2 review trigger", selection: $session.preferences.guardianModel.reviewPolicy) {
                        ForEach(GuardianReviewPolicy.allCases) { policy in
                            Text(policy.displayName).tag(policy)
                        }
                    }
                    TextField("Guardian Endpoint", text: $session.preferences.guardianModel.baseURL)
                        .font(.system(.body, design: .monospaced))
                    TextField("Guardian Model", text: $session.preferences.guardianModel.model)
                        .font(.system(.body, design: .monospaced))
                    Toggle("Include screen frame for visual prompt-injection inspection", isOn: $session.preferences.guardianModel.inspectVisionFrame)
                    Toggle("Fail closed (require approval if Guardian is unreachable)", isOn: $session.preferences.guardianModel.failClosed)

                    if guardianEndpointIsLocal {
                        Label("Local Guardian endpoint · No key required", systemImage: "checkmark.seal.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                    } else {
                        HStack(spacing: 8) {
                            SecureField("Guardian API Key (Keychain)", text: $editingGuardianKey)
                                .frame(minWidth: 210)
                            Button("Save") {
                                session.preferences.setGuardianAPIKey(editingGuardianKey)
                                guardianKeySavedBadge = true
                                Task {
                                    try? await Task.sleep(for: .seconds(1.5))
                                    guardianKeySavedBadge = false
                                }
                            }
                            if guardianKeySavedBadge {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                            }
                        }
                        .onAppear {
                            editingGuardianKey = session.preferences.guardianAPIKey()
                        }
                    }
                }
            } header: {
                Label("Safety Guardian", systemImage: "shield.lefthalf.filled")
            } footer: {
                Text("Layer 1 enforces 0ms deterministic rules; Layer 2 audits mutating actions with a fast decision model (default: local gemini-4-auto) for prompt injection and irreversible actions. Moving your mouse or typing always pauses Skydive immediately.")
            }

            Section {
                HStack {
                    Button("Open Setup & Permissions Guide", action: onOpenOnboarding)
                    Spacer()
                    Button("Reset Skydive's Memory…", role: .destructive) {
                        showResetMemoryAlert = true
                    }
                }
            } header: {
                Label("Setup & Memory", systemImage: "arrow.counterclockwise")
            }

            RuntimeDiagnosticsSection(session: session)
        }
        .formStyle(.grouped)
    }
}

// MARK: - Diagnostics & Runtime Info

/// Snapshot of how the running binary is identified and signed. macOS TCC grants (Screen Recording,
/// Accessibility) only survive rebuilds when the bundle is signed with the persistent local certificate.
