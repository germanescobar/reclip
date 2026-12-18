import AppKit
import AVFoundation
import ScreenCaptureKit
import SwiftUI

/* Idle-state controls: what to capture and which camera and microphone to use. */
struct RecorderSetupView: View {
    @Bindable var manager: RecordingManager

    var body: some View {
        VStack(alignment: .leading, spacing: PopoverMetrics.sectionSpacing) {
            CaptureModePicker(selection: $manager.captureMode)

            VStack(spacing: PopoverMetrics.rowSpacing) {
                displayRow

                if manager.captureMode == .window {
                    windowRow
                }

                if manager.captureMode == .area {
                    areaRow
                }

                if !manager.availableCameras.isEmpty {
                    cameraRow
                }

                if !manager.availableMicrophones.isEmpty {
                    microphoneRow
                }

                microphoneCheckNote
            }
        }
    }

    @ViewBuilder
    private var displayRow: some View {
        let options = displayOptions
        if options.isEmpty {
            unavailableRow(systemImage: "display", message: "No displays available")
        } else {
            SettingMenuRow(
                title: "Display",
                systemImage: "display",
                value: options.first { $0.id == resolvedDisplayID.wrappedValue }?.label ?? "Select display"
            ) {
                Picker("Display", selection: resolvedDisplayID) {
                    ForEach(options) { option in
                        Text(option.label).tag(option.id)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
        }
    }

    private var windowRow: some View {
        let options = windowOptions
        let selected = options.first { $0.id == manager.selectedWindowID }

        return SettingMenuRow(
            title: "Window",
            systemImage: "macwindow",
            value: selected?.label ?? (options.isEmpty ? "No windows available" : "Select window"),
            isPlaceholder: selected == nil
        ) {
            Picker("Window", selection: $manager.selectedWindowID) {
                ForEach(options) { option in
                    Text(option.label).tag(option.id as CGWindowID?)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()

            Divider()

            Button("Refresh Window List") {
                Task { await manager.loadWindows() }
            }
        }
    }

    private var areaRow: some View {
        Button {
            manager.selectAreaVisually()
        } label: {
            SettingRowLabel(
                systemImage: "rectangle.dashed",
                value: manager.selectedAreaSummary,
                isPlaceholder: !manager.hasSelectedArea
            ) {
                Text(manager.hasSelectedArea ? "Edit" : "Select")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.tint)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(manager.hasSelectedArea ? "Edit Area" : "Select Area")
        .accessibilityValue(manager.selectedAreaSummary)
    }

    private var cameraRow: some View {
        SettingMenuRow(
            title: "Camera",
            systemImage: "video",
            value: manager.selectedCamera?.localizedName ?? "Select camera"
        ) {
            Picker("Camera", selection: $manager.selectedCameraID) {
                ForEach(manager.availableCameras, id: \.uniqueID) { camera in
                    Text(camera.localizedName).tag(camera.uniqueID as String?)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
    }

    /* The row itself is the level meter: it fills as the microphone picks up sound. */
    private var microphoneRow: some View {
        SettingMenuRow(
            title: "Microphone",
            systemImage: "mic",
            value: manager.selectedMicrophone?.localizedName ?? "Select microphone",
            level: manager.microphoneLevel
        ) {
            Picker("Microphone", selection: $manager.selectedMicrophoneID) {
                ForEach(manager.availableMicrophones, id: \.uniqueID) { microphone in
                    Text(microphone.localizedName).tag(microphone.uniqueID as String?)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()

            Divider()

            Button("Test Microphone") {
                Task { await manager.runMicrophoneCheckManually() }
            }
            .disabled(manager.microphoneCheckState == .checking || manager.state == .preparing)
        }
    }

    /* Only speaks up when a check is running or has a result; the idle hint is noise. */
    @ViewBuilder
    private var microphoneCheckNote: some View {
        if let note = microphoneCheckNoteContent {
            Label(note.message, systemImage: note.systemImage)
                .font(.caption)
                .foregroundStyle(note.tint)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, PopoverMetrics.rowHorizontalPadding)
                .padding(.top, 2)
        }
    }

    private var microphoneCheckNoteContent: (message: String, systemImage: String, tint: Color)? {
        let message = manager.microphoneCheckState.displayText
        switch manager.microphoneCheckState {
        case .idle: return nil
        case .checking: return (message, "waveform", .secondary)
        case .ready: return (message, "checkmark.circle.fill", .green)
        case .failed: return (message, "exclamationmark.triangle.fill", .orange)
        }
    }

    private func unavailableRow(systemImage: String, message: String) -> some View {
        SettingRowLabel(systemImage: systemImage, value: message, isPlaceholder: true) {
            EmptyView()
        }
        .accessibilityElement(children: .combine)
    }

    /* Shows the display the manager will actually record. The manager falls back
       to the first display when nothing is selected, so the row reflects that
       fallback instead of offering an empty choice that records something else. */
    private var resolvedDisplayID: Binding<CGDirectDisplayID> {
        Binding(
            get: { manager.selectedDisplay?.displayID ?? kCGNullDirectDisplay },
            set: { manager.selectedDisplayID = $0 }
        )
    }

    private var displayOptions: [SourceOption<CGDirectDisplayID>] {
        let labels = DisplayLabels.labels(for: manager.availableDisplays.map { display in
            DisplayLabels.Display(id: display.displayID, name: screenName(for: display.displayID))
        })
        return manager.availableDisplays.map { display in
            SourceOption(id: display.displayID, label: labels[display.displayID] ?? "Display \(display.displayID)")
        }
    }

    private var windowOptions: [SourceOption<CGWindowID>] {
        manager.availableWindows.map { window in
            SourceOption(id: window.windowID, label: windowDisplayName(window))
        }
    }

    private func screenName(for displayID: CGDirectDisplayID) -> String? {
        NSScreen.screens.first { screen in
            let screenNumber = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            return screenNumber?.uint32Value == displayID
        }?.localizedName
    }
}

/* One selectable capture source, reduced to what a menu needs. */
private struct SourceOption<ID: Hashable>: Identifiable {
    let id: ID
    let label: String
}
