import AccessibilitySupport
import AppKit
import DesktopCapture
import DesktopControl
import Foundation
import SkyPermissions
import SkydiveSupport
import SkydiveTransceiver

@MainActor
extension DesktopSession {

        public func reloadTasksAndNotes() async {
            guard let taskStore else { return }
            let allTasks = await taskStore.listTasks(limit: 50)
            recentTasks = allTasks
            queuedTasks = allTasks
                .filter { $0.state == .queued }
                .sorted { lhs, rhs in
                    if lhs.priority != rhs.priority {
                        return lhs.priority > rhs.priority
                    }
                    if lhs.createdAt != rhs.createdAt {
                        return lhs.createdAt < rhs.createdAt
                    }
                    return lhs.id < rhs.id
                }
            pausedTasks = allTasks.filter { $0.state == .paused }
            savedNotes = await taskStore.listNotes()
        }

        public func reloadLearnedKnowledge() async {
            learnedKnowledge = await adaptiveMemory.currentSnapshot()
        }

        public func saveNote(taskID: Int, path: String, content: String) async {
            try? await taskStore?.writeNote(taskID: taskID, path: path, content: content)
            await reloadTasksAndNotes()
        }

        public func resetMemory() async {
            startNewConversation()
            try? await taskStore?.resetMemoryAndCompletedTasks()
            await reloadTasksAndNotes()
            log.append(channel: .system, title: "Memory and completed tasks reset")
        }

        func handleInspectRegion(pictureRect: CGRect, latestFrame: CapturedFrame?) -> String {
            guard let frame = latestFrame,
                  let nsImage = NSImage(data: frame.jpegData),
                  let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                return "No captured screen frame available to inspect."
            }

            let imgWidth = CGFloat(cgImage.width)
            let imgHeight = CGFloat(cgImage.height)
            let picSize = frame.primaryViewportSize
            guard picSize.width > 0, picSize.height > 0 else {
                return "Active screen frame has invalid picture dimensions."
            }

            let clampedPictureRect = pictureRect.intersection(CGRect(origin: .zero, size: picSize))
            guard !clampedPictureRect.isNull, clampedPictureRect.width >= 8, clampedPictureRect.height >= 8 else {
                return "Requested inspect_region (\(Int(pictureRect.minX)),\(Int(pictureRect.minY)),\(Int(pictureRect.width))x\(Int(pictureRect.height))) falls outside the active display."
            }

            let scaleX = imgWidth / picSize.width
            let scaleY = imgHeight / picSize.height
            let rawCrop = CGRect(
                x: clampedPictureRect.minX * scaleX,
                y: clampedPictureRect.minY * scaleY,
                width: clampedPictureRect.width * scaleX,
                height: clampedPictureRect.height * scaleY
            )
            let clampedCrop = rawCrop.intersection(CGRect(x: 0, y: 0, width: imgWidth, height: imgHeight)).integral
            guard clampedCrop.width >= 8, clampedCrop.height >= 8,
                  let croppedCG = cgImage.cropping(to: clampedCrop) else {
                return "Requested inspect_region (\(Int(clampedPictureRect.minX)),\(Int(clampedPictureRect.minY)),\(Int(clampedPictureRect.width))x\(Int(clampedPictureRect.height))) could not be cropped."
            }

            let rep = NSBitmapImageRep(cgImage: croppedCG)
            if let cropJPEG = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85]) {
                let cropAttachment = ComposerAttachment(
                    kind: .image,
                    displayName: "region_\(Int(clampedPictureRect.minX))_\(Int(clampedPictureRect.minY))_\(Int(clampedPictureRect.width))x\(Int(clampedPictureRect.height)).jpg",
                    mimeType: "image/jpeg",
                    byteCount: cropJPEG.count,
                    imageJPEGData: cropJPEG
                )
                pendingRegionCropAttachments.append(cropAttachment)
            }

            let displayBounds = frame.displayBounds
            let desktopRegion = CGRect(
                x: displayBounds.minX + (clampedPictureRect.minX / picSize.width) * displayBounds.width,
                y: displayBounds.minY + (clampedPictureRect.minY / picSize.height) * displayBounds.height,
                width: (clampedPictureRect.width / picSize.width) * displayBounds.width,
                height: (clampedPictureRect.height / picSize.height) * displayBounds.height
            )
            let axElements = IndexedElementTable.captureForFrontmostApp(inRegion: desktopRegion, maxCount: 24)
            let axTable = IndexedElementTable.format(elements: axElements, inRegion: desktopRegion, maxCount: 24)

            var response = "Attached zoomed crop for picture region x=\(Int(clampedPictureRect.minX)), y=\(Int(clampedPictureRect.minY)), width=\(Int(clampedPictureRect.width)), height=\(Int(clampedPictureRect.height)) (image crop \(Int(clampedCrop.width))x\(Int(clampedCrop.height))px). All click coordinates remain in full-display picture space."
            if !axTable.isEmpty {
                response += "\nInteractive Accessibility elements in region (desktop points):\n\(axTable)"
            }
            return response
        }

        func makeGuardianPreviewCrop(for action: DesktopAction, latestFrame: CapturedFrame?) -> Data? {
            let targetPoint: CGPoint?
            switch action {
            case .click(_, _, let pt): targetPoint = pt
            case .drag(_, let to, _, _, _): targetPoint = to
            case .confirm(_, let pt, _): targetPoint = pt
            default: targetPoint = nil
            }
            guard let pt = targetPoint,
                  let frame = latestFrame,
                  let nsImage = NSImage(data: frame.jpegData),
                  let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                return nil
            }
            let picSize = frame.primaryViewportSize
            guard picSize.width > 0, picSize.height > 0 else { return nil }
            let cropW: CGFloat = min(280, picSize.width)
            let cropH: CGFloat = min(140, picSize.height)
            let picRect = CGRect(
                x: max(0, min(picSize.width - cropW, pt.x - cropW * 0.5)),
                y: max(0, min(picSize.height - cropH, pt.y - cropH * 0.5)),
                width: cropW,
                height: cropH
            )
            let scaleX = CGFloat(cgImage.width) / picSize.width
            let scaleY = CGFloat(cgImage.height) / picSize.height
            let pixelRect = CGRect(
                x: picRect.minX * scaleX,
                y: picRect.minY * scaleY,
                width: picRect.width * scaleX,
                height: picRect.height * scaleY
            ).intersection(CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height)).integral
            guard pixelRect.width >= 16, pixelRect.height >= 16,
                  let cropped = cgImage.cropping(to: pixelRect) else {
                return nil
            }
            return NSBitmapImageRep(cgImage: cropped).representation(using: .jpeg, properties: [.compressionFactor: 0.78])
        }
}
