import ScreenCaptureKit
import XCTest
@testable import LoomClone

/* A source refresh that finishes late must not overwrite a recording that started meanwhile. */
@MainActor
final class CaptureSourceRefreshTests: XCTestCase {
    func testFailedRefreshIsReportedWhileIdle() async {
        let provider = DelayedFailingSourceProvider()
        let manager = makeManager(provider: provider)

        let refresh = Task { await manager.loadDisplays() }
        await provider.waitUntilQueryStarted()
        provider.failPendingQuery()
        await refresh.value

        XCTAssertEqual(manager.state, .error("Failed to load displays: \(SourceQueryError().localizedDescription)"))
    }

    func testFailedDisplayRefreshDoesNotReplaceARecordingThatStartedMeanwhile() async {
        let provider = DelayedFailingSourceProvider()
        let manager = makeManager(provider: provider)

        let refresh = Task { await manager.loadDisplays() }
        await provider.waitUntilQueryStarted()
        manager.state = .recording
        provider.failPendingQuery()
        await refresh.value

        XCTAssertEqual(manager.state, .recording)
    }

    func testFailedWindowRefreshDoesNotReplaceARecordingBeingPrepared() async {
        let provider = DelayedFailingSourceProvider()
        let manager = makeManager(provider: provider)

        let refresh = Task { await manager.loadWindows() }
        await provider.waitUntilQueryStarted()
        manager.state = .preparing
        provider.failPendingQuery()
        await refresh.value

        XCTAssertEqual(manager.state, .preparing)
    }

    func testCancelledRefreshDoesNotReportItsFailure() async {
        let provider = DelayedFailingSourceProvider()
        let manager = makeManager(provider: provider)

        let refresh = Task { await manager.loadDisplays() }
        await provider.waitUntilQueryStarted()
        refresh.cancel()
        provider.failPendingQuery()
        await refresh.value

        XCTAssertEqual(manager.state, .idle)
    }

    private func makeManager(provider: DelayedFailingSourceProvider) -> RecordingManager {
        let manager = RecordingManager(sourceProvider: provider)
        manager.screenPermissionGranted = true
        return manager
    }
}

private struct SourceQueryError: Error {}

/* Suspends every query until the test releases it, then fails it. */
@MainActor
private final class DelayedFailingSourceProvider: CaptureSourceProviding {
    private var pendingQuery: CheckedContinuation<Void, Never>?
    private var startWaiter: CheckedContinuation<Void, Never>?

    func getAvailableDisplays() async throws -> [SCDisplay] {
        try await failAfterRelease()
    }

    func getAvailableWindows() async throws -> [SCWindow] {
        try await failAfterRelease()
    }

    func waitUntilQueryStarted() async {
        guard pendingQuery == nil else { return }
        await withCheckedContinuation { startWaiter = $0 }
    }

    func failPendingQuery() {
        pendingQuery?.resume()
        pendingQuery = nil
    }

    private func failAfterRelease<Source>() async throws -> [Source] {
        await withCheckedContinuation { continuation in
            pendingQuery = continuation
            startWaiter?.resume()
            startWaiter = nil
        }
        throw SourceQueryError()
    }
}
