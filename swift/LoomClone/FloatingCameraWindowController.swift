import AppKit
import AVFoundation
import SwiftUI

final class FloatingCameraWindowController: NSObject, NSWindowDelegate {
    static let previewSize: CGFloat = 160

    /* Transparent margin around the bubble so its drop shadow has room to fade
       out inside the panel instead of being cut off at the panel edge. */
    static let shadowMargin: CGFloat = 18

    private static var panelSize: CGFloat {
        previewSize + shadowMargin * 2
    }

    var onNormalizedCenterChanged: ((CGPoint) -> Void)?
    var isVisible: Bool {
        panel?.isVisible ?? false
    }

    /* True while the mouse is over the visible bubble (not its shadow margin). */
    var containsPointer: Bool {
        guard let panel, panel.isVisible else { return false }
        let bubbleFrame = panel.frame.insetBy(dx: Self.shadowMargin, dy: Self.shadowMargin)
        return bubbleFrame.contains(NSEvent.mouseLocation)
    }

    private var panel: NSPanel?
    private var displayFrame: CGRect = .zero

    func show(captureSession: AVCaptureSession, onDisplayFrame displayFrame: CGRect, normalizedCenter initialCenter: CGPoint) {
        self.displayFrame = displayFrame

        let panel = makePanelIfNeeded(captureSession: captureSession)
        panel.contentView = NSHostingView(
            rootView: FloatingCameraPreview(captureSession: captureSession)
        )
        panel.setFrame(panelFrame(for: initialCenter), display: true)
        panel.orderFrontRegardless()

        let clampedCenter = normalizedCenter(for: panel.frame)
        onNormalizedCenterChanged?(clampedCenter)
    }

    func hide() {
        panel?.orderOut(nil)
    }

    func windowDidMove(_ notification: Notification) {
        guard let panel else { return }

        let clampedFrame = clamp(frame: panel.frame)
        if clampedFrame.origin != panel.frame.origin {
            panel.setFrame(clampedFrame, display: true)
        }

        onNormalizedCenterChanged?(normalizedCenter(for: clampedFrame))
    }

    private func makePanelIfNeeded(captureSession: AVCaptureSession) -> NSPanel {
        if let panel {
            return panel
        }

        let panel = NSPanel(
            contentRect: CGRect(x: 0, y: 0, width: Self.panelSize, height: Self.panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.delegate = self
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // The system window shadow traces a transparent, non-rectangular window
        // with a coarse dark outline, so the bubble draws its own shadow instead.
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.ignoresMouseEvents = false
        panel.isMovableByWindowBackground = true
        panel.sharingType = .none
        panel.contentView = NSHostingView(
            rootView: FloatingCameraPreview(captureSession: captureSession)
        )

        self.panel = panel
        return panel
    }

    private func panelFrame(for normalizedCenter: CGPoint) -> CGRect {
        let size = Self.panelSize
        let origin = CGPoint(
            x: displayFrame.minX + normalizedCenter.x * displayFrame.width - size / 2,
            y: displayFrame.minY + normalizedCenter.y * displayFrame.height - size / 2
        )

        return clamp(frame: CGRect(origin: origin, size: CGSize(width: size, height: size)))
    }

    /* Keeps the bubble on the display. The panel's transparent shadow margin is
       allowed to hang off the edge so the bubble itself can still reach it. */
    private func clamp(frame: CGRect) -> CGRect {
        let bounds = displayFrame.insetBy(dx: -Self.shadowMargin, dy: -Self.shadowMargin)
        let origin = CGPoint(
            x: min(max(frame.origin.x, bounds.minX), bounds.maxX - frame.width),
            y: min(max(frame.origin.y, bounds.minY), bounds.maxY - frame.height)
        )

        return CGRect(origin: origin, size: frame.size)
    }

    private func normalizedCenter(for frame: CGRect) -> CGPoint {
        CGPoint(
            x: (frame.midX - displayFrame.minX) / displayFrame.width,
            y: (frame.midY - displayFrame.minY) / displayFrame.height
        )
    }
}

private struct FloatingCameraPreview: View {
    let captureSession: AVCaptureSession

    var body: some View {
        CameraPreviewView(captureSession: captureSession)
            .frame(
                width: FloatingCameraWindowController.previewSize,
                height: FloatingCameraWindowController.previewSize
            )
            .clipShape(Circle())
            .overlay {
                Circle()
                    .strokeBorder(.white.opacity(0.9), lineWidth: 3)
            }
            .background {
                // The shadow is cast by a plain disc behind the video, which is
                // more reliable than shadowing the masked camera layer itself.
                Circle()
                    .fill(.black)
                    .shadow(color: .black.opacity(0.3), radius: 8, y: 3)
            }
            .padding(FloatingCameraWindowController.shadowMargin)
    }
}
