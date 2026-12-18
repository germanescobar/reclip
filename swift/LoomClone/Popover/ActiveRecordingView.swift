import SwiftUI

/* Controls shown while a recording is in progress or paused. */
struct ActiveRecordingView: View {
    var manager: RecordingManager

    var body: some View {
        VStack(spacing: PopoverMetrics.sectionSpacing) {
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: manager.isPaused ? "pause.fill" : "circle.fill")
                        .font(.callout)
                        .foregroundStyle(manager.isPaused ? .orange : .red)
                        .accessibilityHidden(true)

                    Text(formattedDuration)
                        .font(.system(size: 34, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(manager.isPaused ? .secondary : .primary)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(manager.isPaused ? "Paused" : "Recording")
                .accessibilityValue(formattedDuration)

                HStack(spacing: 8) {
                    Image(systemName: "mic.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)

                    AudioLevelMeter(
                        level: manager.isPaused ? 0 : manager.recordingAudioLevel,
                        tint: .green,
                        accessibilityLabel: "Recording audio level"
                    )
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, PopoverMetrics.padding)
            .padding(.vertical, 14)
            .popoverSurface()

            HStack(spacing: 8) {
                Button(action: togglePause) {
                    Label(manager.isPaused ? "Resume" : "Pause", systemImage: manager.isPaused ? "play.fill" : "pause.fill")
                }
                .buttonStyle(PopoverButtonStyle())

                Button {
                    Task { await manager.stopRecording() }
                } label: {
                    Label("Stop", systemImage: "stop.fill")
                }
                .buttonStyle(PopoverButtonStyle(kind: .prominent))
                .accessibilityLabel("Stop Recording")
            }

            Text("Drag the floating camera bubble anywhere on the selected display.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var formattedDuration: String {
        let mins = Int(manager.recordingDuration) / 60
        let secs = Int(manager.recordingDuration) % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    private func togglePause() {
        if manager.isPaused {
            manager.resumeRecording()
        } else {
            manager.pauseRecording()
        }
    }
}
