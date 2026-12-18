import SwiftUI

public struct PermissionGuidePanel: View {
    @Bindable public var manager: PermissionManager
    public var includeMicrophone: Bool

    public init(manager: PermissionManager, includeMicrophone: Bool = true) {
        self.manager = manager
        self.includeMicrophone = includeMicrophone
    }

    private var visibleKinds: [SkydivePermissionKind] {
        includeMicrophone ? SkydivePermissionKind.allCases : [.screenRecording, .accessibility]
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(visibleKinds) { kind in
                PermissionRowCard(
                    kind: kind,
                    isGranted: manager.snapshot.isGranted(kind),
                    onRequest: { manager.request(kind) },
                    onOpenSettings: { manager.openSystemSettings(for: kind) }
                )
            }
        }
        .onAppear {
            manager.refresh()
            manager.startPolling(interval: .milliseconds(800))
        }
        .onDisappear {
            manager.stopPolling()
        }
    }
}

private struct PermissionRowCard: View {
    let kind: SkydivePermissionKind
    let isGranted: Bool
    let onRequest: () -> Void
    let onOpenSettings: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isGranted ? Color.green.opacity(0.16) : Color.accentColor.opacity(0.14))
                    .frame(width: 40, height: 40)
                Image(systemName: isGranted ? "checkmark.circle.fill" : kind.symbolName)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(isGranted ? Color.green : Color.accentColor)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(kind.title)
                    .font(.system(size: 13.5, weight: .semibold))
                Text(kind.subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            if isGranted {
                Label("Allowed", systemImage: "checkmark")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.green)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.green.opacity(0.12), in: Capsule())
            } else {
                HStack(spacing: 6) {
                    Button("Allow") {
                        onRequest()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    Button {
                        onOpenSettings()
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Open System Settings")
                }
            }
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}
