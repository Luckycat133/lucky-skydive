import AppKit
import AVFoundation
import DesktopControl
import SkyPermissions
import SkydiveSupport
import SkydiveTransceiver
import SwiftUI
import UniformTypeIdentifiers

struct GuardianCardView: View {
    let assessment: GuardianAssessment
    let onApprove: () -> Void
    let onDeny: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                ComposerTerminalShieldBadge(accent: .orange)
                Text("Task stopped for safety")
                    .font(.system(size: 13.5, weight: .semibold))
                Spacer()
                Text(assessment.source == .semanticLLM ? "AI Guardian" : "Rule Guard")
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(assessment.source == .semanticLLM ? .orange : .secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(Color.orange.opacity(assessment.source == .semanticLLM ? 0.16 : 0.08), in: Capsule())
            }

            if let cat = assessment.riskCategory, !cat.isEmpty, cat != "safe" {
                Text(cat.replacingOccurrences(of: "_", with: " ").capitalized)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.orange.opacity(0.9))
            }

            Text(assessment.reason)
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let app = assessment.targetAppName, !app.isEmpty {
                HStack(spacing: 5) {
                    Image(systemName: "app.badge.checkmark")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                    Text("Target app: \(app)")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }

            if let previewData = assessment.targetPreviewJPEG,
               let previewImage = NSImage(data: previewData) {
                ZStack {
                    Image(nsImage: previewImage)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(maxWidth: .infinity, maxHeight: 96)
                        .clipped()
                    Circle()
                        .strokeBorder(Color.orange.opacity(0.92), lineWidth: 2)
                        .frame(width: 22, height: 22)
                        .shadow(color: .black.opacity(0.45), radius: 2)
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.orange.opacity(0.42), lineWidth: 0.9)
                )
            }

            Text(assessment.actionSummary)
                .font(.system(size: 12, design: .monospaced))
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            HStack {
                Spacer()
                Button("Stop Task", role: .destructive, action: onDeny)
                    .skydiveGlassButton(prominent: false)
                    .controlSize(.small)
                Button("Allow Once", action: onApprove)
                    .skydiveGlassButton(prominent: true)
                    .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 404)
        .skydiveGlassRoundedRect(cornerRadius: 20, style: .regular, tint: Color(nsColor: .windowBackgroundColor).opacity(0.22))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.55), lineWidth: 1.2)
        )
        .shadow(color: Color.black.opacity(0.22), radius: 18, y: 8)
    }
}

