import DesktopCapture
import DesktopControl
import Foundation
import Observation
import SkydiveSupport
import SkydiveTransceiver

@MainActor
@Observable
public final class SkydivePreferences {
    private let defaults: UserDefaults

    public var profiles: [EngineProfile] {
        didSet { saveCodable(profiles, key: "skydive.profiles") }
    }

    public var selectedProfileID: UUID {
        didSet { defaults.set(selectedProfileID.uuidString, forKey: "skydive.selectedProfileID") }
    }

    public var launcherShortcut: GlobalShortcut {
        didSet { saveCodable(launcherShortcut, key: "skydive.shortcut") }
    }

    public var stopShortcut: GlobalShortcut {
        didSet { saveCodable(stopShortcut, key: "skydive.stopShortcut") }
    }

    public var opensWithVoice: Bool {
        didSet { defaults.set(opensWithVoice, forKey: "skydive.opensWithVoice") }
    }

    public var safetyStrictness: SafetyStrictness {
        didSet { defaults.set(safetyStrictness.rawValue, forKey: "skydive.safetyStrictness") }
    }

    public var guardianModel: GuardianModelConfig {
        didSet { saveCodable(guardianModel, key: "skydive.guardianModel") }
    }

    public var localVoiceASR: LocalVoiceASRSettings {
        didSet { saveCodable(localVoiceASR, key: "skydive.localVoiceASR") }
    }

    public var captureSettings: ScreenCaptureSettings {
        didSet { saveCodable(captureSettings, key: "skydive.captureSettings") }
    }

    public var inputSettings: DesktopInputSettings {
        didSet { saveCodable(inputSettings, key: "skydive.inputSettings") }
    }

    public var recordingConfig: DesktopRecording.Configuration {
        didSet { saveCodable(recordingConfig, key: "skydive.recordingConfig") }
    }

    public var cursorTreatment: CursorTreatment {
        didSet { defaults.set(cursorTreatment.rawValue, forKey: "skydive.cursorTreatment") }
    }

    public var blossomTiming: BlossomTimingPreset {
        didSet { defaults.set(blossomTiming.rawValue, forKey: "skydive.blossomTiming") }
    }

    public var composerTopOffset: Double {
        didSet { defaults.set(composerTopOffset, forKey: "skydive.composerTopOffset") }
    }

    public var drawingSmoothing: Bool {
        didSet { defaults.set(drawingSmoothing, forKey: "skydive.drawingSmoothing") }
    }

    public var drawingSpeedMultiplier: Double {
        didSet { defaults.set(drawingSpeedMultiplier, forKey: "skydive.drawingSpeedMultiplier") }
    }

    public var includeAccessibilityTree: Bool {
        didSet { defaults.set(includeAccessibilityTree, forKey: "skydive.includeAccessibilityTree") }
    }

    public var hasCompletedOnboarding: Bool {
        didSet { defaults.set(hasCompletedOnboarding, forKey: "skydive.hasCompletedOnboarding") }
    }

    public var showsDeveloperSettings: Bool {
        didSet { defaults.set(showsDeveloperSettings, forKey: "skydive.showsDeveloperSettings") }
    }

    /// Dock presence (`.regular` activation policy) showing the live 6-petal Blossom icon.
    /// Defaults to `true` so the 6-petal Dock icon appears out of the box.
    public var showInDock: Bool {
        didSet { defaults.set(showInDock, forKey: "skydive.showInDock") }
    }

    /// UI display language (`system` follows macOS preferred language; switches live without restart).
    public var appLanguage: AppLanguage {
        didSet { defaults.set(appLanguage.rawValue, forKey: "skydive.appLanguage") }
    }

    /// Enables Freefall-inspired zero-LLM instant local shortcuts (scroll, tabs, tile window, clear input, switch/relaunch app).
    public var enableInstantCommands: Bool {
        didSet { defaults.set(enableInstantCommands, forKey: "skydive.enableInstantCommands") }
    }

    /// Opt-in execution harness mode (default `.standardTools` for maximum compatibility).
    public var harnessMode: ExecutionHarnessMode {
        didSet { defaults.set(harnessMode.rawValue, forKey: "skydive.harnessMode") }
    }

