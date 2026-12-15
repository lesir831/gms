import Foundation
import GMSDaemonCore
import SharedProtocol
import XCTest

private actor SuspendedUnlock: UnlockControlling {
    private(set) var waiting = false
    private var continuation: CheckedContinuation<Void, Never>?
    private let session: MockSessionStateProvider

    init(session: MockSessionStateProvider) {
        self.session = session
    }

    func ensureUnlocked() async throws {
        waiting = true
        await withCheckedContinuation { continuation = $0 }
        // Simulate an OS request already dispatched when the Swift task is cancelled.
        session.screenLocked = false
    }

    func finish() {
        continuation?.resume()
        continuation = nil
    }
}

private actor SuspendedCapture: VirtualDisplayHosting {
    let host = MockVirtualDisplayHost()
    private var continuation: CheckedContinuation<Void, Never>?
    var waiting: Bool { continuation != nil }
    private(set) var wasCancelled = false

    func createVirtualDisplay(makeMain: Bool) async throws -> VirtualDisplayInfo {
        try await host.createVirtualDisplay(makeMain: makeMain)
    }

    func currentDisplayInfo() async -> VirtualDisplayInfo? { await host.currentDisplayInfo() }
    func destroyVirtualDisplay() async { await host.destroyVirtualDisplay() }
    func moveWindows(appIdentifier: String) async throws -> WindowMoveOutput {
        try await host.moveWindows(appIdentifier: appIdentifier)
    }

    func captureScreenshot(to outputPath: String) async throws -> ScreenshotOutput {
        await withCheckedContinuation { continuation = $0 }
        wasCancelled = Task.isCancelled
        throw DaemonError.screenshotFailed("Capture interrupted")
    }

    func finish() {
        continuation?.resume()
        continuation = nil
    }
}

final class LeaseInterruptionTests: XCTestCase {
    private func machine(
        _ session: MockSessionStateProvider,
        unlock: any UnlockControlling,
        locker: any SystemLocking,
        curtain: MockPrivacyCurtain = MockPrivacyCurtain(),
        display: any VirtualDisplayHosting = MockVirtualDisplayHost()
    ) -> LeaseStateMachine {
        LeaseStateMachine(
            sessionState: session, unlockController: unlock, virtualDisplayHost: display,
            privacyCurtain: curtain, caffeinateManager: MockCaffeinateManager(),
            processWatcher: MockProcessWatcher(), systemLocker: locker
        )
    }

    func testReleaseDuringUnlockDrainsLateUnlockBeforeConfirmingLock() async {
        let session = MockSessionStateProvider(onConsole: true, screenLocked: true)
        let unlock = SuspendedUnlock(session: session)
        let locker = MockSystemLocker(sessionState: session)
        let state = machine(session, unlock: unlock, locker: locker)
        let acquire = Task { await state.handle(.acquire()) }
        let started = await waitUntil { await unlock.waiting }
        XCTAssertTrue(started)
        let release = Task { await state.handle(.release(force: true)) }
        let draining = await waitUntil { await state.snapshot().phase == .locking }
        XCTAssertTrue(draining)
        let second = Task { await state.handle(.release(force: true)) }
        let prematureAcquire = await state.handle(.acquire())
        XCTAssertFalse(prematureAcquire.isOK)
        await unlock.finish()
        let interrupted = await acquire.value
        let firstResult = await release.value
        let secondResult = await second.value
        XCTAssertFalse(interrupted.isOK)
        XCTAssertTrue(firstResult.isOK)
        XCTAssertTrue(secondResult.isOK)
        XCTAssertTrue(session.isScreenLocked())
    }

    func testConcurrentAcquiresShareSetupAndIndependentlyRelease() async {
        let session = MockSessionStateProvider(onConsole: true, screenLocked: true)
        let unlock = SuspendedUnlock(session: session)
        let locker = MockSystemLocker(sessionState: session)
        let display = MockVirtualDisplayHost()
        let state = machine(session, unlock: unlock, locker: locker, display: display)
        let first = Task { await state.handle(.acquire(watchPid: 11, taskName: "收邮件", agentId: "writer")) }
        let started = await waitUntil { await unlock.waiting }
        XCTAssertTrue(started)
        let second = Task { await state.handle(.acquire(watchPid: 12, taskName: "查日程", agentId: "reader")) }
        await unlock.finish()
        guard case let .acquire(mail) = await first.value,
              case let .acquire(calendar) = await second.value else { return XCTFail("Expected two leases") }
        XCTAssertNotEqual(mail.leaseId, calendar.leaseId)
        let creates = await display.createCallCount
        XCTAssertEqual(creates, 1)
        guard case let .status(status) = await state.handle(.status()) else { return XCTFail("Expected status") }
        XCTAssertEqual(status.activeLeases.map(\.taskName), ["收邮件", "查日程"])
        XCTAssertEqual(status.activeLeases.map(\.agentId), ["writer", "reader"])
        XCTAssertEqual(status.activeLeases.map(\.watchPid), [11, 12])
        let ambiguous = await state.handle(.release())
        XCTAssertEqual(ambiguous.errorCode, .invalidRequest)
        guard case let .release(released) = await state.handle(.release(leaseId: mail.leaseId)) else {
            return XCTFail("Expected partial release")
        }
        XCTAssertEqual(released.remainingLeases, 1)
        XCTAssertFalse(released.screenLocked)
        XCTAssertEqual(locker.lockScreenCallCount, 0)
        let staleRequest = await state.handle(.moveWindow(app: "Mail", leaseId: mail.leaseId))
        XCTAssertEqual(staleRequest.errorCode, .leaseMismatch)
        let move = await state.handle(.moveWindow(app: "Calendar", leaseId: calendar.leaseId))
        XCTAssertTrue(move.isOK)
        let final = await state.handle(.release(leaseId: calendar.leaseId))
        XCTAssertTrue(final.isOK)
        XCTAssertEqual(locker.lockScreenCallCount, 1)
    }

