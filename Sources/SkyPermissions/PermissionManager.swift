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
}

@MainActor
@Observable
public final class PermissionManager {
    public private(set) var snapshot: PermissionSnapshot = PermissionSnapshot()
    private var pollTask: Task<Void, Never>?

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
            _ = CGRequestScreenCaptureAccess()
            openSystemSettings(for: .screenRecording)
        case .accessibility:
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
            openSystemSettings(for: .accessibility)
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

    public func openSystemSettings(for kind: SkydivePermissionKind) {
        guard let url = kind.settingsURL else { return }
        NSWorkspace.shared.open(url)
    }
}
