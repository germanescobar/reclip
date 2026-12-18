import AppKit
import SwiftUI

/* Root of the menu bar popover. Sized to its content; the popover follows. */
struct ContentView: View {
    @Bindable var manager: RecordingManager
    var authManager: AuthManager
    var onUploadExternalVideo: ((URL) -> Void)?
    /* Clears the error and reloads capture sources. Owned by the app delegate
       so the reload goes through the same tracked refresh as opening the popover. */
    var onRetryAfterError: (() -> Void)?
    @State private var showingSettings = false

    var body: some View {
        Group {
            if authManager.isSignedIn {
                recorderView
            } else {
                signedOutView
            }
        }
        .frame(width: PopoverMetrics.width)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var signedOutView: some View {
        VStack(spacing: 6) {
            Image(systemName: "record.circle.fill")
                .font(.system(size: 36))
                .foregroundStyle(.red)
                .accessibilityHidden(true)
                .padding(.bottom, 4)

            Text("Reclip")
                .font(.title2.bold())

            Text("Sign in to start recording")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            Button("Sign In with Browser") {
                authManager.signIn()
            }
            .buttonStyle(PopoverButtonStyle(kind: .prominent))
            .padding(.top, 14)

            Button("Quit Reclip") {
                manager.quitApplication()
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .foregroundStyle(.secondary)
            .padding(.top, 6)
        }
        .padding(.horizontal, PopoverMetrics.padding)
        .padding(.vertical, 24)
    }

    private var recorderView: some View {
        VStack(alignment: .leading, spacing: PopoverMetrics.sectionSpacing) {
            header
            stateContent

            if !isCapturing {
                startButton
            }
        }
        .padding(PopoverMetrics.padding)
        .sheet(isPresented: $showingSettings) {
            AWSSettingsView(authManager: authManager)
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Reclip")
                    .font(.headline)

                HStack(spacing: 5) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 7, height: 7)
                        .accessibilityHidden(true)

                    Text(statusTitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)

            Spacer()

            moreMenu
        }
    }

    /* Secondary actions live in one overflow menu so they do not compete with recording. */
    private var moreMenu: some View {
        Menu {
            Button("Upload Existing Video…") {
                uploadExistingVideo()
            }

            Button("Settings…") {
                showingSettings = true
            }

            Divider()

            Button("Quit Reclip") {
                manager.quitApplication()
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.title3)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More")
        .accessibilityLabel("More")
    }

    @ViewBuilder
    private var stateContent: some View {
        switch manager.state {
        case .idle:
            RecorderSetupView(manager: manager)
        case .recording, .paused:
            ActiveRecordingView(manager: manager)
        case .preparing, .stopping:
            statusBlock {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(manager.state.displayText)
                        .font(.callout)
                    Spacer(minLength: 0)
                }
            }
        case .saved:
            statusBlock {
                PopoverStatusNote(
                    systemImage: "checkmark.circle.fill",
                    tint: .green,
                    message: "Recording saved. Finish it in the Review Recording window."
                )
            }
        case .uploading:
            statusBlock {
                ProgressView(value: manager.uploadProgress) {
                    Text("Uploading… \(Int(manager.uploadProgress * 100))%")
                        .font(.callout)
                        .monospacedDigit()
                }
            }
        case .uploaded(let url):
            statusBlock {
                PopoverStatusNote(systemImage: "checkmark.circle.fill", tint: .green, message: url)
            }
        case .error(let message):
            statusBlock {
                VStack(alignment: .leading, spacing: 8) {
                    PopoverStatusNote(systemImage: "exclamationmark.triangle.fill", tint: .orange, message: message)

                    Button("Try Again") {
                        onRetryAfterError?()
                    }
                    .buttonStyle(.link)
                }
            }
        }
    }

    private func statusBlock<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(PopoverMetrics.rowHorizontalPadding)
            .popoverSurface()
    }

    private var startButton: some View {
        Button {
            Task { await startRecording() }
        } label: {
            Label("Start Recording", systemImage: "record.circle")
        }
        .buttonStyle(PopoverButtonStyle(kind: .prominent))
        .disabled(manager.state == .preparing || manager.state == .stopping)
    }

    private var isCapturing: Bool {
        manager.isRecording || manager.isPaused
    }

    private var statusTitle: String {
        switch manager.state {
        case .uploaded: return "Uploaded"
        case .error: return "Something went wrong"
        default: return manager.state.displayText
        }
    }

    private var statusColor: Color {
        switch manager.state {
        case .idle, .saved, .uploaded: return .green
        case .recording: return .red
        case .paused, .error: return .orange
        case .preparing, .stopping, .uploading: return .secondary
        }
    }

    private func startRecording() async {
        if manager.captureMode == .window {
            await manager.loadWindows()
        }
        guard let target = manager.currentRecordingTarget() else { return }
        await manager.startRecording(target: target)
    }

    private func uploadExistingVideo() {
        let panel = NSOpenPanel()
        panel.title = "Select a video to upload"
        panel.allowedContentTypes = [.mpeg4Movie, .quickTimeMovie]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }

        // Copy into a uniquely named temp file so the S3 object key never
        // collides with another upload that happens to share the same filename.
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("loomclone-\(UUID().uuidString).\(url.pathExtension)")
        do {
            try FileManager.default.copyItem(at: url, to: tempURL)
        } catch {
            manager.state = .error("Failed to open video: \(error.localizedDescription)")
            return
        }
        onUploadExternalVideo?(tempURL)
    }
}

private struct AWSSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var formData = AWSSettingsStorage.load()
    var authManager: AuthManager

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Settings")
                .font(.title2.bold())

            Form {
                Section("Account") {
                    if authManager.isSignedIn {
                        HStack {
                            Text("Signed in")
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Sign Out") {
                                authManager.signOut()
                                dismiss()
                            }
                        }
                    } else {
                        Button("Sign In with Browser") {
                            AWSSettingsStorage.save(formData)
                            authManager.signIn()
                            dismiss()
                        }
                    }
                }

                Section("AWS") {
                    AskYourAgentButton()

                    TextField("Access Key ID", text: $formData.accessKeyId)
                        .textFieldStyle(.roundedBorder)

                    SecureField("Secret Access Key", text: $formData.secretAccessKey)
                        .textFieldStyle(.roundedBorder)

                    SecureField("Session Token (optional)", text: $formData.sessionToken)
                        .textFieldStyle(.roundedBorder)

                    TextField("Region", text: $formData.region)
                        .textFieldStyle(.roundedBorder)

                    TextField("Bucket", text: $formData.bucket)
                        .textFieldStyle(.roundedBorder)

                    TextField("Public Base URL (CDN, optional)", text: $formData.publicBaseURL)
                        .textFieldStyle(.roundedBorder)
                }

                Section("Transcription") {
                    SecureField("Groq API Key", text: $formData.groqAPIKey)
                        .textFieldStyle(.roundedBorder)
                }
            }
            .formStyle(.grouped)

            HStack {
                Button("Cancel") {
                    dismiss()
                }

                Spacer()

                Button("Save") {
                    AWSSettingsStorage.save(formData)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
        // The grouped form scrolls and has no intrinsic height, so without an
        // explicit one the sheet collapses to roughly the popover's height.
        .frame(width: 480, height: 620)
    }
}