    func testReleaseOnlyCancelsCapturesScopedToThatLease() async {
        for scoped in [true, false] {
            let session = MockSessionStateProvider(onConsole: true, screenLocked: true)
            let display = SuspendedCapture()
            let state = machine(session, unlock: MockUnlockController(sessionState: session),
                                locker: MockSystemLocker(sessionState: session), display: display)
            guard case let .acquire(owner) = await state.handle(.acquire()),
                  case let .acquire(other) = await state.handle(.acquire()) else {
                return XCTFail("Expected two leases")
            }
            let shot = Task { await state.handle(.screenshot(outPath: "/unused-mock.png", leaseId: scoped ? owner.leaseId : nil)) }
            let started = await waitUntil { await display.waiting }
            XCTAssertTrue(started)
            let released = await state.handle(.release(leaseId: owner.leaseId))
            XCTAssertTrue(released.isOK)
            await display.finish()
            let result = await shot.value
            let cancelled = await display.wasCancelled
            XCTAssertEqual(cancelled, scoped)
            XCTAssertEqual(result.errorCode, scoped ? .noActiveLease : .screenshotFailed)
            let finished = await state.handle(.release(leaseId: other.leaseId))
            XCTAssertTrue(finished.isOK)
        }
    }

    func testLocalTakeoverCancelsPendingScreenshotAndReportsRevocation() async {
        let session = MockSessionStateProvider(onConsole: true, screenLocked: true)
        let curtain = MockPrivacyCurtain()
        let display = SuspendedCapture()
        let state = machine(session, unlock: MockUnlockController(sessionState: session),
                            locker: MockSystemLocker(sessionState: session), curtain: curtain, display: display)
        let lease = await state.handle(.acquire())
        XCTAssertTrue(lease.isOK)
        let shot = Task { await state.handle(.screenshot(outPath: "/unused-mock.png")) }
        let started = await waitUntil { await display.waiting }
        XCTAssertTrue(started)
        curtain.emit(.localUserUnlocked)
        let revoked = await waitUntil { curtain.hideCallCount == 1 }
        XCTAssertTrue(revoked)
        await display.finish()
        let result = await shot.value
        let cancelled = await display.wasCancelled
        XCTAssertEqual(result.errorCode, .revokedByLocalUser)
        XCTAssertTrue(cancelled)
        XCTAssertFalse(session.isScreenLocked())
    }

    func testLockFailureRetainsCurtainUntilConfirmedRetry() async {
        let session = MockSessionStateProvider(onConsole: true, screenLocked: true)
        let curtain = MockPrivacyCurtain()
        let locker = SystemLocker(sessionState: session, lockImmediate: { true }, fallbackLock: {}, maxPollDuration: 0)
        let state = machine(session, unlock: MockUnlockController(sessionState: session), locker: locker, curtain: curtain)
        let acquire = await state.handle(.acquire())
        guard case let .acquire(owner) = acquire else { return XCTFail("Expected lease") }

        XCTAssertFalse(locker.lockScreenImmediateSync())
        let unconfirmed = await state.handle(.release(leaseId: owner.leaseId))
        let snapshot = await state.snapshot()
        XCTAssertFalse(unconfirmed.isOK)
        XCTAssertEqual(snapshot.phase, .locking)
        XCTAssertNil(snapshot.activeLease)
        XCTAssertEqual(curtain.hideCallCount, 0)

        session.screenLocked = true
        let confirmed = await state.handle(.release(force: true))
        let finalSnapshot = await state.snapshot()
        XCTAssertTrue(confirmed.isOK)
        XCTAssertEqual(curtain.hideCallCount, 1)
        XCTAssertEqual(finalSnapshot.phase, .idle)
    }
}
