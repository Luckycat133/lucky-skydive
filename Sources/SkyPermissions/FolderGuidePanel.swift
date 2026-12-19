import AppKit
import Foundation
import SwiftUI

// MARK: - Protected Folder Scopes & Guided Instruction Model

public enum ProtectedFolderScope: String, CaseIterable, Identifiable, Equatable, Sendable {
    case desktop
    case documents
    case downloads
    case library
    case fullDisk

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .desktop: return "Desktop"
        case .documents: return "Documents"
        case .downloads: return "Downloads"
        case .library: return "Library"
        case .fullDisk: return "Full Disk Access"
        }
    }

    public var symbolName: String {
        switch self {
        case .desktop: return "menubar.dock.rectangle"
        case .documents: return "doc.text.fill"
        case .downloads: return "arrow.down.circle.fill"
        case .library: return "building.columns.fill"
        case .fullDisk: return "externaldrive.fill.badge.checkmark"
        }
    }

    public var requiresFullDiskAccess: Bool {
        switch self {
        case .desktop, .documents, .downloads:
            return false
        case .library, .fullDisk:
            return true
        }
    }

    public var defaultDirectoryURL: URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        switch self {
        case .desktop: return home.appendingPathComponent("Desktop", isDirectory: true)
        case .documents: return home.appendingPathComponent("Documents", isDirectory: true)
        case .downloads: return home.appendingPathComponent("Downloads", isDirectory: true)
        case .library: return home.appendingPathComponent("Library", isDirectory: true)
        case .fullDisk: return home
        }
    }

    public var privacyURL: URL? {
        requiresFullDiskAccess
            ? FolderGuideInstruction.fullDiskAccessURL
            : FolderGuideInstruction.filesAndFoldersURL
    }
}

public struct FolderGuideInstruction: Equatable, Sendable {
    public static let fullDiskAccessURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
    )
    public static let filesAndFoldersURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders"
    )

    public var folderName: String
    public var showsRecovery: Bool
    public var privacyURL: URL?
    public var requiresFullDiskAccess: Bool

    public init(
        folderName: String,
        showsRecovery: Bool = false,
        requiresFullDiskAccess: Bool? = nil,
        privacyURL: URL? = nil
    ) {
        let normalizedName = folderName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = normalizedName.isEmpty ? "Documents" : normalizedName
        let inferredFullDisk = requiresFullDiskAccess ?? Self.inferredRequiresFullDiskAccess(for: resolvedName)

        self.folderName = resolvedName
        self.showsRecovery = showsRecovery
        self.requiresFullDiskAccess = inferredFullDisk
        self.privacyURL = privacyURL ?? (inferredFullDisk ? Self.fullDiskAccessURL : Self.filesAndFoldersURL)
    }

    public init(scope: ProtectedFolderScope, showsRecovery: Bool = false) {
        self.init(
            folderName: scope.displayName,
            showsRecovery: showsRecovery,
            requiresFullDiskAccess: scope.requiresFullDiskAccess,
            privacyURL: scope.privacyURL
        )
    }

    public var headlineTitle: String {
        if requiresFullDiskAccess && folderName.localizedCaseInsensitiveCompare("Full Disk Access") == .orderedSame {
            return "Allow Full Disk Access"
        }
        return "Allow Access to \(folderName)"
    }

    public var subtitle: String {
        if requiresFullDiskAccess {
            return "macOS protects \(folderName) behind Full Disk Access. Enable Skydive in System Settings or grant a specific folder directly."
        }
        return "Grant Skydive permission to read and organize files in your \(folderName) folder via Files & Folders or direct folder selection."
    }

    public var settingsPaneTitle: String {
        requiresFullDiskAccess ? "Full Disk Access" : "Files & Folders"
    }

    public var steps: [String] {
        if requiresFullDiskAccess {
            return [
                "Open Privacy & Security → Full Disk Access in System Settings.",
                "Toggle Skydive ON (or drag Skydive.app into the list) and confirm with Touch ID or password.",
                "Or click Grant Folder Access… below to authorize a single directory immediately."
            ]
        }
        return [
            "Click Grant Folder Access… to authorize \(folderName) in one click.",
            "Or open Privacy & Security → Files & Folders in System Settings.",
            "Expand Skydive and switch \(folderName) ON."
        ]
    }

    public var recoveryTitle: String {
        "Still seeing permission errors for \(folderName)?"
    }

    public var recoveryMessage: String {
        "Open Full Disk Access in System Settings, remove any stale Skydive entry with –, then re-enable Skydive so macOS trusts the current app signature."
    }

    public var defaultDirectoryURL: URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let lower = folderName.lowercased()
        switch lower {
        case "desktop":
            return home.appendingPathComponent("Desktop", isDirectory: true)
        case "documents":
            return home.appendingPathComponent("Documents", isDirectory: true)
        case "downloads":
            return home.appendingPathComponent("Downloads", isDirectory: true)
        case "library":
            return home.appendingPathComponent("Library", isDirectory: true)
        default:
            return home
        }
    }

    private static func inferredRequiresFullDiskAccess(for folderName: String) -> Bool {
        let lower = folderName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower == "library"
            || lower == "mail"
            || lower == "messages"
            || lower == "safari"
            || lower.contains("full disk")
            || lower.contains("all files")
    }
}

