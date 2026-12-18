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

    func testRetryAfterAFailedRefreshQueriesSourcesAgainAndClearsTheError() async {
        let provider = DelayedFailingSourceProvider()
        let manager = makeManager(provider: provider)

        let failedRefresh = Task { await manager.loadDisplays() }
        await provider.waitUntilQueryStarted()
        provider.failPendingQuery()
        await failedRefresh.value
        XCTAssertNotEqual(manager.state, .idle)

        manager.reset()
        let retry = Task { await manager.loadDisplays() }
        await provider.waitUntilQueryStarted()
        provider.completePendingQuery()
        await retry.value

        XCTAssertEqual(provider.queryCount, 2)
        XCTAssertEqual(manager.state, .idle)
    }

    private func makeManager(provider: DelayedFailingSourceProvider) -> RecordingManager {
        let manager = RecordingManager(sourceProvider: provider)
        manager.screenPermissionGranted = true
        return manager
    }
}

private struct SourceQueryError: Error {}

/* Suspends every query until the test releases it, then fails it or returns no sources. */
@MainActor
private final class DelayedFailingSourceProvider: CaptureSourceProviding {
    private var pendingQuery: CheckedContinuation<Void, Never>?
    private var startWaiter: CheckedContinuation<Void, Never>?
    private var pendingQueryShouldFail = true
    private(set) var queryCount = 0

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
        releasePendingQuery(failing: true)
    }

    func completePendingQuery() {
        releasePendingQuery(failing: false)
    }

    private func releasePendingQuery(failing: Bool) {
        pendingQueryShouldFail = failing
        pendingQuery?.resume()
        pendingQuery = nil
    }

    private func failAfterRelease<Source>() async throws -> [Source] {
        queryCount += 1
        await withCheckedContinuation { continuation in
            pendingQuery = continuation
            startWaiter?.resume()
            startWaiter = nil
        }
        guard !pendingQueryShouldFail else { throw SourceQueryError() }
        return []
    }
}
