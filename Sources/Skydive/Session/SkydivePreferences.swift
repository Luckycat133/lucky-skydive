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

    /// Dock presence (`.regular` activation policy) showing the live 7-petal Blossom icon.
    /// Defaults to `true` so the 7-petal Dock icon appears out of the box.
    public var showInDock: Bool {
        didSet { defaults.set(showInDock, forKey: "skydive.showInDock") }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        var loadedProfiles: [EngineProfile] = Self.loadCodable(from: defaults, key: "skydive.profiles")
            ?? EngineProfile.defaultProfiles()
        var migratedHydrogenID: UUID?
        if !loadedProfiles.contains(where: { $0.model == "gemini-4-hydrogen" }) {
            let hydrogen = EngineProfile(
                name: "Gemini Web API (Hydrogen)",
                provider: .openAICompatible,
                baseURL: "http://127.0.0.1:18090/v1",
                model: "gemini-4-hydrogen"
            )
            loadedProfiles.insert(hydrogen, at: 0)
            migratedHydrogenID = hydrogen.id
        }
        if !loadedProfiles.contains(where: { $0.baseURL.contains("openrouter.ai") }) {
            let openRouterFree = EngineProfile(
                name: "OpenRouter Free Vision (Nemotron VL)",
                provider: .openAICompatible,
                baseURL: "https://openrouter.ai/api/v1",
                model: "nvidia/nemotron-3.5-super-vl:free"
            )
            loadedProfiles.insert(openRouterFree, at: min(1, loadedProfiles.count))
            if let data = try? JSONEncoder().encode(loadedProfiles) {
                defaults.set(data, forKey: "skydive.profiles")
            }
        }
        self.profiles = loadedProfiles

        if let migratedHydrogenID {
            self.selectedProfileID = migratedHydrogenID
            if let data = try? JSONEncoder().encode(loadedProfiles) {
                defaults.set(data, forKey: "skydive.profiles")
            }
            defaults.set(migratedHydrogenID.uuidString, forKey: "skydive.selectedProfileID")
        } else if let rawID = defaults.string(forKey: "skydive.selectedProfileID"),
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

    public func apiKey(for profileID: UUID) -> String {
        KeychainCredentialStore.loadAPIKey(for: profileID) ?? ""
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