// MARK: - One-Click NSOpenPanel Folder Access Picker

@MainActor
public enum FolderAccessPicker {
    public static func requestFolderAccess(
        startingAt initialDirectory: URL? = nil,
        prompt: String = "Grant Access",
        message: String? = nil
    ) -> URL? {
        let panel = configuredPanel(startingAt: initialDirectory, prompt: prompt, message: message)
        return panel.runModal() == .OK ? panel.url : nil
    }

    public static func beginFolderAccess(
        startingAt initialDirectory: URL? = nil,
        prompt: String = "Grant Access",
        message: String? = nil
    ) async -> URL? {
        let panel = configuredPanel(startingAt: initialDirectory, prompt: prompt, message: message)
        let response = await panel.begin()
        return response == .OK ? panel.url : nil
    }

    private static func configuredPanel(
        startingAt initialDirectory: URL?,
        prompt: String,
        message: String?
    ) -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.showsHiddenFiles = false
        panel.directoryURL = initialDirectory ?? FileManager.default.homeDirectoryForCurrentUser
        panel.prompt = prompt
        panel.message = message ?? "Choose a folder to grant Skydive direct access."
        return panel
    }
}

// MARK: - Liquid Glass Folder Guide Panel

public struct FolderGuidePanel: View {
    @State private var instruction: FolderGuideInstruction
    @State private var grantedFolderURL: URL?

    public var showsFolderSelector: Bool
    public var onGrantFolder: ((URL) -> Void)?
    public var onOpenPrivacySettings: ((URL) -> Void)?
    public var onDismiss: (() -> Void)?

    private let cobalt = Color(red: 53.0 / 255.0, green: 102.0 / 255.0, blue: 240.0 / 255.0)
    private let selectableScopes: [ProtectedFolderScope] = [.desktop, .documents, .downloads, .library]

    public init(
        instruction: FolderGuideInstruction = FolderGuideInstruction(scope: .documents),
        showsFolderSelector: Bool = true,
        onGrantFolder: ((URL) -> Void)? = nil,
        onOpenPrivacySettings: ((URL) -> Void)? = nil,
        onDismiss: (() -> Void)? = nil
    ) {
        self._instruction = State(initialValue: instruction)
        self.showsFolderSelector = showsFolderSelector
        self.onGrantFolder = onGrantFolder
        self.onOpenPrivacySettings = onOpenPrivacySettings
        self.onDismiss = onDismiss
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 11) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill((grantedFolderURL != nil ? Color.green : cobalt).opacity(0.20))
                        .frame(width: 40, height: 40)
                    Image(systemName: grantedFolderURL != nil ? "folder.badge.checkmark" : "folder.badge.gearshape")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(grantedFolderURL != nil ? Color.green : Color(red: 0.48, green: 0.78, blue: 1.0))
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(instruction.headlineTitle)
                        .font(.system(size: 14, weight: .bold))
                    Text(instruction.subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 4)

