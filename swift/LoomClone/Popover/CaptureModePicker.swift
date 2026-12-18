import SwiftUI

/* Segmented choice between recording a display, a window or an area. */
struct CaptureModePicker: View {
    @Binding var selection: RecordingCaptureMode

    var body: some View {
        HStack(spacing: 2) {
            ForEach(RecordingCaptureMode.allCases) { mode in
                segment(for: mode)
            }
        }
        .padding(3)
        .popoverSurface()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Capture")
    }

    private func segment(for mode: RecordingCaptureMode) -> some View {
        let isSelected = mode == selection

        return Button {
            selection = mode
        } label: {
            HStack(spacing: 5) {
                Image(systemName: mode.systemImage)
                    .font(.system(size: 12, weight: .medium))
                Text(mode.label)
                    .fontWeight(isSelected ? .semibold : .regular)
            }
            .foregroundStyle(isSelected ? .primary : .secondary)
            .frame(maxWidth: .infinity, minHeight: 30)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: PopoverMetrics.cornerRadius - 3, style: .continuous)
                        .fill(Color(nsColor: .controlColor))
                        .shadow(color: .black.opacity(0.12), radius: 1.5, y: 0.5)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private extension RecordingCaptureMode {
    var systemImage: String {
        switch self {
        case .display: return "display"
        case .window: return "macwindow"
        case .area: return "rectangle.dashed"
        }
    }
}
