import Foundation
import AppKit
import AVFoundation
import ScreenCaptureKit
import Observation

enum RecordingState: Equatable {
    case idle
    case preparing
    case recording
    case paused
    case stopping
    case saved(URL)
    case uploading
    case uploaded(String)
    case error(String)

    var displayText: String {
        switch self {
        case .idle: return "Ready to record"
        case .preparing: return "Preparing..."
        case .recording: return "Recording"
        case .paused: return "Paused"
        case .stopping: return "Stopping..."
        case .saved: return "Recording saved"
        case .uploading: return "Uploading..."
        case .uploaded(let url): return "Uploaded: \(url)"
        case .error(let msg): return "Error: \(msg)"
        }
    }

    static func == (lhs: RecordingState, rhs: RecordingState) -> Bool {
        switch (lhs, rhs) {
        case (.idle, .idle), (.preparing, .preparing), (.recording, .recording),
             (.paused, .paused), (.stopping, .stopping), (.uploading, .uploading):
            return true
        case (.saved(let a), .saved(let b)):
            return a == b
        case (.uploaded(let a), .uploaded(let b)):
            return a == b
        case (.error(let a), .error(let b)):
            return a == b
        default:
            return false
        }
    }
}

enum MicrophoneCheckState: Equatable {
    case idle
    case checking
    case ready
    case failed(String)

    var displayText: String {
        switch self {
        case .idle:
            return "Run a quick mic check before recording."
        case .checking:
            return "Listening... say a few words."
        case .ready:
            return "Microphone signal detected."
        case .failed(let message):
            return message
        }
    }
}

enum RecordingAudioStatus: Equatable {
    case idle
    case waiting(String)
    case live(String)
    case validated(String)
    case failed(String)

    var displayText: String {
        switch self {
        case .idle:
            return "Recording audio feedback will appear here."
        case .waiting(let message),
             .live(let message),
             .validated(let message),
             .failed(let message):
            return message
        }
    }
}

enum RecordingCaptureMode: String, CaseIterable, Identifiable {
    case display
    case window
    case area

    var id: String { rawValue }

    var label: String {
        switch self {
        case .display: return "Display"
        case .window: return "Window"
        case .area: return "Area"
        }
    }
}

@Observable
class RecordingManager: @unchecked Sendable {
    private enum BufferedSampleKind {
        case screen
        case audio
    }

    private struct SendableAssetWriter: @unchecked Sendable {
        let writer: AVAssetWriter
    }

    var state: RecordingState = .idle {
        didSet {
            onStateChanged?(state)
            onRecordingChanged?(isRecording)
            onRecordingMetricsChanged?()
            updateCaptureRegionOutline()
        }
    }
    var uploadProgress: Double = 0
    var recordingDuration: TimeInterval = 0 {
        didSet {
            onRecordingMetricsChanged?()
        }
    }
    var availableDisplays: [SCDisplay] = []
    var availableWindows: [SCWindow] = []
    var availableCameras: [AVCaptureDevice] = []
    var availableMicrophones: [AVCaptureDevice] = []
    var cameraPermissionGranted = false
    var microphonePermissionGranted = false
    var screenPermissionGranted = false
    var needsAppRestart = false
    var cameraOverlayPosition = CGPoint(x: 0.85, y: 0.2)
    var microphoneCheckState: MicrophoneCheckState = .idle
    var microphoneLevel: Double = 0
    var recordingAudioStatus: RecordingAudioStatus = .idle {
        didSet {
            onRecordingMetricsChanged?()
        }
    }
    var recordingAudioLevel: Double = 0
    var selectedDisplayID: CGDirectDisplayID? {
        didSet {
            updateCaptureRegionOutline()
        }
    }
    var captureMode: RecordingCaptureMode = .display {
        didSet {
            updateCaptureRegionOutline()
        }
    }
    var selectedWindowID: CGWindowID? {
        didSet {
            updateCaptureRegionOutline()
        }
    }
    var selectedAreaRect = CGRect(x: 0, y: 0, width: 1280, height: 720) {
        didSet {
            updateCaptureRegionOutline()
        }
    }
    var isCaptureSelectionVisible = false {
        didSet {
            updateCaptureRegionOutline()
        }
    }
    var isAreaSelectionActive = false
    var selectedCameraID: String? {
        didSet {
            refreshPreviewCaptureDevicesIfNeeded()
        }
    }
    var selectedMicrophoneID: String? {
        didSet {
            invalidateMicrophoneCheck()
            refreshPreviewCaptureDevicesIfNeeded()
        }
    }
    @ObservationIgnored var onRecordingChanged: ((Bool) -> Void)?
    @ObservationIgnored var onStateChanged: ((RecordingState) -> Void)?
    @ObservationIgnored var onDisplaysLoaded: (() -> Void)?
    @ObservationIgnored var onRecordingMetricsChanged: (() -> Void)?

    let screenCapturer = ScreenCapturer()
    let cameraCapturer = CameraCapturer()
    @ObservationIgnored private let sourceProvider: CaptureSourceProviding
    private let compositor = VideoCompositor()
    private let uploader = S3Uploader()
    private let apiClient = RecordingAPIClient()
    private let transcriptionClient = GroqTranscriptionClient()
    @ObservationIgnored private let floatingCameraWindowController = FloatingCameraWindowController()
    @ObservationIgnored private let captureRegionOutlineController = CaptureRegionOutlineController()
    @ObservationIgnored private let areaSelectionWindowController = AreaSelectionWindowController()

    private var assetWriter: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?

    private var sessionStarted = false
    private var sessionStartTime: CMTime?
    private var cameraGateArmed = false
    private var cameraGateFrameThreshold = 0
    private var cameraGateStart: Date?
    private var cameraGateDeadline: Date?
    private var micClockOffset: CMTime?
    private var minimumMicSkew: CMTime?
    private var micSkewSampleCount = 0
    private var startTime: Date?
    private var durationTimer: Timer?
    private var pendingScreenSamples: [CMSampleBuffer] = []
    private var pendingAudioSamples: [CMSampleBuffer] = []
    private var queuedAudioSamples: [CMSampleBuffer] = []
    private var samplesAwaitingSkewDecision: [CMSampleBuffer] = []
    private var nextExpectedAudioPTS: CMTime?
    private var micSecondsReceived: Double = 0
    private var micSecondsAppended: Double = 0
    private var micSecondsFilled: Double = 0
    private var micGapCount = 0
    private var overlayLagSum: Double = 0
    private var overlayLagMax: Double = 0
    private var overlayLagCount = 0
    private var cameraFramesDelivered = 0
    private var cameraMaxArrivalGap: Double = 0
    private var lastCameraArrival: CMTime?
    private var cameraDropsByReason: [String: Int] = [:]
    private var cameraPTSSkewSum: Double = 0
    private var cameraPTSSkewMax: Double = 0
    private var cameraWarmupSkewSum: Double = 0
    private var cameraWarmupSkewMax: Double = 0
    private var cameraWarmupFrameCount = 0
    private var firstCameraArrivalAfterStartLogged = false
    private var lastVerifiedMicrophoneSignalAt: Date?
    private var hasWrittenAudioSamples = false
    private var pauseOffset: CMTime = .zero
    private var lastPauseStart: CMTime?
    private var pausedWallTime: TimeInterval = 0
    private var isRunningMicrophoneCheck = false
    @ObservationIgnored private var previewRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var deviceObserverTokens: [NSObjectProtocol] = []

    private let writerQueue = DispatchQueue(label: "com.loomclone.writer", qos: .userInitiated)
    private let monitoringQueue = DispatchQueue(label: "com.loomclone.monitoring", qos: .utility)

    /* `sourceProvider` defaults to the real screen capturer; tests pass a stand-in. */
    init(sourceProvider: CaptureSourceProviding? = nil) {
        self.sourceProvider = sourceProvider ?? screenCapturer
        configureCaptureCallbacks()
        observeCaptureDeviceChanges()

        if let executableURL = Bundle.main.executableURL,
           let builtAt = (try? FileManager.default.attributesOfItem(atPath: executableURL.path))?[.modificationDate] as? Date {
            avSyncLog("app launched (binary built \(builtAt))")
        }
    }

    deinit {
        for token in deviceObserverTokens {
            NotificationCenter.default.removeObserver(token)
        }
    }

    var isRecording: Bool {
        state == .recording
    }

    var isPaused: Bool {
        state == .paused
    }