                if let onDismiss {
                    Button(action: onDismiss) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10.5, weight: .bold))
                    }
                    .skydiveSecondaryGlassButton()
                    .buttonBorderShape(.circle)
                    .controlSize(.small)
                    .help("Dismiss folder guide")
                }
            }

            if showsFolderSelector {
                HStack(spacing: 6) {
                    ForEach(selectableScopes) { scope in
                        let isSelected = instruction.folderName.localizedCaseInsensitiveCompare(scope.displayName) == .orderedSame
                        scopeButton(for: scope, isSelected: isSelected)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 7) {
                ForEach(Array(instruction.steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .top, spacing: 8) {
                        Text("\(index + 1)")
                            .font(.system(size: 10, weight: .bold, design: .rounded))
                            .foregroundStyle(Color(red: 0.48, green: 0.80, blue: 1.0))
                            .frame(width: 18, height: 18)
                            .background(cobalt.opacity(0.22), in: Circle())
                            .padding(.top, 1)

                        Text(step)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.primary.opacity(0.9))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            if let grantedFolderURL {
                HStack(spacing: 7) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.green)
                    Text("Granted: \(grantedFolderURL.path)")
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.green.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            HStack(spacing: 8) {
                Button {
                    if let selectedURL = FolderAccessPicker.requestFolderAccess(
                        startingAt: instruction.defaultDirectoryURL,
                        prompt: "Grant Access",
                        message: "Select \(instruction.folderName) to grant Skydive access."
                    ) {
                        grantedFolderURL = selectedURL
                        onGrantFolder?(selectedURL)
                    }
                } label: {
                    Label("Grant Folder Access…", systemImage: "folder.badge.plus")
                        .font(.system(size: 12, weight: .semibold))
                }
                .skydiveProminentGlassButton(tint: cobalt)
                .controlSize(.small)

                if let privacyURL = instruction.privacyURL {
                    Button {
                        openSettings(url: privacyURL)
                    } label: {
                        Label("Open \(instruction.settingsPaneTitle)", systemImage: "gearshape")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .skydiveSecondaryGlassButton()
                    .controlSize(.small)
                }
            }

            Divider()
                .opacity(0.4)

            VStack(alignment: .leading, spacing: 6) {
                Button {
                    instruction.showsRecovery.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "wrench.and.screwdriver")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text(instruction.recoveryTitle)
                            .font(.system(size: 11, weight: .semibold))
                        Spacer(minLength: 4)
                        Image(systemName: instruction.showsRecovery ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9.5, weight: .bold))
                    }
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)

                if instruction.showsRecovery {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(instruction.recoveryMessage)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        if let allFilesURL = FolderGuideInstruction.fullDiskAccessURL {
                            Button {
                                openSettings(url: allFilesURL)
                            } label: {
                                Label("Open Full Disk Access", systemImage: "externaldrive.badge.checkmark")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .skydiveSecondaryGlassButton()
                            .controlSize(.mini)
                        }
                    }
                    .padding(9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
        }
        .padding(16)
        .folderGuideLiquidGlassSurface()
    }

    @ViewBuilder
    private func scopeButton(for scope: ProtectedFolderScope, isSelected: Bool) -> some View {
        let label = Label(scope.displayName, systemImage: scope.symbolName)
            .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))

        if isSelected {
            Button {
                instruction = FolderGuideInstruction(scope: scope, showsRecovery: instruction.showsRecovery)
            } label: {
                label
            }
            .skydiveProminentGlassButton(tint: cobalt)
            .buttonBorderShape(.capsule)
            .controlSize(.mini)
        } else {
            Button {
                instruction = FolderGuideInstruction(scope: scope, showsRecovery: instruction.showsRecovery)
            } label: {
                label
            }
            .skydiveSecondaryGlassButton()
            .buttonBorderShape(.capsule)
            .controlSize(.mini)
        }
    }

    private func openSettings(url: URL) {
        if let onOpenPrivacySettings {
            onOpenPrivacySettings(url)
        } else {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.open(url, configuration: config)
        }
    }
}

private extension View {
    @ViewBuilder
    func folderGuideLiquidGlassSurface() -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            self
                .background(
                    Color(nsColor: .windowBackgroundColor).opacity(0.28),
                    in: shape
                )
                .glassEffect(.regular, in: shape)
                .clipShape(shape)
                .overlay(
                    shape
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.9)
                )
        } else {
            self
                .background(
                    Color(nsColor: .windowBackgroundColor).opacity(0.28),
                    in: shape
                )
                .background(.regularMaterial, in: shape)
                .overlay(
                    shape
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.95)
                )
        }
        #else
        self
            .background(
                Color(nsColor: .windowBackgroundColor).opacity(0.28),
                in: shape
            )
            .background(.regularMaterial, in: shape)
            .overlay(
                shape
                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.95)
            )
        #endif
    }
}
