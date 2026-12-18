import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    let manager = RecordingManager()
    let authManager = AuthManager()

    private var statusItem: NSStatusItem!
    private var statusItemAppearance: StatusItemAppearance?
    private let popover = NSPopover()
    private var popoverHostingController: NSHostingController<ContentView>?
    private var captureSourceRefreshTask: Task<Void, Never>?
    private let recordingHUDWindowController = RecordingHUDWindowController()
    private let postRecordingWindowController = PostRecordingWindowController()
    private var onboardingWindowController: OnboardingWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        manager.onRecordingChanged = { [weak self] _ in
            DispatchQueue.main.async {
                self?.updateStatusItemAppearance()
                self?.updateRecordingHUD()
            }
        }
        manager.onStateChanged = { [weak self] state in
            DispatchQueue.main.async {
                guard let self else { return }
                switch state {
                case .preparing:
                    self.captureSourceRefreshTask?.cancel()
                    self.closePopover()
                case .saved(let url):
                    self.postRecordingWindowController.show(fileURL: url, manager: self.manager)
                default:
                    break
                }
            }
        }
        manager.onRecordingMetricsChanged = { [weak self] in
            DispatchQueue.main.async {
                self?.updateStatusItemAppearance()
                self?.updateRecordingHUD()
            }
        }

        configureStatusItem()
        configurePopover()
        updateStatusItemAppearance()
        manager.onDisplaysLoaded = { [weak self] in
            DispatchQueue.main.async {
                self?.refreshCameraPreview()
            }
        }

        authManager.onSignInChanged = { [weak self] _ in
            DispatchQueue.main.async {
                self?.routeToInitialUI()
            }
        }

        DispatchQueue.main.async { [weak self] in
            self?.routeToInitialUI()
        }
    }

    private func routeToInitialUI() {
        guard authManager.isSignedIn else {
            showPopover(nil)
            return
        }

        manager.refreshPermissionStatus()
        if !OnboardingState.isCompleted || !manager.permissionsReady {
            presentOnboarding()
        } else {
            showPopover(nil)
        }
    }

    private func presentOnboarding() {
        closePopover()

        if onboardingWindowController == nil {
            onboardingWindowController = OnboardingWindowController(manager: manager) { [weak self] in
                self?.onboardingWindowController = nil
                DispatchQueue.main.async {
                    self?.showPopover(nil)
                }
            }
        }
        onboardingWindowController?.show()
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        if popover.isShown {
            popover.performClose(sender)
            return
        }

        if onboardingWindowController?.isVisible == true {
            onboardingWindowController?.show()
            return
        }

        if authManager.isSignedIn {
            manager.refreshPermissionStatus()
            if !OnboardingState.isCompleted || !manager.permissionsReady {
                presentOnboarding()
                return
            }
        }

        showPopover(sender)
    }

    private func configureStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(togglePopover(_:))
            button.imagePosition = .imageOnly
            button.setAccessibilityTitle("Reclip")
        }
    }

    private func configurePopover() {
        popover.delegate = self
        popover.behavior = .transient
        popover.animates = true

        let hostingController = NSHostingController(
            rootView: ContentView(
                manager: manager,
                authManager: authManager,
                onUploadExternalVideo: { [weak self] url in
                    guard let self else { return }
                    self.closePopover()
                    self.postRecordingWindowController.show(fileURL: url, manager: self.manager)
                },
                onRetryAfterError: { [weak self] in
                    self?.retryAfterError()
                }
            )
        )
        // The popover tracks the SwiftUI content's ideal size, so it grows and
        // shrinks as the recorder moves between states.
        hostingController.sizingOptions = [.preferredContentSize]
        popover.contentViewController = hostingController
        popoverHostingController = hostingController
    }

    private func showPopover(_ sender: AnyObject?) {
        guard let button = statusItem.button else { return }

        NSApp.activate(ignoringOtherApps: true)
        sizePopoverToContent()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        manager.setCaptureSelectionVisible(true)
        refreshCameraPreview()
        refreshCaptureSources()
    }

    /* Reloads permissions, displays, windows and devices every time the popover
       opens, so the source menus are current without manual "load" buttons.
       Only one refresh runs at a time and it is cancelled when the popover
       closes or a recording starts. */
    private func refreshCaptureSources() {
        captureSourceRefreshTask?.cancel()
        guard authManager.isSignedIn, !manager.isCaptureSessionActive else { return }
        captureSourceRefreshTask = Task { [manager] in
            await manager.prepare()
        }
    }

    /* An error may have come from a failed source query, which leaves the display
       and window lists empty. Resetting alone would send the user straight back
       to the same error, so the sources are reloaded as well. */
    private func retryAfterError() {
        manager.reset()
        refreshCaptureSources()
        refreshCameraPreview()
    }

    /* Sizes the popover before it appears so it never opens at a stale size and then jumps. */
    private func sizePopoverToContent() {
        guard let popoverHostingController else { return }
        let unboundedHeight = NSSize(width: PopoverMetrics.width, height: .greatestFiniteMagnitude)
        popover.contentSize = popoverHostingController.sizeThatFits(in: unboundedHeight)
    }

    private func closePopover() {
        guard popover.isShown else { return }
        popover.performClose(nil)
    }

    private func updateStatusItemAppearance() {
        let appearance = StatusItemAppearance(state: manager.state)
        // Metrics callbacks fire many times per second while recording; only
        // touch the button when the visible state actually changes.
        guard appearance != statusItemAppearance, let button = statusItem.button else { return }

        statusItemAppearance = appearance
        button.image = appearance.image
        button.toolTip = appearance.toolTip
        button.setAccessibilityValue(appearance.toolTip)
    }

    private func refreshCameraPreview() {
        guard popover.isShown, manager.permissionsReady else { return }
        Task { [manager] in
            await manager.showCameraPreview(for: manager.selectedDisplay)
        }
    }

    private func updateRecordingHUD() {
        guard manager.isRecording || manager.isPaused else {
            if recordingHUDWindowController.isVisible {
                recordingHUDWindowController.hide()
            }
            return
        }

        guard let screen = screenForCurrentRecording() else {
            recordingHUDWindowController.hide()
            return
        }

        recordingHUDWindowController.show(
            on: screen,
            durationText: statusItemDurationText(),
            audioLevel: manager.recordingAudioLevel,
            isPaused: manager.isPaused,
            onStop: { [weak self] in
                Task {
                    await self?.manager.stopRecording()
                }
            },
            onPause: { [weak self] in
                guard let self else { return }
                if self.manager.isPaused {
                    self.manager.resumeRecording()
                } else {
                    self.manager.pauseRecording()
                }
            }
        )
    }

    private func screenForCurrentRecording() -> NSScreen? {
        guard let displayID = manager.selectedDisplay?.displayID else {
            return NSScreen.main ?? NSScreen.screens.first
        }

        return NSScreen.screens.first { screen in
            guard let screenNumber = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                return false
            }
            return screenNumber.uint32Value == displayID
        } ?? NSScreen.main ?? NSScreen.screens.first
    }

    private func statusItemDurationText() -> String {
        let mins = Int(manager.recordingDuration) / 60
        let secs = Int(manager.recordingDuration) % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            authManager.handleCallback(url: url)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !flag else { return true }
        routeToInitialUI()
        return false
    }

    func popoverDidClose(_ notification: Notification) {
        captureSourceRefreshTask?.cancel()
        manager.setCaptureSelectionVisible(false)
        manager.hideCameraPreview()
    }

    /* The popover is transient, so any click outside it asks to close it. Clicks
       on the camera bubble are the user repositioning it during setup; closing
       then would also hide the bubble mid-drag. */
    func popoverShouldClose(_ popover: NSPopover) -> Bool {
        !manager.isAreaSelectionActive && !manager.isPointerOverCameraPreview
    }
}

/* How the menu bar icon looks for each recorder state. */
private enum StatusItemAppearance: Equatable {
    case idle
    case recording
    case paused

    init(state: RecordingState) {
        switch state {
        case .recording: self = .recording
        case .paused: self = .paused
        default: self = .idle
        }
    }

    var toolTip: String {
        switch self {
        case .idle: return "Reclip"
        case .recording: return "Recording in progress"
        case .paused: return "Recording paused"
        }
    }

    /* Idle uses a template image that adapts to the menu bar; active states
       are tinted so an ongoing recording is noticeable at a glance. The
       palette is glyph first, then the filled circle behind it. */
    var image: NSImage? {
        let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: toolTip)
        guard let tint else {
            symbol?.isTemplate = true
            return symbol
        }

        let tinted = symbol?.withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [.white, tint]))
        tinted?.isTemplate = false
        return tinted
    }

    private var symbolName: String {
        switch self {
        case .idle: return "record.circle"
        case .recording: return "record.circle.fill"
        case .paused: return "pause.circle.fill"
        }
    }

    private var tint: NSColor? {
        switch self {
        case .idle: return nil
        case .recording: return .systemRed
        case .paused: return .systemOrange
        }
    }
}

@main
struct LoomCloneApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}
