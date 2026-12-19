import AppKit
import ApplicationServices
import AVFoundation
import CoreGraphics
import Foundation
import Observation

public enum SkydivePermissionKind: String, CaseIterable, Identifiable, Sendable {
    case screenRecording
    case accessibility
    case microphone

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .screenRecording: return "Screen & System Audio Recording"
        case .accessibility: return "Accessibility"
        case .microphone: return "Microphone"
        }
    }

    public var subtitle: String {
        switch self {
        case .screenRecording:
            return "Allows Skydive to see your displays and stream live frames to the model."
        case .accessibility:
            return "Allows Skydive to move the pointer, click, type, and monitor Escape to stop immediately."
        case .microphone:
            return "Allows conversational voice control so you can speak and interrupt naturally."
        }
    }

    public var symbolName: String {
        switch self {
        case .screenRecording: return "rectangle.dashed.badge.record"
        case .accessibility: return "accessibility"
        case .microphone: return "mic.fill"
        }
    }

    public var settingsURL: URL? {
        switch self {
        case .screenRecording:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        case .accessibility:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        case .microphone:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
        }
    }
}

public struct PermissionSnapshot: Equatable, Sendable {
    public var screenRecording: Bool
    public var accessibility: Bool
    public var microphone: Bool

    public init(screenRecording: Bool = false, accessibility: Bool = false, microphone: Bool = false) {
        self.screenRecording = screenRecording
        self.accessibility = accessibility
        self.microphone = microphone
    }

    public var hasCorePermissions: Bool {
        screenRecording && accessibility
    }

    public var hasAllPermissions: Bool {
        screenRecording && accessibility && microphone
    }

    public func isGranted(_ kind: SkydivePermissionKind) -> Bool {
        switch kind {
        case .screenRecording: return screenRecording
        case .accessibility: return accessibility
        case .microphone: return microphone
        }
    }

    public var nextMissingCorePermission: SkydivePermissionKind? {
        if !screenRecording { return .screenRecording }
        if !accessibility { return .accessibility }
        return nil
    }
}

@MainActor
@Observable
public final class PermissionManager {
    public private(set) var snapshot: PermissionSnapshot = PermissionSnapshot()
    public internal(set) var activeGuidePermission: SkydivePermissionKind?
    @ObservationIgnored public let guideCoordinator = SystemSettingsAccessCoordinator()
    private var pollTask: Task<Void, Never>?

    public var isGuideActive: Bool {
        activeGuidePermission != nil
    }

    public var nextMissingCorePermission: SkydivePermissionKind? {
        snapshot.nextMissingCorePermission
    }

    public init() {
        refresh()
    }

    public func refresh() {
        let screen = CGPreflightScreenCaptureAccess()
        let ax = AXIsProcessTrusted()
        let mic = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        snapshot = PermissionSnapshot(screenRecording: screen, accessibility: ax, microphone: mic)
    }

    public func startPolling(interval: Duration = .seconds(1)) {
        stopPolling()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.refresh()
                try? await Task.sleep(for: interval)
            }
        }
    }

    public func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    public func request(_ kind: SkydivePermissionKind) {
        switch kind {
        case .screenRecording:
            // Lead cleanly with System Settings + Companion Guide instead of popping a colliding
            // CGRequestScreenCaptureAccess() modal on top of System Settings.
            openGuidedApproval(for: .screenRecording)
        case .accessibility:
            // Lead cleanly with System Settings + Companion Guide without a colliding system modal.
            openGuidedApproval(for: .accessibility)
        case .microphone:
            let status = AVCaptureDevice.authorizationStatus(for: .audio)
            if status == .notDetermined {
                AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
                    Task { @MainActor in
                        self?.refresh()
                    }
                }
            } else if status != .authorized {
                openSystemSettings(for: .microphone)
            }
        }
        refresh()
    }

    public func openGuidedApproval(for kind: SkydivePermissionKind) {
        switch kind {
        case .screenRecording, .accessibility:
            openSystemSettings(for: kind)
            guideCoordinator.beginGuide(for: kind, manager: self)
        case .microphone:
            openSystemSettings(for: .microphone)
        }
    }

    public func dismissGuide(reactivateSkydive: Bool = false) {
        guideCoordinator.dismissGuide(reactivateSkydive: reactivateSkydive)
    }

    internal func prepareSystemPromptIfNeeded(for kind: SkydivePermissionKind) {
        switch kind {
        case .accessibility where !snapshot.accessibility:
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        case .accessibility, .screenRecording, .microphone:
            break
        }
    }

    public func openSystemSettings(for kind: SkydivePermissionKind) {
        guard let url = kind.settingsURL else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.open(url, configuration: config) { _, _ in
            Task { @MainActor in
                if let settingsApp = SystemSettingsApp.runningApplication() {
                    NSApplication.shared.yieldActivation(to: settingsApp)
                    settingsApp.activate()
                }
            }
        }
        if let settingsApp = SystemSettingsApp.runningApplication() {
            NSApplication.shared.yieldActivation(to: settingsApp)
            settingsApp.activate()
        }
    }
}
