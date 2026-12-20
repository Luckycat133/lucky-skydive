import AppKit
import DesktopCapture
import Security
import DesktopControl
import SkyPermissions
import SkydiveSupport
import SkydiveTransceiver
import SwiftUI

struct RuntimeDiagnostics: Equatable {
    enum SigningKind: Equatable {
        case persistentLocal(String)
        case developerID(String)
        case otherCertificate(String)
        case adHoc
        case unsigned
    }

    var bundleIdentifier: String?
    var bundlePath: String
    var version: String
    var signing: SigningKind

    static let persistentIdentityName = "Skydive Local Signing"

    static var installedAppURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications/Skydive.app", isDirectory: true)
    }

    static func current() -> RuntimeDiagnostics {
        let bundle = Bundle.main
        let short = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        let version = [short, build.map { "(\($0))" }].compactMap { $0 }.joined(separator: " ")
        return RuntimeDiagnostics(
            bundleIdentifier: bundle.bundleIdentifier,
            bundlePath: bundle.bundleURL.path,
            version: version.isEmpty ? "Development build" : version,
            signing: currentSigning()
        )
    }

    private static func currentSigning() -> SigningKind {
        var selfCode: SecCode?
        guard SecCodeCopySelf([], &selfCode) == errSecSuccess, let selfCode else { return .unsigned }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(selfCode, [], &staticCode) == errSecSuccess, let staticCode else { return .unsigned }

        var info: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(staticCode, flags, &info) == errSecSuccess,
              let dict = info as? [String: Any] else {
            return .unsigned
        }

        if let certificates = dict[kSecCodeInfoCertificates as String] as? [SecCertificate],
           let leaf = certificates.first {
            let summary = (SecCertificateCopySubjectSummary(leaf) as String?) ?? "Unknown certificate"
            if summary == persistentIdentityName || summary.contains("Local Signing") {
                return .persistentLocal(summary)
            }
            if summary.hasPrefix("Developer ID Application") { return .developerID(summary) }
            return .otherCertificate(summary)
        }
        // Signed without a certificate chain (linker or `codesign --sign -`), or not signed at all.
        if dict[kSecCodeInfoIdentifier as String] != nil { return .adHoc }
        return .unsigned
    }

    var signingTitle: String {
        switch signing {
        case .persistentLocal(let name): return "Persistent local certificate · \(name)"
        case .developerID(let name): return name
        case .otherCertificate(let name): return "Certificate · \(name)"
        case .adHoc: return "Ad-hoc signature"
        case .unsigned: return "Unsigned"
        }
    }

    var signingIsPersistent: Bool {
        switch signing {
        case .persistentLocal, .developerID: return true
        case .otherCertificate, .adHoc, .unsigned: return false
        }
    }
}

struct RuntimeDiagnosticsSection: View {
    @Bindable var session: DesktopSession
    @State private var diagnostics = RuntimeDiagnostics.current()
    /// `AgentLink` is not observable, so the status is snapshotted on appear / refresh.
    @State private var helperStatus: String = ""
    @State private var installedAppExists = FileManager.default.fileExists(atPath: RuntimeDiagnostics.installedAppURL.path)

    private var bundleIDMatches: Bool {
        diagnostics.bundleIdentifier == SkydiveConstants.bundleIdentifier
    }

    var body: some View {
        Section {
            LabeledContent("Bundle Identifier") {
                HStack(spacing: 6) {
                    Text(diagnostics.bundleIdentifier ?? "None (unbundled `swift run`)")
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                    Image(systemName: bundleIDMatches ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(bundleIDMatches ? .green : .orange)
                        .help(bundleIDMatches ? "Matches the expected Skydive bundle ID" : "Expected \(SkydiveConstants.bundleIdentifier)")
                }
            }

            LabeledContent("Code Signature") {
                Label(
                    diagnostics.signingTitle,
                    systemImage: diagnostics.signingIsPersistent ? "checkmark.seal.fill" : "exclamationmark.triangle.fill"
                )
                .font(.caption)
                .foregroundStyle(diagnostics.signingIsPersistent ? .green : .orange)
                .lineLimit(1)
                .truncationMode(.middle)
            }

            LabeledContent("Version", value: diagnostics.version)

            LabeledContent("Helper LaunchAgent") {
                Text(helperStatus.isEmpty ? session.agentLink.helperRegistrationStatus : helperStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.trailing)
                    .textSelection(.enabled)
            }

            Toggle("Show Skydive in Dock (live 6-petal Blossom icon)", isOn: Binding(
                get: { session.preferences.showInDock },
                set: { val in
                    session.preferences.showInDock = val
                    NSApp.setActivationPolicy(val ? .regular : .accessory)
                }
            ))

            LabeledContent("Running From") {
                Text(diagnostics.bundlePath)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 300, alignment: .trailing)
                    .textSelection(.enabled)
            }

            HStack {
                Button(installedAppExists ? "Reveal ~/Applications/Skydive.app" : "~/Applications/Skydive.app not installed") {
                    NSWorkspace.shared.activateFileViewerSelecting([RuntimeDiagnostics.installedAppURL])
                }
                .disabled(!installedAppExists)
                Spacer()
                Button {
                    diagnostics = RuntimeDiagnostics.current()
                    installedAppExists = FileManager.default.fileExists(atPath: RuntimeDiagnostics.installedAppURL.path)
                    helperStatus = session.agentLink.helperRegistrationStatus
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("Refresh diagnostics")
            }
        } header: {
            Label("Diagnostics & Runtime Info", systemImage: "stethoscope")
                .onAppear { helperStatus = session.agentLink.helperRegistrationStatus }
        } footer: {
            Text(diagnostics.signingIsPersistent
                 ? "Signed with a stable certificate, so macOS privacy permissions persist across rebuilds."
                 : "Without the persistent \"\(RuntimeDiagnostics.persistentIdentityName)\" certificate, macOS may ask for Screen Recording and Accessibility again after every rebuild. Run scripts/bundle_app.sh to sign and install.")
        }
    }
}

// MARK: - Local Mac