    /* True from the moment a recording starts being set up until it is finalized. */
    var isCaptureSessionActive: Bool {
        switch state {
        case .preparing, .recording, .paused, .stopping:
            return true
        case .idle, .saved, .uploading, .uploaded, .error:
            return false
        }
    }

    var isPointerOverCameraPreview: Bool {
        floatingCameraWindowController.containsPointer
    }

    var permissionsReady: Bool {
        cameraPermissionGranted && microphonePermissionGranted && screenPermissionGranted && !needsAppRestart
    }

    var canRequestScreenPermission: Bool {
        cameraPermissionGranted && microphonePermissionGranted
    }

    var selectedDisplay: SCDisplay? {
        guard let selectedDisplayID else { return availableDisplays.first }
        return availableDisplays.first { $0.displayID == selectedDisplayID } ?? availableDisplays.first
    }

    var selectedWindow: SCWindow? {
        guard let selectedWindowID else { return nil }
        return availableWindows.first { $0.windowID == selectedWindowID }
    }

    var selectedCamera: AVCaptureDevice? {
        guard let selectedCameraID else { return availableCameras.first }
        return availableCameras.first { $0.uniqueID == selectedCameraID } ?? availableCameras.first
    }

    var selectedMicrophone: AVCaptureDevice? {
        guard let selectedMicrophoneID else { return availableMicrophones.first }
        return availableMicrophones.first { $0.uniqueID == selectedMicrophoneID } ?? availableMicrophones.first
    }

    var selectedMicrophoneName: String {
        selectedMicrophone?.localizedName ?? "the selected microphone"
    }

    var hasSelectedArea: Bool {
        selectedAreaRect.width >= CaptureRegionGeometry.minimumSize &&
        selectedAreaRect.height >= CaptureRegionGeometry.minimumSize
    }

    var selectedAreaSummary: String {
        guard hasSelectedArea else {
            return "No area selected"
        }
        return "\(Int(selectedAreaRect.width)) × \(Int(selectedAreaRect.height))"
    }

    func currentRecordingTarget() -> RecordingCaptureTarget? {
        switch captureMode {
        case .display:
            guard let display = selectedDisplay else {
                state = .error("No display available")
                return nil
            }
            return .display(display)
        case .window:
            guard let window = selectedWindow else {
                state = .error("Select a window to record")
                return nil
            }
            guard let target = windowCaptureTarget(for: window) else {
                state = .error("Could not resolve the selected window's screen area")
                return nil
            }
            return target
        case .area:
            guard let display = selectedDisplay else {
                state = .error("No display available for the selected area")
                return nil
            }
            let screen = Self.screen(for: display.displayID)
            let scale = captureScale(for: display, screen: screen)
            let normalizedRect = clampedAreaRect(selectedAreaRect.standardized, for: display, scale: scale)
            guard normalizedRect.width >= 16, normalizedRect.height >= 16 else {
                state = .error("Selected area must be at least 16x16")
                return nil
            }
            return .area(display: display, rect: normalizedRect, scale: scale)
        }
    }

