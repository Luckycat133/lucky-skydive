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
        VStack(alignment: .leading, spacing: 10) {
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
            manager.startPolling(interval: .milliseconds(750))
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

    private let cobalt = Color(red: 53.0 / 255.0, green: 102.0 / 255.0, blue: 240.0 / 255.0)

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill((isGranted ? Color.green : cobalt).opacity(0.20))
                    .frame(width: 40, height: 40)
                Image(systemName: isGranted ? "checkmark.circle.fill" : kind.symbolName)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(isGranted ? Color.green : Color(red: 0.48, green: 0.76, blue: 1.0))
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
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.green)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.green.opacity(0.16), in: Capsule())
            } else {
                HStack(spacing: 6) {
                    Button("Allow", action: onRequest)
                        .buttonStyle(.borderedProminent)
                        .tint(cobalt)
                        .controlSize(.small)

                    Button(action: onOpenSettings) {
                        Image(systemName: "gearshape")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Open System Settings")
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .permissionCardSurface()
    }
}

private extension View {
    @ViewBuilder
    func permissionCardSurface() -> some View {
        if #available(macOS 26.0, *) {
            self
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        } else {
            self
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.9)
                )
        }
    }
}
