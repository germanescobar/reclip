import AppKit
import SwiftUI

struct AskYourAgentButton: View {
    @State private var feedback: Feedback?

    var body: some View {
        HStack(spacing: 10) {
            Button {
                let result = Feedback(copied: AWSSetupPrompt.copy(to: .general))
                feedback = result
                AccessibilityNotification.Announcement(result.message).post()
            } label: {
                Label("Ask your agent", systemImage: "doc.on.doc")
            }
            .buttonStyle(.bordered)
            .accessibilityHint("Copies an AWS setup prompt to paste into your AI assistant.")

            Text(feedback?.message ?? "Copy a setup prompt to paste into your AI assistant.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 30, alignment: .leading)
        }
        .task(id: feedback?.id) {
            guard feedback != nil else { return }
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            feedback = nil
        }
    }

    private struct Feedback: Identifiable {
        let id = UUID()
        let copied: Bool

        var message: String {
            copied ? "Prompt copied" : "Couldn’t copy the prompt. Try again."
        }
    }
}

enum AWSSetupPrompt {
    static let text = """
    Guide me step by step through setting up Reclip, a macOS screen recorder that uploads videos to my own AWS S3 bucket. Use placeholders. Never ask me to share credentials in chat or read them yourself. Remind me to enter credentials only in Reclip.

    Ask who should be able to watch. Explain privacy risks and potential storage, request and data transfer costs. Get my explicit consent before making any changes or running commands, and separate explicit consent before exposing anything publicly.

    Help me create or reuse a suitable bucket and check its Region and existing access. Give the uploader only s3:PutObject on arn:aws:s3:::<bucket>/recordings/* using a dedicated identity. Keep playback permissions separate.

    Compare direct S3 playback with CloudFront using a private S3 origin and origin access control. Reclip generates unsigned URLs. Uploading alone doesn't grant read access, and a private origin doesn't restrict who can watch through CloudFront. Anyone with a public link can watch and share it. Keep access private by default. Limit any approved public S3 reads to recordings/*. If I need restricted viewing, explain what extra access controls are needed before proceeding.

    Walk me through these Reclip fields:
    - Access Key ID and Secret Access Key: the matching pair for the uploader.
    - Session Token (optional): include the matching token for temporary credentials and refresh all three when they expire. Otherwise leave blank.
    - Region: the bucket's AWS region code, e.g. us-east-1.
    - Bucket (Bucket Name in onboarding): just the bucket name, without a URL or path.
    - Public Base URL (optional, Settings only): leave blank for direct S3 or enter the CloudFront HTTPS base URL without /recordings or a filename. Reclip appends /recordings/<filename>.

    After approval, help me upload a short, harmless test recording, verify the object path and test playback as an intended viewer. Check that unauthorized access is blocked where required.
    """

    @MainActor
    static func copy(to pasteboard: NSPasteboard) -> Bool {
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }
}