    func selectAreaVisually() {
        guard let display = selectedDisplay else {
            state = .error("No display available for area selection")
            return
        }

        guard let screen = Self.screen(for: display.displayID) else {
            state = .error("Could not find the selected display")
            return
        }

        let scale = captureScale(for: display, screen: screen)
        let normalizedRect = clampedAreaRect(selectedAreaRect.standardized, for: display, scale: scale)

        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isAreaSelectionActive = true
            self.captureRegionOutlineController.hide()
            self.areaSelectionWindowController.selectArea(
                on: screen,
                initialSourceRect: normalizedRect
            ) { [weak self] selectedRect in
                guard let self else { return }
                self.isAreaSelectionActive = false
                if let selectedRect {
                    self.selectedAreaRect = self.clampedAreaRect(selectedRect.standardized, for: display, scale: scale)
                } else {
                    self.updateCaptureRegionOutline()
                }
            }
        }
    }

    func setCaptureSelectionVisible(_ isVisible: Bool) {
        isCaptureSelectionVisible = isVisible
    }

    func prepare() async {
        await refreshPermissionStatusAsync()
        guard !shouldDiscardRefreshResult else { return }
        loadDevices()

        if permissionsReady {
            await loadDisplays()
            await loadWindows()
        } else {
            availableDisplays = []
            availableWindows = []
        }
    }

    func refreshPermissionStatus() {
        cameraPermissionGranted = cameraCapturer.hasCameraPermission()
        microphonePermissionGranted = cameraCapturer.hasMicrophonePermission()
        screenPermissionGranted = screenCapturer.hasScreenRecordingPermission()
        if !screenPermissionGranted {
            needsAppRestart = false
        }
    }

    /// Re-checks screen recording permission using a real ScreenCaptureKit probe
    /// instead of the potentially stale `CGPreflightScreenCaptureAccess`.
    func refreshPermissionStatusAsync() async {
        cameraPermissionGranted = cameraCapturer.hasCameraPermission()
        microphonePermissionGranted = cameraCapturer.hasMicrophonePermission()

        let probeResult = await screenCapturer.probeScreenRecordingPermission()
        guard !shouldDiscardRefreshResult else { return }
        screenPermissionGranted = probeResult

        if probeResult {
            needsAppRestart = false
        }
    }

    func requestCameraAndMicrophonePermissions() async {
        _ = await cameraCapturer.requestCameraPermission()
        _ = await cameraCapturer.requestMicrophonePermission()
        refreshPermissionStatus()
        loadDevices()
    }

    func beginScreenRecordingPermissionFlow() async {
        let screenWasGranted = screenPermissionGranted
        let didGrantImmediately = screenCapturer.requestScreenRecordingPermission()
        // Use the real probe to check if macOS has already applied the permission,
        // avoiding an unnecessary restart when the binary hasn't changed.
        await refreshPermissionStatusAsync()

        if screenPermissionGranted {
            needsAppRestart = false
        } else if !screenWasGranted && didGrantImmediately {
            // CGRequestScreenCaptureAccess returned true but the probe failed —
            // macOS likely needs an app restart to activate the permission.
            needsAppRestart = true
        }
    }

    func openScreenRecordingSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") else {
            return
        }
        needsAppRestart = true
        NSWorkspace.shared.open(url)
    }

    func quitApplication() {
        NSApp.terminate(nil)
    }

    func loadDisplays() async {
        guard screenPermissionGranted else {
            availableDisplays = []
            return
        }

        do {
            let displays = try await sourceProvider.getAvailableDisplays()
            guard !shouldDiscardRefreshResult else { return }
            availableDisplays = displays
            syncSelections()
            onDisplaysLoaded?()
        } catch {
            guard !shouldDiscardRefreshResult else { return }
            state = .error("Failed to load displays: \(error.localizedDescription)")
        }
    }

    func loadWindows() async {
        guard screenPermissionGranted else {
            availableWindows = []
            return
        }

        do {
            let windows = try await sourceProvider.getAvailableWindows()
            guard !shouldDiscardRefreshResult else { return }
            availableWindows = windows
            syncSelections()
        } catch {
            guard !shouldDiscardRefreshResult else { return }
            state = .error("Failed to load windows: \(error.localizedDescription)")
        }
    }

    /* A source or permission query can finish after the popover closed or a
       recording began. Publishing its result then would overwrite live state
       (a late failure would replace `.recording` with `.error` and strand the
       writer), so stale results are dropped. */
    private var shouldDiscardRefreshResult: Bool {
        Task.isCancelled || isCaptureSessionActive
    }

    func loadDevices() {
        availableCameras = CameraCapturer.availableCameras()
        availableMicrophones = CameraCapturer.availableMicrophones()
        syncSelections()
    }

    func showCameraPreview(for display: SCDisplay? = nil) async {
        guard !isRecording else { return }
        guard permissionsReady else { return }

        let granted = await cameraCapturer.requestPermissions()
        guard granted else {
            state = .error("Camera/microphone permissions denied")
            return
        }

        do {
            if !isCameraSessionReady(camera: selectedCamera, microphone: selectedMicrophone) {
                try restartCameraSession(
                    camera: selectedCamera,
                    microphone: selectedMicrophone,
                    includeCamera: true,
                    includeMicrophone: true
                )
            }

            let previewDisplayID = display?.displayID
            await MainActor.run {
                guard let displayFrame = (Self.screen(for: previewDisplayID) ?? Self.preferredScreen())?.frame else {
                    return
                }

                floatingCameraWindowController.onNormalizedCenterChanged = { [weak self] normalizedCenter in
                    self?.updateCameraOverlayPosition(normalizedCenter)
                }
                floatingCameraWindowController.show(
                    captureSession: cameraCapturer.session,
                    onDisplayFrame: displayFrame,
                    normalizedCenter: cameraOverlayPosition
                )
            }
        } catch {
            state = .error("Failed to show camera preview: \(error.localizedDescription)")
        }
    }

    func hideCameraPreview() {
        // Keep the session and bubble alive while a recording is being
        // prepared, running, or paused — the popover closing must not tear
        // down the capture pipeline mid-recording.
        guard state != .preparing, !isRecording, !isPaused else { return }
        previewRefreshTask?.cancel()
        previewRefreshTask = nil
        cameraCapturer.stopCapture(waitUntilStopped: true)
        Task { @MainActor in
            floatingCameraWindowController.hide()
        }
    }

    func startRecording(target: RecordingCaptureTarget) async {
        guard permissionsReady else {
            state = .error("Finish granting permissions before recording")
            return
        }

        state = .preparing
        durationTimer?.invalidate()
        durationTimer = nil
        recordingDuration = 0
        resetWriterState()
        resetRecordingAudioFeedback()
        compositor.reset()
        compositor.overlayNormalizedCenter = cameraOverlayPosition

        do {
            let targetDisplayID = target.displayID
            let hasRecordingScreen = await MainActor.run {
                (Self.screen(for: targetDisplayID) ?? Self.preferredScreen()) != nil
            }

            guard hasRecordingScreen else {
                await MainActor.run {
                    floatingCameraWindowController.hide()
                }
                state = .error("Could not find the selected recording screen")
                return
            }

            let granted = await cameraCapturer.requestPermissions()
            guard granted else {
                await MainActor.run {
                    floatingCameraWindowController.hide()
                }
                state = .error("Camera/microphone permissions denied")
                return
            }

            if !isCameraSessionReady(camera: selectedCamera, microphone: selectedMicrophone) {
                try restartCameraSession(
                    camera: selectedCamera,
                    microphone: selectedMicrophone,
                    includeCamera: true,
                    includeMicrophone: true
                )
            }

            // Run the mic check against the session that will actually record,
            // so it never needs to tear the session down and rebuild it.
            let microphoneReady = await runMicrophoneCheckIfNeeded()
            guard microphoneReady else {
                state = .error("No microphone signal detected. Run the mic check, verify the selected input, and try again.")
                return
            }

            // Setup output file
            let outputURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("loomclone-\(UUID().uuidString).mp4")

            // Setup AVAssetWriter
            let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
            // Place the moov atom at the front of the file so it can start
            // playing in a browser before the whole file is downloaded.
            writer.shouldOptimizeForNetworkUse = true

            let videoSettings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: target.width,
                AVVideoHeightKey: target.height,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: 6_000_000,
                    AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
                ]
            ]
            let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
            videoInput.expectsMediaDataInRealTime = true

            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 128_000
            ]
            let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            audioInput.expectsMediaDataInRealTime = true

            writer.add(videoInput)
            writer.add(audioInput)

            self.assetWriter = writer
            self.videoInput = videoInput
            self.audioInput = audioInput

            await MainActor.run {
                captureRegionOutlineController.hide()
            }

            // Wait for the camera to actually deliver a frame before the screen
            // session clock starts. If the popover was closed the camera session
            // was torn down, and a cold restart delivers nothing for the first
            // second or two — which is why the bubble "hides and reappears" at
            // record start and then rides behind for the whole take. Warming it
            // up first means the first composited frame already has a fresh
            // bubble instead of a stale one.
            await awaitFirstCameraFrame(timeout: 1.5)

            // Start screen capture
            try await screenCapturer.startCapture(target: target, captureSystemAudio: false)

            // Start the camera session synchronously so startRunning()
            // completes before the preview layer connects to it.
            cameraCapturer.startCapture(waitUntilRunning: true)

            await MainActor.run {
                recordingAudioStatus = .waiting("Waiting for microphone audio from \(selectedMicrophoneName)...")
            }

            await MainActor.run {
                guard let displayFrame = (Self.screen(for: targetDisplayID) ?? Self.preferredScreen())?.frame else {
                    floatingCameraWindowController.hide()
                    state = .error("Could not find the selected recording screen")
                    return
                }

                floatingCameraWindowController.onNormalizedCenterChanged = { [weak self] normalizedCenter in
                    self?.updateCameraOverlayPosition(normalizedCenter)
                }
                floatingCameraWindowController.show(
                    captureSession: cameraCapturer.session,
                    onDisplayFrame: displayFrame,
                    normalizedCenter: cameraOverlayPosition
                )
            }

            // Start duration timer
            startTime = Date()
            let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
                guard let self, let startTime = self.startTime else { return }
                self.recordingDuration = Date().timeIntervalSince(startTime)
            }
            RunLoop.main.add(timer, forMode: .common)
            durationTimer = timer

            state = .recording
        } catch {
            await MainActor.run {
                floatingCameraWindowController.hide()
            }
            state = .error("Failed to start recording: \(error.localizedDescription)")
        }
    }

    func stopRecording() async {
        guard state == .recording || state == .paused else { return }
        state = .stopping

        durationTimer?.invalidate()
        durationTimer = nil
        await MainActor.run {
            floatingCameraWindowController.hide()
        }

        // Stop the screen first: its stream takes over a second to wind down
        // and keeps delivering frames, which would extend the video track past
        // the end of the audio if the mic were stopped first.
        try? await screenCapturer.stopCapture()
        cameraCapturer.stopCapture()

        // Finalize the asset writer
        guard let writer = assetWriter else {
            state = .error("No active writer")
            return
        }

        let writerBox = SendableAssetWriter(writer: writer)
        let outputURL = writer.outputURL

        await withCheckedContinuation { continuation in
            writerQueue.async { [writerBox] in
                let writer = writerBox.writer

                // Finalize only a writer that is actually writing. Calling
                // markAsFinished/cancelWriting on a writer in .unknown state
                // throws an ObjC exception and takes the app down.
                guard self.sessionStarted, writer.status == .writing else {
                    avSyncLog("stop: not finalizing (sessionStarted=\(self.sessionStarted), writer status \(writer.status.rawValue), error: \(writer.error.map(String.init(describing:)) ?? "none"))")
                    if writer.status == .writing {
                        writer.cancelWriting()
                    }
                    DispatchQueue.main.async {
                        self.state = .error("Recording failed: \(writer.error?.localizedDescription ?? "no screen frames were captured")")
                    }
                    continuation.resume()
                    return
                }

                if let input = self.audioInput {
                    self.drainQueuedAudioSamples(into: input)
                }
                avSyncLog(String(format: "stop: mic audio received %.3fs, appended %.3fs (silence-filled %.3fs across %d gaps), still queued %d buffers",
                                      self.micSecondsReceived,
                                      self.micSecondsAppended,
                                      self.micSecondsFilled,
                                      self.micGapCount,
                                      self.queuedAudioSamples.count))
                if self.overlayLagCount > 0 {
                    avSyncLog(String(format: "stop: camera overlay staleness avg %.3fs, max %.3fs over %d composited frames",
                                          self.overlayLagSum / Double(self.overlayLagCount),
                                          self.overlayLagMax,
                                          self.overlayLagCount))
                }
                let drops = self.cameraDropsByReason.isEmpty
                    ? "none"
                    : self.cameraDropsByReason.map { "\($0.key)=\($0.value)" }.joined(separator: ", ")
                avSyncLog(String(format: "stop: camera frames delivered %d, max inter-arrival gap %.3fs, drops: %@",
                                      self.cameraFramesDelivered,
                                      self.cameraMaxArrivalGap,
                                      drops))
                if self.cameraFramesDelivered > 0 {
                    avSyncLog(String(format: "stop: camera PTS skew (arrival - PTS) avg %.3fs, max %.3fs",
                                          self.cameraPTSSkewSum / Double(self.cameraFramesDelivered),
                                          self.cameraPTSSkewMax))
                }
                if self.cameraWarmupFrameCount > 0 {
                    avSyncLog(String(format: "stop: camera PTS skew in first 3s: avg %.3fs, max %.3fs over %d frames",
                                          self.cameraWarmupSkewSum / Double(self.cameraWarmupFrameCount),
                                          self.cameraWarmupSkewMax,
                                          self.cameraWarmupFrameCount))
                }

                self.videoInput?.markAsFinished()
                self.audioInput?.markAsFinished()

                writer.finishWriting { [writerBox] in
                    let writer = writerBox.writer
                    if writer.status == .completed {
                        DispatchQueue.main.async {
                            self.state = .saved(outputURL)
                        }
                    } else {
                        DispatchQueue.main.async {
                            self.state = .error("Failed to save: \(writer.error?.localizedDescription ?? "unknown")")
                        }
                    }
                    continuation.resume()
                }
            }
        }

        // Cleanup
        await validateSavedRecordingAudio(at: outputURL)
        assetWriter = nil
        videoInput = nil
        audioInput = nil
        resetWriterState()
        compositor.reset()
    }

    func pauseRecording() {
        guard state == .recording else { return }
        state = .paused
        durationTimer?.invalidate()
        durationTimer = nil
        pausedWallTime = recordingDuration
        lastPauseStart = CMClockGetTime(CMClockGetHostTimeClock())
    }

    func resumeRecording() {
        guard state == .paused else { return }

        if let pauseStart = lastPauseStart {
            let now = CMClockGetTime(CMClockGetHostTimeClock())
            let gap = CMTimeSubtract(now, pauseStart)
            pauseOffset = CMTimeAdd(pauseOffset, gap)
            lastPauseStart = nil
        }

        let savedWallTime = pausedWallTime
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            guard let startTime = self.startTime else { return }
            let totalElapsed = Date().timeIntervalSince(startTime)
            let totalPausedSeconds = CMTimeGetSeconds(self.pauseOffset)
            self.recordingDuration = max(savedWallTime, totalElapsed - totalPausedSeconds)
        }
        RunLoop.main.add(timer, forMode: .common)
        durationTimer = timer

        state = .recording
    }

    func uploadRecording(fileURL: URL, title: String? = nil, description: String? = nil, transcript: RecordingTranscript? = nil, defaultPlaybackSpeed: Float? = nil) async {
        state = .uploading
        uploadProgress = 0

        do {
            let s3URL = try await uploader.upload(fileURL: fileURL) { [weak self] progress in
                DispatchQueue.main.async {
                    self?.uploadProgress = progress
                }
            }

            print("[Upload] S3 upload complete. URL: \(s3URL)")

            let recordingTitle = title ?? fileURL.deletingPathExtension().lastPathComponent
            let settings = AWSSettingsStorage.load()
            print("[Upload] API Base URL: '\(settings.apiBaseURL)', API Key present: \(!settings.apiKey.isEmpty)")

            do {
                let shareableURL = try await apiClient.createRecording(
                    title: recordingTitle,
                    s3URL: s3URL,
                    description: description,
                    transcript: transcript,
                    defaultPlaybackSpeed: defaultPlaybackSpeed
                )
                print("[Upload] API success. Shareable URL: \(shareableURL)")
                state = .uploaded(shareableURL)
            } catch {
                print("[Upload] API call failed: \(error)")
                state = .error("Upload failed: \(error.localizedDescription)")
            }
        } catch {
            state = .error("Upload failed: \(error.localizedDescription)")
        }
    }

    func reset() {
        state = .idle
        recordingDuration = 0
        uploadProgress = 0
        invalidateMicrophoneCheck()
        resetRecordingAudioFeedback()
        refreshPermissionStatus()
        resetWriterState()
        compositor.reset()
        hideCameraPreview()
    }

    func runMicrophoneCheckManually() async {
        _ = await runMicrophoneCheck(force: true, keepSessionRunningOnSuccess: false)
    }

    // MARK: - Sample buffer handlers

    private func handleScreenFrame(_ sampleBuffer: CMSampleBuffer) {
        writerQueue.async { [weak self] in
            guard let self,
                  let writer = self.assetWriter,
                  let input = self.videoInput else { return }

            guard writer.status != .failed, writer.status != .cancelled else { return }

            if self.state == .paused { return }

            if !self.sessionStarted {
                // Arm the camera gate on the first screen frame: capture the
                // camera frame counter now, then require a *newer* frame before
                // the writer session begins. Starting the screen stream can
                // stall an already-running camera for a couple of seconds;
                // compositing screen frames during that window would pair live
                // screen content with a frozen bubble. Dropping those frames
                // means the recording begins cleanly, in sync, with a live
                // bubble — at the cost of trimming the stalled opening.
                if !self.cameraGateArmed {
                    self.cameraGateArmed = true
                    self.cameraGateFrameThreshold = self.compositor.cameraFrameCounter
                    self.cameraGateStart = Date()
                    self.cameraGateDeadline = Date().addingTimeInterval(4.0)
                }

                guard self.cameraReadyForSession else { return }

                self.pendingScreenSamples.append(sampleBuffer)
                self.tryStartSessionIfReady(writer: writer)
                return
            }

            self.appendScreenSample(sampleBuffer, writer: writer, input: input)
        }
    }

    private func handleSystemAudio(_ sampleBuffer: CMSampleBuffer) {
        _ = sampleBuffer
    }

    private func handleMicAudio(_ sampleBuffer: CMSampleBuffer) {
        // Keep the capture delegate callback as fast as possible: a slow
        // delegate makes AVCaptureAudioDataOutput drop buffers at the source.
        monitoringQueue.async { [weak self] in
            self?.updateMicrophoneMonitoring(with: sampleBuffer)
        }
        handleAudioSample(sampleBuffer)
    }

    private func handleAudioSample(_ sampleBuffer: CMSampleBuffer) {
        let arrivalTime = CMClockGetTime(CMClockGetHostTimeClock())
        writerQueue.async { [weak self] in
            guard let self,
                  let writer = self.assetWriter,
                  let input = self.audioInput else { return }

            guard writer.status != .failed, writer.status != .cancelled else { return }

            if self.state == .paused { return }

            self.micSecondsReceived += CMSampleBufferGetDuration(sampleBuffer).seconds

            // Hold audio until the skew decision is made: corrections apply at
            // append time, so appending earlier samples uncorrected would leave
            // them mis-timed and create a discontinuity at the decision point.
            if self.micClockOffset == nil {
                self.updateMicClockOffsetMeasurement(for: sampleBuffer, arrivalTime: arrivalTime)
                guard self.micClockOffset != nil else {
                    self.samplesAwaitingSkewDecision.append(sampleBuffer)
                    return
                }

                let deferred = self.samplesAwaitingSkewDecision
                self.samplesAwaitingSkewDecision.removeAll()
                for sample in deferred {
                    self.routeAudioSample(sample, writer: writer, input: input)
                }
            }

            self.routeAudioSample(sampleBuffer, writer: writer, input: input)
        }
    }

    private func routeAudioSample(_ sampleBuffer: CMSampleBuffer, writer: AVAssetWriter, input: AVAssetWriterInput) {
        if !sessionStarted {
            pendingAudioSamples.append(sampleBuffer)
            tryStartSessionIfReady(writer: writer)
            return
        }

        appendAudioSample(sampleBuffer, writer: writer, input: input)
    }

    /// True once the camera has delivered a frame after the gate was armed (the
    /// screen stream started), or once the gate deadline passes so a camera that
    /// never resumes can't block the recording forever.
    private var cameraReadyForSession: Bool {
        guard cameraGateArmed else { return true }
        if compositor.cameraFrameCounter > cameraGateFrameThreshold { return true }
        if let deadline = cameraGateDeadline, Date() >= deadline { return true }
        return false
    }

    private func tryStartSessionIfReady(writer: AVAssetWriter) {
        guard !sessionStarted else { return }
        guard let firstScreen = pendingScreenSamples.first else {
            return
        }

        if let gateStart = cameraGateStart {
            let held = Date().timeIntervalSince(gateStart)
            let resumed = compositor.cameraFrameCounter > cameraGateFrameThreshold
            avSyncLog(String(format: "camera gate: held session start %.3fs after screen capture start (%@)",
                                  held,
                                  resumed ? "camera resumed" : "deadline reached, starting without a fresh frame"))
        }

        let screenPTS = CMSampleBufferGetPresentationTimeStamp(firstScreen)

        guard writer.startWriting() else { return }
        writer.startSession(atSourceTime: screenPTS)
        sessionStarted = true
        sessionStartTime = screenPTS

        avSyncLog(String(format: "session started at screen PTS %.3fs (host clock %.3fs, pending screen=%d audio=%d, camera \"%@\", mic \"%@\")",
                              screenPTS.seconds,
                              CMClockGetTime(CMClockGetHostTimeClock()).seconds,
                              pendingScreenSamples.count,
                              pendingAudioSamples.count,
                              selectedCamera?.localizedName ?? "none",
                              selectedMicrophone?.localizedName ?? "none"))

        flushPendingSamples(writer: writer)
    }

    private func flushPendingSamples(writer: AVAssetWriter) {
        guard sessionStarted else { return }

        let bufferedSamples =
            pendingScreenSamples.map { (kind: BufferedSampleKind.screen, sample: $0) } +
            pendingAudioSamples.map { (kind: BufferedSampleKind.audio, sample: $0) }

        pendingScreenSamples.removeAll()
        pendingAudioSamples.removeAll()

        for buffered in bufferedSamples.sorted(by: {
            CMSampleBufferGetPresentationTimeStamp($0.sample) < CMSampleBufferGetPresentationTimeStamp($1.sample)
        }) {
            switch buffered.kind {
            case .screen:
                guard let input = videoInput else { continue }
                appendScreenSample(buffered.sample, writer: writer, input: input)
            case .audio:
                guard let input = audioInput else { continue }
                appendAudioSample(buffered.sample, writer: writer, input: input)
            }
        }
    }

    private func appendScreenSample(_ sampleBuffer: CMSampleBuffer, writer: AVAssetWriter, input: AVAssetWriterInput) {
        guard writer.status == .writing, input.isReadyForMoreMediaData else { return }

        if let cameraPTS = compositor.latestCameraPTS {
            let lag = CMTimeSubtract(CMSampleBufferGetPresentationTimeStamp(sampleBuffer), cameraPTS).seconds
            overlayLagSum += lag
            overlayLagMax = max(overlayLagMax, lag)
            overlayLagCount += 1
        }

        if let composited = compositor.compositeFrame(
            sampleBuffer,
            width: screenCapturer.width,
            height: screenCapturer.height
        ) {
            let adjusted = adjustForPauseOffset(composited) ?? composited
            input.append(adjusted)
        }
    }

    private func appendAudioSample(_ sampleBuffer: CMSampleBuffer, writer: AVAssetWriter, input: AVAssetWriterInput) {
        guard writer.status == .writing else { return }

        // Correct mic streams whose PTS are skewed from the host clock
        // (common with Bluetooth/Continuity inputs), then align with pauses.
        var adjusted = sampleBuffer
        if let micClockOffset, micClockOffset != .zero {
            adjusted = retimed(adjusted, offsetBy: micClockOffset) ?? adjusted
        }
        adjusted = adjustForPauseOffset(adjusted) ?? adjusted

        // Flaky sources (Bluetooth dropouts, capture-side drops) deliver less
        // audio than wall time. The AAC encoder collapses those gaps, shifting
        // the rest of the track earlier, so fill any hole with silence to keep
        // the timeline honest.
        let pts = CMSampleBufferGetPresentationTimeStamp(adjusted)

        // Drop audio captured entirely before the session start. When the
        // camera gate holds the session start to wait for the camera to resume,
        // mic audio keeps flowing and buffers; writing that pre-roll would make
        // the audio track lead the video by the full hold duration. Trimming it
        // keeps audio and video starting together.
        if let sessionStartTime,
           CMTimeCompare(CMTimeAdd(pts, CMSampleBufferGetDuration(adjusted)), sessionStartTime) <= 0 {
            return
        }

        if let nextExpectedAudioPTS {
            let gap = CMTimeSubtract(pts, nextExpectedAudioPTS)
            if gap.seconds > 0.01, gap.seconds < 30 {
                // Fill in ~1s chunks so a long dropout never allocates one
                // giant buffer.
                var fillPTS = nextExpectedAudioPTS
                var remaining = gap.seconds
                while remaining > 0.001 {
                    let chunk = CMTime(seconds: min(remaining, 1.0), preferredTimescale: 48_000)
                    guard let silence = Self.silenceBuffer(matching: adjusted, at: fillPTS, duration: chunk) else { break }
                    queuedAudioSamples.append(silence)
                    let filled = CMSampleBufferGetDuration(silence)
                    micSecondsFilled += filled.seconds
                    fillPTS = CMTimeAdd(fillPTS, filled)
                    remaining -= filled.seconds
                }
                micGapCount += 1
            }
        }
        nextExpectedAudioPTS = CMTimeAdd(pts, CMSampleBufferGetDuration(adjusted))

        // Never drop mic buffers: queue while the input is busy and drain in
        // order once it is ready.
        queuedAudioSamples.append(adjusted)
        drainQueuedAudioSamples(into: input)
    }

    private func drainQueuedAudioSamples(into input: AVAssetWriterInput) {
        while let sample = queuedAudioSamples.first, input.isReadyForMoreMediaData {
            queuedAudioSamples.removeFirst()

            if !hasWrittenAudioSamples, let sessionStartTime {
                let offset = CMTimeSubtract(CMSampleBufferGetPresentationTimeStamp(sample), sessionStartTime)
                avSyncLog(String(format: "first audio sample offset vs session start: %+.3fs", offset.seconds))
            }

            guard input.append(sample) else {
                avSyncLog("audio append failed: \(assetWriter?.error.map(String.init(describing:)) ?? "unknown error")")
                return
            }

            // Guard against buffers that report an invalid/NaN duration so a
            // single bad sample can't poison the appended-seconds accounting.
            let appendedDuration = CMSampleBufferGetDuration(sample).seconds
            if appendedDuration.isFinite {
                micSecondsAppended += appendedDuration
            }

            if !hasWrittenAudioSamples {
                hasWrittenAudioSamples = true
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.recordingAudioStatus = .live("Recording microphone audio from \(self.selectedMicrophoneName).")
                }
            }
        }
    }

    /// Mic PTS should track the host clock (screen frames do). Bluetooth and
    /// Continuity inputs can deliver PTS anchored seconds in the past, which
    /// shifts the audio track relative to video. Measure skew against arrival
    /// time over the first several buffers — using the minimum, since delivery
    /// delay only ever adds latency, and a single late first buffer must not
    /// mis-retime the whole recording — then correct the stream when the skew
    /// exceeds what plausible delivery latency can explain.
    private func updateMicClockOffsetMeasurement(for sampleBuffer: CMSampleBuffer, arrivalTime: CMTime) {
        let maximumPlausibleLatency = 0.5
        let decisionSampleCount = 10

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let duration = CMSampleBufferGetDuration(sampleBuffer)
        let bufferEnd = duration.isValid ? CMTimeAdd(pts, duration) : pts
        let skew = CMTimeSubtract(arrivalTime, bufferEnd)

        if minimumMicSkew == nil || abs(skew.seconds) < abs(minimumMicSkew!.seconds) {
            minimumMicSkew = skew
        }
        micSkewSampleCount += 1
        guard micSkewSampleCount >= decisionSampleCount, let decidedSkew = minimumMicSkew else { return }

        if abs(decidedSkew.seconds) > maximumPlausibleLatency {
            avSyncLog(String(format: "mic PTS skew vs host clock: %+.3fs over %d buffers (correcting audio timestamps)",
                             decidedSkew.seconds, micSkewSampleCount))
            micClockOffset = decidedSkew
        } else {
            avSyncLog(String(format: "mic PTS skew vs host clock: %+.3fs over %d buffers (within tolerance, no correction)",
                             decidedSkew.seconds, micSkewSampleCount))
            micClockOffset = .zero
        }
    }

    /// Builds a silent PCM buffer matching the source format, used to plug
    /// holes left by mic dropouts so the audio timeline keeps real-time pacing.
    private static func silenceBuffer(matching sample: CMSampleBuffer, at pts: CMTime, duration: CMTime) -> CMSampleBuffer? {
        guard let formatDescription = CMSampleBufferGetFormatDescription(sample),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(formatDescription)?.pointee,
              asbd.mFormatID == kAudioFormatLinearPCM,
              asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0,
              asbd.mBytesPerFrame > 0,
              asbd.mSampleRate > 0 else {
            avSyncLog("cannot fill audio gap: source is not interleaved PCM")
            return nil
        }

        let frames = Int((duration.seconds * asbd.mSampleRate).rounded())
        guard frames > 0 else { return nil }

        let byteCount = frames * Int(asbd.mBytesPerFrame)
        var blockBuffer: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: byteCount,
            blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
            dataLength: byteCount, flags: 0, blockBufferOut: &blockBuffer
        ) == noErr, let blockBuffer,
        CMBlockBufferFillDataBytes(
            with: 0, blockBuffer: blockBuffer, offsetIntoDestination: 0, dataLength: byteCount
        ) == noErr else {
            return nil
        }

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: CMTimeScale(asbd.mSampleRate)),
            presentationTimeStamp: pts,
            decodeTimeStamp: .invalid
        )
        var silence: CMSampleBuffer?
        guard CMSampleBufferCreate(
            allocator: kCFAllocatorDefault, dataBuffer: blockBuffer, dataReady: true,
            makeDataReadyCallback: nil, refcon: nil, formatDescription: formatDescription,
            sampleCount: frames, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &silence
        ) == noErr else {
            return nil
        }
        return silence
    }

    private func retimed(_ sampleBuffer: CMSampleBuffer, offsetBy offset: CMTime) -> CMSampleBuffer? {
        let sampleCount = CMSampleBufferGetNumSamples(sampleBuffer)
        guard sampleCount > 0 else { return sampleBuffer }

        var timingInfo = Array(
            repeating: CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .invalid, decodeTimeStamp: .invalid),
            count: sampleCount
        )

        let status = CMSampleBufferGetSampleTimingInfoArray(
            sampleBuffer,
            entryCount: sampleCount,
            arrayToFill: &timingInfo,
            entriesNeededOut: nil
        )

        guard status == noErr else { return sampleBuffer }

        let updatedTiming = timingInfo.map { info in
            CMSampleTimingInfo(
                duration: info.duration,
                presentationTimeStamp: CMTimeAdd(info.presentationTimeStamp, offset),
                decodeTimeStamp: info.decodeTimeStamp.isValid ? CMTimeAdd(info.decodeTimeStamp, offset) : info.decodeTimeStamp
            )
        }

        var adjustedSampleBuffer: CMSampleBuffer?
        let copyStatus = CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault,
            sampleBuffer: sampleBuffer,
            sampleTimingEntryCount: updatedTiming.count,
            sampleTimingArray: updatedTiming,
            sampleBufferOut: &adjustedSampleBuffer
        )

        guard copyStatus == noErr else { return sampleBuffer }
        return adjustedSampleBuffer
    }

    private func adjustForPauseOffset(_ sampleBuffer: CMSampleBuffer) -> CMSampleBuffer? {
        guard pauseOffset != .zero else { return sampleBuffer }
        return retimed(sampleBuffer, offsetBy: CMTimeSubtract(.zero, pauseOffset))
    }

    private func resetWriterState() {
        sessionStarted = false
        sessionStartTime = nil
        cameraGateArmed = false
        cameraGateFrameThreshold = 0
        cameraGateStart = nil
        cameraGateDeadline = nil
        micClockOffset = nil
        minimumMicSkew = nil
        micSkewSampleCount = 0
        pendingScreenSamples.removeAll()
        pendingAudioSamples.removeAll()
        queuedAudioSamples.removeAll()
        samplesAwaitingSkewDecision.removeAll()
        nextExpectedAudioPTS = nil
        micSecondsReceived = 0
        micSecondsAppended = 0
        micSecondsFilled = 0
        micGapCount = 0
        overlayLagSum = 0
        overlayLagMax = 0
        overlayLagCount = 0
        cameraFramesDelivered = 0
        cameraMaxArrivalGap = 0
        lastCameraArrival = nil
        cameraDropsByReason = [:]
        cameraPTSSkewSum = 0
        cameraPTSSkewMax = 0
        cameraWarmupSkewSum = 0
        cameraWarmupSkewMax = 0
        cameraWarmupFrameCount = 0
        firstCameraArrivalAfterStartLogged = false
        hasWrittenAudioSamples = false
        pauseOffset = .zero
        lastPauseStart = nil
        pausedWallTime = 0
    }

    private func configureCaptureCallbacks() {
        screenCapturer.onScreenFrame = { [weak self] sampleBuffer in
            self?.handleScreenFrame(sampleBuffer)
        }
        screenCapturer.onSystemAudio = { [weak self] sampleBuffer in
            self?.handleSystemAudio(sampleBuffer)
        }
        cameraCapturer.onCameraFrame = { [weak self] sampleBuffer in
            guard let self else { return }
            self.compositor.updateCameraFrame(sampleBuffer)

            let arrival = CMClockGetTime(CMClockGetHostTimeClock())
            let ptsSkew = CMTimeSubtract(arrival, CMSampleBufferGetPresentationTimeStamp(sampleBuffer)).seconds
            self.writerQueue.async {
                guard self.assetWriter != nil else { return }
                self.cameraFramesDelivered += 1
                if let last = self.lastCameraArrival {
                    self.cameraMaxArrivalGap = max(self.cameraMaxArrivalGap, CMTimeSubtract(arrival, last).seconds)
                }
                self.lastCameraArrival = arrival
                self.cameraPTSSkewSum += ptsSkew
                self.cameraPTSSkewMax = max(self.cameraPTSSkewMax, ptsSkew)

                // Split the skew into a warm-up window (first 3s after the
                // session clock starts) versus steady state, so the log tells
                // us whether a lagging bubble is a cold-start artifact or a
                // camera that runs chronically behind the sensor.
                if !self.firstCameraArrivalAfterStartLogged, let start = self.sessionStartTime {
                    self.firstCameraArrivalAfterStartLogged = true
                    avSyncLog(String(format: "first camera frame after session start: %+.3fs",
                                          CMTimeSubtract(arrival, start).seconds))
                }
                let withinWarmup = self.sessionStartTime.map { CMTimeSubtract(arrival, $0).seconds <= 3.0 } ?? true
                if withinWarmup {
                    self.cameraWarmupSkewSum += ptsSkew
                    self.cameraWarmupSkewMax = max(self.cameraWarmupSkewMax, ptsSkew)
                    self.cameraWarmupFrameCount += 1
                }
            }
        }
        cameraCapturer.onCameraFrameDropped = { [weak self] reason in
            guard let self else { return }
            self.writerQueue.async {
                guard self.assetWriter != nil else { return }
                self.cameraDropsByReason[reason, default: 0] += 1
            }
        }
        cameraCapturer.onMicAudio = { [weak self] sampleBuffer in
            self?.handleMicAudio(sampleBuffer)
        }
    }

    private func runMicrophoneCheckIfNeeded() async -> Bool {
        if let lastVerifiedMicrophoneSignalAt,
           Date().timeIntervalSince(lastVerifiedMicrophoneSignalAt) < 30 {
            return true
        }

        return await runMicrophoneCheck(force: false, keepSessionRunningOnSuccess: true)
    }

    private func runMicrophoneCheck(force: Bool, keepSessionRunningOnSuccess: Bool) async -> Bool {
        if isRunningMicrophoneCheck {
            return false
        }

        if !force,
           let lastVerifiedMicrophoneSignalAt,
           Date().timeIntervalSince(lastVerifiedMicrophoneSignalAt) < 30 {
            return true
        }

        let granted = await cameraCapturer.requestMicrophonePermission()
        guard granted else {
            await MainActor.run {
                microphoneCheckState = .failed("Microphone permission is required.")
                microphoneLevel = 0
            }
            return false
        }

        isRunningMicrophoneCheck = true
        await MainActor.run {
            microphoneCheckState = .checking
            microphoneLevel = 0
        }

        do {
            let sessionAlreadyHasMic = isMicrophoneSessionReady(microphone: selectedMicrophone)

            if !sessionAlreadyHasMic {
                try restartCameraSession(
                    microphone: selectedMicrophone,
                    includeCamera: false,
                    includeMicrophone: true
                )
            }

            let timeoutAt = Date().addingTimeInterval(3)
            var detected = false

            while Date() < timeoutAt {
                if let lastVerifiedMicrophoneSignalAt,
                   Date().timeIntervalSince(lastVerifiedMicrophoneSignalAt) < 1.5 {
                    detected = true
                    break
                }

                try? await Task.sleep(for: .milliseconds(100))
            }

            if !keepSessionRunningOnSuccess && !isRecording && !sessionAlreadyHasMic {
                cameraCapturer.stopCapture(waitUntilStopped: true)
            }

            let didDetect = detected
            await MainActor.run {
                microphoneCheckState = didDetect
                    ? .ready
                    : .failed("We couldn't hear this microphone. Speak a bit louder or choose another input, then test again.")
                if !didDetect {
                    microphoneLevel = 0
                }
            }

            isRunningMicrophoneCheck = false
            await MainActor.run { restorePreviewIfVisible() }
            return didDetect
        } catch {
            if !isRecording {
                cameraCapturer.stopCapture(waitUntilStopped: true)
            }

            await MainActor.run {
                microphoneCheckState = .failed("Mic check failed: \(error.localizedDescription)")
                microphoneLevel = 0
            }
            isRunningMicrophoneCheck = false
            await MainActor.run { restorePreviewIfVisible() }
            return false
        }
    }

    private func updateMicrophoneMonitoring(with sampleBuffer: CMSampleBuffer) {
        guard let level = audioLevel(from: sampleBuffer) else { return }

        let detectionThreshold = 0.006
        if level >= detectionThreshold {
            lastVerifiedMicrophoneSignalAt = Date()
        }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }

            let normalizedLevel = self.normalizedDisplayLevel(from: level)
            self.microphoneLevel = self.smoothedMeterLevel(current: self.microphoneLevel, incoming: normalizedLevel)

            if self.assetWriter != nil {
                self.recordingAudioLevel = self.smoothedMeterLevel(
                    current: self.recordingAudioLevel,
                    incoming: normalizedLevel
                )
                if level >= detectionThreshold {
                    self.recordingAudioStatus = .live("Recording microphone audio from \(self.selectedMicrophoneName).")
                }
            }
        }
    }

    private func audioLevel(from sampleBuffer: CMSampleBuffer) -> Double? {
        guard let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer),
              let streamDescription = CMAudioFormatDescriptionGetStreamBasicDescription(formatDescription) else {
            return nil
        }

        let asbd = streamDescription.pointee
        let bufferCount = max(Int(asbd.mChannelsPerFrame), 1)
        let audioBufferListSize = MemoryLayout<AudioBufferList>.size +
            max(bufferCount - 1, 0) * MemoryLayout<AudioBuffer>.stride

        let audioBufferListStorage = UnsafeMutableRawPointer.allocate(
            byteCount: audioBufferListSize,
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { audioBufferListStorage.deallocate() }

        let audioBufferListPointer = audioBufferListStorage.bindMemory(to: AudioBufferList.self, capacity: 1)
        var blockBuffer: CMBlockBuffer?
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: audioBufferListPointer,
            bufferListSize: audioBufferListSize,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBuffer
        )

        guard status == noErr else {
            return nil
        }

        let formatFlags = asbd.mFormatFlags
        let isFloat = (formatFlags & kAudioFormatFlagIsFloat) != 0

        if isFloat && asbd.mBitsPerChannel == 32 {
            return rmsLevel(
                from: UnsafeMutableAudioBufferListPointer(audioBufferListPointer),
                sampleType: Float.self
            ) { Double($0) }
        }

        if asbd.mBitsPerChannel == 16 {
            return rmsLevel(
                from: UnsafeMutableAudioBufferListPointer(audioBufferListPointer),
                sampleType: Int16.self
            ) { Double($0) / Double(Int16.max) }
        }

        return nil
    }

    private func rmsLevel<Sample>(
        from audioBuffers: UnsafeMutableAudioBufferListPointer,
        sampleType: Sample.Type,
        transform: (Sample) -> Double
    ) -> Double? {
        var totalSquare = 0.0
        var totalSamples = 0

        for audioBuffer in audioBuffers {
            guard let data = audioBuffer.mData else { continue }

            let sampleCount = Int(audioBuffer.mDataByteSize) / MemoryLayout<Sample>.stride
            guard sampleCount > 0 else { continue }

            let pointer = data.bindMemory(to: Sample.self, capacity: sampleCount)
            let samples = UnsafeBufferPointer(start: pointer, count: sampleCount)

            for sample in samples {
                let value = transform(sample)
                totalSquare += value * value
            }
            totalSamples += sampleCount
        }

        guard totalSamples > 0 else { return nil }
        return sqrt(totalSquare / Double(totalSamples))
    }

    private func rmsLevel(_ samples: [Float]) -> Double {
        guard !samples.isEmpty else { return 0 }
        let meanSquare = samples.reduce(0.0) { partial, sample in
            let value = Double(sample)
            return partial + (value * value)
        } / Double(samples.count)
        return sqrt(meanSquare)
    }

    private func rmsLevel(_ samples: [Double]) -> Double {
        guard !samples.isEmpty else { return 0 }
        let meanSquare = samples.reduce(0.0) { partial, sample in
            partial + (sample * sample)
        } / Double(samples.count)
        return sqrt(meanSquare)
    }

    private func updateCameraOverlayPosition(_ normalizedCenter: CGPoint) {
        let clampedCenter = CGPoint(
            x: min(max(normalizedCenter.x, 0), 1),
            y: min(max(normalizedCenter.y, 0), 1)
        )
        cameraOverlayPosition = clampedCenter
        compositor.overlayNormalizedCenter = clampedCenter
    }

    private static func screen(for displayID: CGDirectDisplayID?) -> NSScreen? {
        guard let displayID else { return nil }

        return NSScreen.screens.first { screen in
            guard let screenNumber = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                return false
            }
            return screenNumber.uint32Value == displayID
        }
    }

    private static func preferredScreen() -> NSScreen? {
        if let mainScreen = NSScreen.main {
            return mainScreen
        }

        if let firstDisplay = NSScreen.screens.first {
            return firstDisplay
        }

        return nil
    }

    private func refreshPreviewCaptureDevicesIfNeeded() {
        guard permissionsReady, !isRecording, !isRunningMicrophoneCheck else { return }

        if floatingCameraWindowController.isVisible {
            restorePreviewIfVisible()
            return
        }

        do {
            try restartCameraSession(
                camera: selectedCamera,
                microphone: selectedMicrophone,
                includeCamera: true,
                includeMicrophone: true
            )
        } catch {
            state = .error("Failed to switch capture device: \(error.localizedDescription)")
        }
    }

    private func observeCaptureDeviceChanges() {
        let notificationCenter = NotificationCenter.default
        let notifications: [Notification.Name] = [
            AVCaptureDevice.wasConnectedNotification,
            AVCaptureDevice.wasDisconnectedNotification
        ]

        deviceObserverTokens = notifications.map { name in
            notificationCenter.addObserver(
                forName: name,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.captureDevicesDidChange()
            }
        }
    }

    private func captureDevicesDidChange() {
        loadDevices()
        restorePreviewIfVisible()
    }

    private func restorePreviewIfVisible() {
        guard permissionsReady, state != .preparing, !isRecording, !isRunningMicrophoneCheck,
              floatingCameraWindowController.isVisible else {
            return
        }

        previewRefreshTask?.cancel()
        previewRefreshTask = Task { [weak self] in
            guard let self else { return }
            await self.showCameraPreview(for: self.selectedDisplay)
        }
    }

    private func syncSelections() {
        if selectedDisplayID == nil || !availableDisplays.contains(where: { $0.displayID == selectedDisplayID }) {
            selectedDisplayID = availableDisplays.first?.displayID
        }
        if selectedWindowID == nil || !availableWindows.contains(where: { $0.windowID == selectedWindowID }) {
            selectedWindowID = nil
        }
        if selectedCameraID == nil || !availableCameras.contains(where: { $0.uniqueID == selectedCameraID }) {
            selectedCameraID = availableCameras.first?.uniqueID
        }
        if selectedMicrophoneID == nil || !availableMicrophones.contains(where: { $0.uniqueID == selectedMicrophoneID }) {
            selectedMicrophoneID = availableMicrophones.first?.uniqueID
        }
    }

    private func invalidateMicrophoneCheck() {
        microphoneCheckState = .idle
        microphoneLevel = 0
        lastVerifiedMicrophoneSignalAt = nil
    }

    private func windowCaptureTarget(for window: SCWindow) -> RecordingCaptureTarget? {
        let cgWindowBounds = currentWindowBounds(for: window.windowID)

        guard let windowBounds = cgWindowBounds,
              let screen = screen(containingTopLeftRect: windowBounds),
              let displayID = CaptureRegionGeometry.displayID(for: screen),
              let display = availableDisplays.first(where: { $0.displayID == displayID }) else {
            return nil
        }

        let scale = captureScale(for: display, screen: screen)
        let sourceRect = CaptureRegionGeometry.sourceRect(fromGlobalTopLeftRect: windowBounds, on: screen)
        let normalizedRect = clampedAreaRect(sourceRect, for: display, scale: scale)

        guard normalizedRect.width >= CaptureRegionGeometry.minimumSize,
              normalizedRect.height >= CaptureRegionGeometry.minimumSize else {
            return nil
        }

        return .area(display: display, rect: normalizedRect, scale: scale)
    }

    private func currentWindowBounds(for windowID: CGWindowID) -> CGRect? {
        let options = CGWindowListOption(arrayLiteral: .optionIncludingWindow)
        guard let windowInfo = CGWindowListCopyWindowInfo(options, windowID) as? [[String: Any]],
              let info = windowInfo.first,
              let boundsDictionary = info[kCGWindowBounds as String] as? [String: Any] else {
            return nil
        }

        var bounds = CGRect.zero
        guard CGRectMakeWithDictionaryRepresentation(boundsDictionary as CFDictionary, &bounds) else {
            return nil
        }

        return bounds.standardized
    }

    private func updateCaptureRegionOutline() {
        guard isCaptureSelectionVisible else {
            Task { @MainActor [captureRegionOutlineController] in
                captureRegionOutlineController.hide()
            }
            return
        }

        guard !isRecording, !isPaused else {
            Task { @MainActor [captureRegionOutlineController] in
                captureRegionOutlineController.hide()
            }
            return
        }

        let outline: (screen: NSScreen, rect: CGRect)?
        switch captureMode {
        case .display:
            outline = nil
        case .window:
            if let window = selectedWindow,
               let target = windowCaptureTarget(for: window),
               case .area(let display, let rect, _) = target,
               let screen = Self.screen(for: display.displayID) {
                outline = (screen, rect)
            } else {
                outline = nil
            }
        case .area:
            guard let display = selectedDisplay,
                  let screen = Self.screen(for: display.displayID) else {
                outline = nil
                break
            }

            let scale = captureScale(for: display, screen: screen)
            let rect = clampedAreaRect(selectedAreaRect.standardized, for: display, scale: scale)
            outline = rect.width >= CaptureRegionGeometry.minimumSize && rect.height >= CaptureRegionGeometry.minimumSize
                ? (screen, rect)
                : nil
        }

        Task { @MainActor [captureRegionOutlineController] in
            if let outline {
                captureRegionOutlineController.show(sourceRect: outline.rect, on: outline.screen)
            } else {
                captureRegionOutlineController.hide()
            }
        }
    }

    private func screen(containingTopLeftRect rect: CGRect) -> NSScreen? {
        let standardizedRect = rect.standardized
        var bestScreen: NSScreen?
        var bestArea: CGFloat = 0

        for screen in NSScreen.screens {
            let displayFrame = CaptureRegionGeometry.topLeftDisplayFrame(for: screen)
            let intersection = displayFrame.intersection(standardizedRect)
            guard !intersection.isNull, intersection.width > 0, intersection.height > 0 else {
                continue
            }

            let area = intersection.width * intersection.height
            if area > bestArea {
                bestScreen = screen
                bestArea = area
            }
        }

        return bestScreen
    }

    private func captureScale(for display: SCDisplay, screen: NSScreen?) -> CGFloat {
        guard let screen, screen.frame.width > 0, screen.frame.height > 0 else {
            return 1
        }

        let widthScale = CGFloat(display.width) / screen.frame.width
        let heightScale = CGFloat(display.height) / screen.frame.height
        let scale = min(widthScale, heightScale)
        guard scale.isFinite, scale > 0 else {
            return 1
        }
        return scale
    }

    private func clampedAreaRect(_ rect: CGRect, for display: SCDisplay, scale: CGFloat) -> CGRect {
        let displayBounds = CGRect(
            x: 0,
            y: 0,
            width: CGFloat(display.width) / scale,
            height: CGFloat(display.height) / scale
        )

        let clampedRect = rect.intersection(displayBounds)
        guard !clampedRect.isNull else { return .zero }

        return clampedRect.standardized
    }

    private func resetRecordingAudioFeedback() {
        recordingAudioStatus = .idle
        recordingAudioLevel = 0
    }

    private func normalizedDisplayLevel(from rawLevel: Double) -> Double {
        let noiseFloor = 0.005
        let fullScaleLevel = 0.10

        guard rawLevel > noiseFloor else { return 0 }

        let normalized = min(max((rawLevel - noiseFloor) / (fullScaleLevel - noiseFloor), 0), 1)
        return pow(normalized, 0.5)
    }

    private func smoothedMeterLevel(current: Double, incoming: Double) -> Double {
        let attack: Double = 0.35
        let release: Double = 0.18
        let factor = incoming > current ? attack : release
        return (current * (1 - factor)) + (incoming * factor)
    }

    private func isMicrophoneSessionReady(microphone: AVCaptureDevice?) -> Bool {
        guard cameraCapturer.session.isRunning else { return false }
        let inputs = cameraCapturer.session.inputs.compactMap { $0 as? AVCaptureDeviceInput }
        guard let audioInput = inputs.first(where: { $0.device.hasMediaType(.audio) }) else { return false }
        if let microphone, audioInput.device.uniqueID != microphone.uniqueID { return false }
        return true
    }

    private func isCameraSessionReady(camera: AVCaptureDevice?, microphone: AVCaptureDevice?) -> Bool {
        guard cameraCapturer.session.isRunning else { return false }

        let inputs = cameraCapturer.session.inputs.compactMap { $0 as? AVCaptureDeviceInput }
        guard
            let videoInput = inputs.first(where: { $0.device.hasMediaType(.video) }),
            let audioInput = inputs.first(where: { $0.device.hasMediaType(.audio) })
        else { return false }

        if let camera, videoInput.device.uniqueID != camera.uniqueID { return false }
        if let microphone, audioInput.device.uniqueID != microphone.uniqueID { return false }

        return true
    }

    private func restartCameraSession(
        camera: AVCaptureDevice? = nil,
        microphone: AVCaptureDevice? = nil,
        includeCamera: Bool,
        includeMicrophone: Bool
    ) throws {
        if cameraCapturer.session.isRunning {
            cameraCapturer.stopCapture(waitUntilStopped: true)
        }

        try cameraCapturer.setupSession(
            camera: camera,
            microphone: microphone,
            includeCamera: includeCamera,
            includeMicrophone: includeMicrophone
        )

        // Start synchronously so the session is fully running before the
        // preview or recorder relies on the newly selected device.
        cameraCapturer.startCapture(waitUntilRunning: true)
    }

    /// Waits (up to `timeout`) for the camera pipeline to deliver its first
    /// frame into the compositor before recording begins. Returns immediately
    /// when the camera is already warm from the live preview.
    private func awaitFirstCameraFrame(timeout: TimeInterval) async {
        if compositor.latestCameraBuffer != nil {
            return
        }

        let deadline = Date().addingTimeInterval(timeout)
        while compositor.latestCameraBuffer == nil, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }

        if compositor.latestCameraBuffer == nil {
            avSyncLog(String(format: "warmup: no camera frame within %.1fs of recording start (bubble will start cold)", timeout))
        } else {
            avSyncLog("warmup: camera delivering frames before recording start")
        }
    }

    private func validateSavedRecordingAudio(at url: URL) async {
        let asset = AVURLAsset(url: url)

        let audioTracks: [AVAssetTrack]
        do {
            audioTracks = try await asset.loadTracks(withMediaType: .audio)
        } catch {
            await MainActor.run {
                recordingAudioStatus = .failed("Saved video, but audio validation failed: \(error.localizedDescription)")
            }
            return
        }

        guard !audioTracks.isEmpty else {
            await MainActor.run {
                recordingAudioStatus = .failed("Saved video, but no audio track was found.")
            }
            return
        }

        var hasUsableAudio = false
        for track in audioTracks {
            guard let timeRange = try? await track.load(.timeRange) else { continue }
            let duration = timeRange.duration.seconds
            if duration.isFinite && duration > 0.1 {
                hasUsableAudio = true
                break
            }
        }

        let validatedAudioTrack = hasUsableAudio

        await MainActor.run {
            if validatedAudioTrack && hasWrittenAudioSamples {
                recordingAudioStatus = .validated("Saved video includes microphone audio from \(selectedMicrophoneName).")
            } else if validatedAudioTrack {
                recordingAudioStatus = .validated("Saved video includes an audio track.")
            } else {
                recordingAudioStatus = .failed("Saved video, but the audio track looks empty.")
            }
        }
    }
}