    /// Live runtime model catalog cache keyed by profile ID (not persisted to UserDefaults).
    public var discoveredModelsByProfile: [UUID: [DiscoveredCatalogModel]] = [:]
    public var isRefreshingModels: Bool = false
    public var modelCatalogStatus: String? = nil

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        let loadedProfiles: [EngineProfile]
        if let saved: [EngineProfile] = Self.loadCodable(from: defaults, key: "skydive.profiles"), !saved.isEmpty {
            loadedProfiles = saved
        } else {
            loadedProfiles = EngineProfile.defaultProfiles()
        }
        self.profiles = loadedProfiles

        if let rawID = defaults.string(forKey: "skydive.selectedProfileID"),
           let parsed = UUID(uuidString: rawID),
           loadedProfiles.contains(where: { $0.id == parsed }) {
            self.selectedProfileID = parsed
        } else {
            self.selectedProfileID = loadedProfiles.first?.id ?? UUID()
        }

        self.launcherShortcut = Self.loadCodable(from: defaults, key: "skydive.shortcut") ?? .defaultLauncher
        self.stopShortcut = Self.loadCodable(from: defaults, key: "skydive.stopShortcut") ?? .defaultStop
        self.opensWithVoice = defaults.bool(forKey: "skydive.opensWithVoice")
        self.safetyStrictness = defaults.string(forKey: "skydive.safetyStrictness").flatMap(SafetyStrictness.init(rawValue:)) ?? .balanced
        self.guardianModel = Self.loadCodable(from: defaults, key: "skydive.guardianModel") ?? GuardianModelConfig()
        self.localVoiceASR = Self.loadCodable(from: defaults, key: "skydive.localVoiceASR") ?? LocalVoiceASRSettings()
        self.captureSettings = Self.loadCodable(from: defaults, key: "skydive.captureSettings") ?? ScreenCaptureSettings()
        self.inputSettings = Self.loadCodable(from: defaults, key: "skydive.inputSettings") ?? DesktopInputSettings()
        self.recordingConfig = Self.loadCodable(from: defaults, key: "skydive.recordingConfig") ?? DesktopRecording.Configuration()
        self.cursorTreatment = defaults.string(forKey: "skydive.cursorTreatment").flatMap(CursorTreatment.init(rawValue:)) ?? .skydive
        self.blossomTiming = defaults.string(forKey: "skydive.blossomTiming").flatMap(BlossomTimingPreset.init(rawValue:)) ?? .standard
        self.composerTopOffset = defaults.object(forKey: "skydive.composerTopOffset") as? Double ?? 20.0
        self.drawingSmoothing = defaults.object(forKey: "skydive.drawingSmoothing") as? Bool ?? true
        self.drawingSpeedMultiplier = defaults.object(forKey: "skydive.drawingSpeedMultiplier") as? Double ?? 4.0
        self.includeAccessibilityTree = defaults.object(forKey: "skydive.includeAccessibilityTree") as? Bool ?? true
        self.hasCompletedOnboarding = defaults.bool(forKey: "skydive.hasCompletedOnboarding")
        self.showsDeveloperSettings = defaults.object(forKey: "skydive.showsDeveloperSettings") as? Bool ?? true
        self.showInDock = defaults.object(forKey: "skydive.showInDock") as? Bool ?? true
        self.appLanguage = defaults.string(forKey: "skydive.appLanguage").flatMap(AppLanguage.init(rawValue:)) ?? .system
        self.enableInstantCommands = defaults.object(forKey: "skydive.enableInstantCommands") as? Bool ?? true
        self.harnessMode = defaults.string(forKey: "skydive.harnessMode").flatMap(ExecutionHarnessMode.init(rawValue:)) ?? .standardTools
    }

    public var activeProfile: EngineProfile {
        get {
            profiles.first(where: { $0.id == selectedProfileID }) ?? profiles[0]
        }
        set {
            if let idx = profiles.firstIndex(where: { $0.id == newValue.id }) {
                profiles[idx] = newValue
            }
        }
    }

    public func applyDiscoveredModel(_ catalogModel: DiscoveredCatalogModel, toProfileID profileID: UUID) {
        guard let idx = profiles.firstIndex(where: { $0.id == profileID }) else { return }
        profiles[idx].model = catalogModel.id
        if !catalogModel.effortLevels.isEmpty {
            profiles[idx].supportedEffortLevels = catalogModel.effortLevels
            profiles[idx].reasoningEffort = profiles[idx].reasoningEffort.clamped(to: catalogModel.effortLevels)
        } else {
            profiles[idx].supportedEffortLevels = nil
            profiles[idx].reasoningEffort = profiles[idx].effectiveReasoningEffort
        }
    }

    public func refreshModelsForActiveProfile() async {
        let profile = activeProfile
        let targetID = profile.id
        let baseURL = profile.baseURL
        let isPublicCatalog = baseURL.lowercased().contains("openrouter.ai")
            || VisionTurnClient.isLocalLoopbackEndpoint(baseURL)
        // Never block @MainActor on Keychain UI for public catalogs or background refreshes
        let key: String
        if isPublicCatalog {
            key = ""
        } else {
            key = await Task.detached(priority: .utility) {
                KeychainCredentialStore.loadAPIKey(for: targetID, allowInteraction: false) ?? ""
            }.value
        }
        isRefreshingModels = true
        defer { isRefreshingModels = false }

        do {
            let models = try await ModelCatalogClient.fetchModels(baseURL: baseURL, apiKey: key)
            discoveredModelsByProfile[targetID] = models
            modelCatalogStatus = models.isEmpty
                ? "No chat models returned"
                : "\(models.count) model\(models.count == 1 ? "" : "s") discovered"

            if let idx = profiles.firstIndex(where: { $0.id == targetID }) {
                let currentModel = profiles[idx].model
                if let matched = models.first(where: { $0.id == currentModel })
                    ?? models.first(where: { $0.id.caseInsensitiveCompare(currentModel) == .orderedSame }),
                   !matched.effortLevels.isEmpty {
                    profiles[idx].supportedEffortLevels = matched.effortLevels
                    profiles[idx].reasoningEffort = profiles[idx].reasoningEffort.clamped(to: matched.effortLevels)
                }
            }
        } catch {
            modelCatalogStatus = "Catalog unavailable: \(error.localizedDescription)"
        }
    }

    public func apiKey(for profileID: UUID) -> String {
        if let direct = KeychainCredentialStore.loadAPIKey(for: profileID, allowInteraction: false), !direct.isEmpty {
            return direct
        }
        guard let profile = profiles.first(where: { $0.id == profileID }) else { return "" }
        let host = URLComponents(string: profile.baseURL)?.host?.lowercased() ?? ""
        // Reuse a sibling profile's saved Keychain key for the same provider host (e.g. openrouter.ai)
        if !host.isEmpty && !VisionTurnClient.isLocalLoopbackEndpoint(profile.baseURL) {
            for sibling in profiles where sibling.id != profileID {
                if URLComponents(string: sibling.baseURL)?.host?.lowercased() == host,
                   let shared = KeychainCredentialStore.loadAPIKey(for: sibling.id, allowInteraction: false),
                   !shared.isEmpty {
                    return shared
                }
            }
        }
        // Standard environment variable fallback
        let env = ProcessInfo.processInfo.environment
        if host.contains("openrouter.ai"), let k = env["OPENROUTER_API_KEY"], !k.isEmpty { return k }
        if host.contains("openai.com"), let k = env["OPENAI_API_KEY"], !k.isEmpty { return k }
        if host.contains("anthropic.com"), let k = env["ANTHROPIC_API_KEY"], !k.isEmpty { return k }
        return ""
    }

    public func setAPIKey(_ key: String, for profileID: UUID) {
        try? KeychainCredentialStore.saveAPIKey(key, for: profileID)
    }

    /// Dedicated Keychain credential for the Layer-2 Safety Guardian endpoint.
    /// Never falls back to the main provider's key, so the action model's credential is not
    /// silently shared with a (possibly different) Guardian endpoint.
    public func guardianAPIKey() -> String {
        KeychainCredentialStore.loadAPIKey(for: GuardianModelConfig.keychainCredentialID) ?? ""
    }

    public func setGuardianAPIKey(_ key: String) {
        try? KeychainCredentialStore.saveAPIKey(
            key.trimmingCharacters(in: .whitespacesAndNewlines),
            for: GuardianModelConfig.keychainCredentialID
        )
    }

    /// Optional Keychain credential for a remote OpenAI-compatible Speech-to-Text endpoint.
    public func sttAPIKey() -> String {
        KeychainCredentialStore.loadAPIKey(for: LocalVoiceASRSettings.keychainCredentialID) ?? ""
    }

    public func setSTTAPIKey(_ key: String) {
        try? KeychainCredentialStore.saveAPIKey(
            key.trimmingCharacters(in: .whitespacesAndNewlines),
            for: LocalVoiceASRSettings.keychainCredentialID
        )
    }

    private func saveCodable<T: Encodable>(_ value: T, key: String) {
        if let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: key)
        }
    }

    private static func loadCodable<T: Decodable>(from defaults: UserDefaults, key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}
