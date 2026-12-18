# LoomClone - macOS Screen Recorder PoC

A native macOS screen recording application that captures screen, system audio, and camera with picture-in-picture overlay, then uploads to AWS S3.

## Requirements

- macOS 14.0+ (Sonoma)
- Xcode 15+
- Swift 5.9+
- AWS credentials for S3 upload (optional)

## Setup

### 1. Generate Xcode Project Files

```bash
brew install xcodegen
./scripts/regenerate_xcodeproj.sh
```

This creates `LoomClone.xcodeproj` from [`project.yml`](/Users/germanescobar/Projects/incubating/recording/swift/project.yml).

`project.yml` is the source of truth for the macOS Xcode project. When you add, remove, or move Swift files, regenerate the project instead of hand-editing `LoomClone.xcodeproj/project.pbxproj`.

### 2. Open in Xcode

```bash
open LoomClone.xcodeproj
```

### 3. Configure AWS (optional)

Open the menu bar popover, click the "More" (⋯) menu, choose "Settings…" and configure:
- Access Key ID
- Secret Access Key
- Session Token (for temporary credentials)
- Region
- Bucket name
- Public Base URL (optional, Settings only). Leave blank for direct S3 playback or enter your CDN base URL without `/recordings`.

For guided setup, click **Ask your agent** in the onboarding S3 step or Settings → AWS. When **Prompt copied** appears, paste the prompt into your AI assistant. The button only copies fixed instructions locally. It includes no form values or credentials and makes no AWS changes. Enter credentials only in Reclip and never share them in chat. Review playback access and costs before enabling public links.

Or set environment variables:
```bash
export AWS_ACCESS_KEY_ID=your_key
export AWS_SECRET_ACCESS_KEY=your_secret
export AWS_REGION=us-east-1
export S3_BUCKET=your_bucket
```

## Building

Build in Xcode or via command line:

```bash
xcodebuild -project LoomClone.xcodeproj -scheme LoomClone -configuration Debug build
```

If you change the Swift file layout, run `./scripts/regenerate_xcodeproj.sh` before building in Xcode.

## Testing

Unit tests live in `Tests/LoomCloneTests` and run through Swift Package Manager:

```bash
swift test
```

## Releases

For release setup and the project's non-notarized distribution policy, see `docs/FIRST_RELEASE_CHECKLIST.md`.

Once prerequisites are complete, run:

```bash
./scripts/release.sh
```

## Usage

1. Grant camera/microphone permissions when prompted
2. Click the Reclip menu bar icon and pick what to record (display, window, or area)
3. Click "Start Recording"
4. Drag the floating camera bubble to reposition
5. Click "Stop" in the floating controls or the menu bar popover
6. Choose upload to S3, open file, or open folder

## Architecture

- **ScreenCaptureKit**: Screen capture with system audio
- **AVFoundation**: Camera and microphone capture
- **Core Image + Metal**: Real-time camera overlay compositing
- **AVAssetWriter**: H.264 video + AAC audio encoding
- **AWS SDK for Swift**: S3 upload with progress tracking

## Project Structure

```
recording/
├── project.yml                    # Xcodegen configuration
├── LoomClone.xcodeproj/          # Generated Xcode project
├── LoomClone/
│   ├── ContentView.swift         # Main UI
│   ├── Recording/
│   │   ├── RecordingManager.swift
│   │   ├── ScreenCapturer.swift
│   │   └── CameraCapturer.swift
│   └── Upload/
│       └── S3Uploader.swift
└── PLAN.md                       # Implementation plan
```

## License

MIT
