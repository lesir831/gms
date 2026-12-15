// Tests/GMSTests/LeaseStateMachineTests.swift
import Foundation
import GMSDaemonCore
import SharedProtocol
import XCTest

// MARK: - Shared Thread-Safe Test Mocks (Zero Live System Side Effects)

final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var currentDate: Date

    init(_ start: Date = Date(timeIntervalSince1970: 1_795_600_000)) {
        self.currentDate = start
    }

    func now() -> Date {
        lock.lock()
        defer { lock.unlock() }
        return currentDate
    }

    func advance(by seconds: TimeInterval) {
        lock.lock()
        currentDate = currentDate.addingTimeInterval(seconds)
        lock.unlock()
    }
}

final class EventTimeline: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String] = []

    func record(_ event: String) {
        lock.lock()
        entries.append(event)
        lock.unlock()
    }

    var events: [String] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }
}

final class MockSessionStateProvider: SessionStateProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var _onConsole: Bool
    private var _screenLocked: Bool
    private var _screenLockedSequence: [Bool]

    init(onConsole: Bool = true, screenLocked: Bool = true, screenLockedSequence: [Bool] = []) {
        self._onConsole = onConsole
        self._screenLocked = screenLocked
        self._screenLockedSequence = screenLockedSequence
    }

    var onConsole: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _onConsole
        }
        set {
            lock.lock()
            _onConsole = newValue
            lock.unlock()
        }
    }

    var screenLocked: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _screenLocked
        }
        set {
            lock.lock()
            _screenLocked = newValue
            lock.unlock()
        }
    }

    func isSessionOnConsole() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return _onConsole
    }

    func isScreenLocked() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if !_screenLockedSequence.isEmpty {
            let next = _screenLockedSequence.removeFirst()
            _screenLocked = next
            return next
        }
        return _screenLocked
    }
}

final class MockCredentialStore: CredentialStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var storedPassword: String?
    private var validLocalPassword: String
    private(set) var loadPasswordCallCount: Int = 0

    init(storedPassword: String? = "test-secret-pass", validLocalPassword: String = "test-secret-pass") {
        self.storedPassword = storedPassword
        self.validLocalPassword = validLocalPassword
    }

    func verifyLocalPassword(_ password: String) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return !password.isEmpty && password == validLocalPassword
    }

    func saveVerifiedPassword(_ password: String) throws {
        guard try verifyLocalPassword(password) else {
            throw DaemonError.permissionDenied("Invalid password")
        }
        lock.lock()
        storedPassword = password
        lock.unlock()
    }

    func loadPassword() throws -> String {
        lock.lock()
        defer { lock.unlock() }
        loadPasswordCallCount += 1
        guard let storedPassword else {
            throw DaemonError.permissionDenied("No password stored")
        }
        return storedPassword
    }

    func hasStoredPassword() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return storedPassword != nil
    }

    func deletePassword() throws {
        lock.lock()
        storedPassword = nil
        lock.unlock()
    }
}

final class MockUnlockController: UnlockControlling, @unchecked Sendable {
    private let lock = NSLock()
    private let timeline: EventTimeline?
    private let sessionState: MockSessionStateProvider?
    private var _callCount: Int = 0
    private var _errorToThrow: (any Error)?

    init(
        timeline: EventTimeline? = nil,
        sessionState: MockSessionStateProvider? = nil,
        errorToThrow: (any Error)? = nil
    ) {
        self.timeline = timeline
        self.sessionState = sessionState
        self._errorToThrow = errorToThrow
    }

    var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _callCount
    }

    func setError(_ error: (any Error)?) {
        lock.lock()
        _errorToThrow = error
        lock.unlock()
    }

    func ensureUnlocked() async throws {
        let error: (any Error)? = lock.withLock {
            _callCount += 1
            return _errorToThrow
        }

        timeline?.record("unlock")
        if let error {
            throw error
        }
        sessionState?.screenLocked = false
    }
}

actor MockVirtualDisplayHost: VirtualDisplayHosting {
    private let timeline: EventTimeline?
    private var nextDisplayID: UInt32
    private var activeInfo: VirtualDisplayInfo?
    private var createError: (any Error)?
    private var screenshotError: (any Error)?
    private var moveWindowError: (any Error)?
    private var destroyDelayNanoseconds: UInt64

    private(set) var createCallCount: Int = 0
    private(set) var destroyCallCount: Int = 0
    private(set) var lastMakeMain: Bool?
    private(set) var movedApps: [String] = []
    private(set) var screenshotPaths: [String] = []

    init(
        timeline: EventTimeline? = nil,
        initialDisplayID: UInt32 = 42,
        createError: (any Error)? = nil,
        destroyDelayNanoseconds: UInt64 = 0
    ) {
        self.timeline = timeline
        self.nextDisplayID = initialDisplayID
        self.createError = createError
        self.destroyDelayNanoseconds = destroyDelayNanoseconds
    }

    func setCreateError(_ error: (any Error)?) {
        self.createError = error
    }

    func setDestroyDelayNanoseconds(_ nanoseconds: UInt64) {
        self.destroyDelayNanoseconds = nanoseconds
    }

    func createVirtualDisplay(makeMain: Bool) async throws -> VirtualDisplayInfo {
        createCallCount += 1
        lastMakeMain = makeMain
        timeline?.record("virtualDisplay.create(makeMain:\(makeMain))")
        if let createError {
            throw createError
        }
        let id = nextDisplayID
        nextDisplayID += 1
        let bounds = makeMain
            ? DisplayBounds(x: 0, y: 0, width: 1920, height: 1080)
            : DisplayBounds(x: 1920, y: 0, width: 1920, height: 1080)
        let info = VirtualDisplayInfo(
            displayID: id,
            bounds: bounds,
            pixelWidth: 3840,
            pixelHeight: 2160,
            isHiDPI: true,
            isMainDisplay: makeMain
        )
        activeInfo = info
        return info
    }

    func destroyVirtualDisplay() async {
        destroyCallCount += 1
        if destroyDelayNanoseconds > 0 {
            try? await Task.sleep(nanoseconds: destroyDelayNanoseconds)
        }
        activeInfo = nil
        timeline?.record("virtualDisplay.destroy")
    }

    func captureScreenshot(to outputPath: String) async throws -> ScreenshotOutput {
        screenshotPaths.append(outputPath)
        timeline?.record("virtualDisplay.screenshot")
        if let screenshotError {
            throw screenshotError
        }
        guard let activeInfo else {
            throw DaemonError.screenshotFailed("No active display")
        }
        return ScreenshotOutput(
            path: outputPath,
            width: activeInfo.pixelWidth,
            height: activeInfo.pixelHeight
        )
    }

    func moveWindows(appIdentifier: String) async throws -> WindowMoveOutput {
        movedApps.append(appIdentifier)
        timeline?.record("virtualDisplay.moveWindows")
        if let moveWindowError {
            throw moveWindowError
        }
        guard let activeInfo else {
            throw DaemonError.windowMoveFailed("No active display")
        }
        return WindowMoveOutput(movedWindows: 2, displayId: activeInfo.displayID)
    }

    func currentDisplayInfo() async -> VirtualDisplayInfo? {
        activeInfo
    }
}

final class MockPrivacyCurtain: PrivacyCurtainControlling, @unchecked Sendable {
    private let lock = NSLock()
    private let timeline: EventTimeline?
    private var _showCallCount: Int = 0
    private var _hideCallCount: Int = 0
    private var _initialExcludedDisplayIDs: [UInt32?] = []
    private var _updatedExcludedDisplayIDs: [UInt32] = []
    private var _onEvent: (@Sendable (PrivacyCurtainEvent) -> Void)?
    private var _showError: (any Error)?

    init(timeline: EventTimeline? = nil, showError: (any Error)? = nil) {
        self.timeline = timeline
        self._showError = showError
    }

    var showCallCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _showCallCount
    }

    var hideCallCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _hideCallCount
    }

    var initialExcludedDisplayIDs: [UInt32?] {
        lock.lock()
        defer { lock.unlock() }
        return _initialExcludedDisplayIDs
    }

    var updatedExcludedDisplayIDs: [UInt32] {
        lock.lock()
        defer { lock.unlock() }
        return _updatedExcludedDisplayIDs
    }

    func show(
        excludingDisplayID: UInt32?,
        onEvent: @escaping @Sendable (PrivacyCurtainEvent) -> Void
    ) async throws {
        let error: (any Error)? = lock.withLock {
            _showCallCount += 1
            _initialExcludedDisplayIDs.append(excludingDisplayID)
            _onEvent = onEvent
            return _showError
        }

        timeline?.record("curtain.show(excluding:\(excludingDisplayID.map(String.init) ?? "nil"))")
        if let error {
            throw error
        }
    }

    func updateExcludedDisplayID(_ displayID: UInt32) async {
        lock.withLock {
            _updatedExcludedDisplayIDs.append(displayID)
        }
        timeline?.record("curtain.updateExcluded(\(displayID))")
    }

    func hide() async {
        lock.withLock {
            _hideCallCount += 1
            _onEvent = nil
        }
        timeline?.record("curtain.hide")
    }

    func emit(_ event: PrivacyCurtainEvent) {
        lock.lock()
        let callback = _onEvent
        lock.unlock()
        callback?(event)
    }
}

final class MockCaffeinateManager: CaffeinateManaging, @unchecked Sendable {
    private let lock = NSLock()
    private let timeline: EventTimeline?
    private var _isRunning: Bool = false
    private var _startedPIDs: [Int32] = []
    private var _stopCallCount: Int = 0

    init(timeline: EventTimeline? = nil) {
        self.timeline = timeline
    }

    var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isRunning
    }

    var startedPIDs: [Int32] {
        lock.lock()
        defer { lock.unlock() }
        return _startedPIDs
    }

    var stopCallCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _stopCallCount
    }

    func start(watchingPID pid: Int32) throws {
        lock.lock()
        _isRunning = true
        _startedPIDs.append(pid)
        lock.unlock()
        timeline?.record("caffeinate.start(\(pid))")
    }

    func stop() {
        lock.lock()
        _isRunning = false
        _stopCallCount += 1
        lock.unlock()
        timeline?.record("caffeinate.stop")
    }
}

final class MockProcessWatcher: ProcessWatching, @unchecked Sendable {
    final class Token: ProcessWatchToken, @unchecked Sendable {
        private let lock = NSLock()
        private var _cancelled = false

        var cancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return _cancelled
        }

        func cancel() {
            lock.lock()
            _cancelled = true
            lock.unlock()
        }
    }

    private let lock = NSLock()
    private var handlers: [Int32: [(token: Token, onExit: @Sendable () -> Void)]] = [:]
    private var _watchedPIDs: [Int32] = []

    var watchedPIDs: [Int32] {
        lock.lock()
        defer { lock.unlock() }
        return _watchedPIDs
    }

    func watch(pid: Int32, onExit: @escaping @Sendable () -> Void) -> any ProcessWatchToken {
        let token = Token()
        lock.lock()
        _watchedPIDs.append(pid)
        handlers[pid, default: []].append((token, onExit))
        lock.unlock()
        return token
    }

    func simulateExit(pid: Int32) {
        lock.lock()
        let entries = handlers.removeValue(forKey: pid) ?? []
        lock.unlock()
        for entry in entries where !entry.token.cancelled {
            entry.onExit()
        }
    }
}

final class MockSystemLocker: SystemLocking, @unchecked Sendable {
    private let lock = NSLock()
    private let timeline: EventTimeline?
    private let sessionState: MockSessionStateProvider?
    private var _lockScreenCallCount: Int = 0
    private var _lockScreenImmediateSyncCallCount: Int = 0
    private var _lockResult: Bool

    init(
        timeline: EventTimeline? = nil,
        sessionState: MockSessionStateProvider? = nil,
        lockResult: Bool = true
    ) {
        self.timeline = timeline
        self.sessionState = sessionState
        self._lockResult = lockResult
    }

    var lockScreenCallCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _lockScreenCallCount
    }

    var lockScreenImmediateSyncCallCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _lockScreenImmediateSyncCallCount
    }

    @discardableResult
    func lockScreen() async -> Bool {
        let result: Bool = lock.withLock {
            _lockScreenCallCount += 1
            return _lockResult
        }

        timeline?.record("systemLocker.lockScreen")
        if result {
            sessionState?.screenLocked = true
        }
        return result
    }

    @discardableResult
    func lockScreenImmediateSync() -> Bool {
        let result: Bool
        lock.lock()
        _lockScreenImmediateSyncCallCount += 1
        result = _lockResult
        lock.unlock()

        timeline?.record("systemLocker.lockScreenImmediateSync")
        if result {
            sessionState?.screenLocked = true
        }
        return result
    }
}

final class SnapshotRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _snapshots: [DaemonStateSnapshot] = []

    func record(_ snapshot: DaemonStateSnapshot) {
        lock.lock()
        _snapshots.append(snapshot)
        lock.unlock()
    }

    var phases: [LeasePhase] {
        lock.lock()
        defer { lock.unlock() }
        return _snapshots.map(\.phase)
    }
}

// MARK: - Async Wait Helper

func waitUntil(
    timeoutSeconds: TimeInterval = 2.0,
    pollIntervalNanoseconds: UInt64 = 10_000_000,
    condition: @escaping @Sendable () async -> Bool
) async -> Bool {
    let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(timeoutSeconds * 1_000_000_000)
    while DispatchTime.now().uptimeNanoseconds < deadline {
        if await condition() {
            return true
        }
        try? await Task.sleep(nanoseconds: pollIntervalNanoseconds)
    }
    return await condition()
}

// MARK: - LeaseStateMachine & UnlockEngine & SystemLocker Tests

final class LeaseStateMachineTests: XCTestCase {
    private func makeFixture(
        onConsole: Bool = true,
        screenLocked: Bool = true,
        daemonPID: Int32 = 9999,
        ttlCheckInterval: TimeInterval = 0.05,
        processWatcher: (any ProcessWatching)? = nil,
        unlockError: (any Error)? = nil,
        createDisplayError: (any Error)? = nil,
        curtainShowError: (any Error)? = nil
    ) -> (
        clock: TestClock,
        timeline: EventTimeline,
        session: MockSessionStateProvider,
        unlock: MockUnlockController,
        displayHost: MockVirtualDisplayHost,
        curtain: MockPrivacyCurtain,
        caffeinate: MockCaffeinateManager,
        locker: MockSystemLocker,
        snapshots: SnapshotRecorder,
        stateMachine: LeaseStateMachine
    ) {
        let clock = TestClock()
        let timeline = EventTimeline()
        let session = MockSessionStateProvider(onConsole: onConsole, screenLocked: screenLocked)
        let unlock = MockUnlockController(timeline: timeline, sessionState: session, errorToThrow: unlockError)
        let displayHost = MockVirtualDisplayHost(timeline: timeline, initialDisplayID: 77, createError: createDisplayError)
        let curtain = MockPrivacyCurtain(timeline: timeline, showError: curtainShowError)
        let caffeinate = MockCaffeinateManager(timeline: timeline)
        let locker = MockSystemLocker(timeline: timeline, sessionState: session)
        let snapshots = SnapshotRecorder()
        let watcher = processWatcher ?? MockProcessWatcher()

        let stateMachine = LeaseStateMachine(
            sessionState: session,
            unlockController: unlock,
            virtualDisplayHost: displayHost,
            privacyCurtain: curtain,
            caffeinateManager: caffeinate,
            processWatcher: watcher,
            systemLocker: locker,
            daemonPID: daemonPID,
            ttlCheckInterval: ttlCheckInterval,
            now: { clock.now() },
            onSnapshotChange: { snapshots.record($0) }
        )

        return (clock, timeline, session, unlock, displayHost, curtain, caffeinate, locker, snapshots, stateMachine)
    }

    func testFullLifecycleOrderingCurtainBeforeDisplayAndSingleLock() async {
        let f = makeFixture(daemonPID: 4321)

        // Initial idle status
        let initialStatus = await f.stateMachine.handle(.status())
        guard case let .status(s0) = initialStatus else {
            return XCTFail("Expected status response, got \(initialStatus)")
        }
        XCTAssertEqual(s0.screenLocked, true)
        XCTAssertEqual(s0.sessionOnConsole, true)
        XCTAssertNil(s0.activeLease)

        // Acquire
        let acquireResp = await f.stateMachine.handle(.acquire(ttlSeconds: 300, makeVirtualMain: true))
        guard case let .acquire(acquired) = acquireResp else {
            return XCTFail("Expected acquire response, got \(acquireResp)")
        }
        XCTAssertTrue(acquired.leaseId.hasPrefix("lease_"))
        XCTAssertEqual(acquired.virtualDisplayId, 77)
        XCTAssertEqual(acquired.bounds, DisplayBounds(x: 0, y: 0, width: 1920, height: 1080))
        XCTAssertEqual(f.caffeinate.startedPIDs, [4321])
        XCTAssertTrue(f.caffeinate.isRunning)
        XCTAssertEqual(f.curtain.initialExcludedDisplayIDs, [nil])
        XCTAssertEqual(f.curtain.updatedExcludedDisplayIDs, [77])

        // Verify strict ordering: unlock -> curtain.show(nil) -> virtualDisplay.create -> curtain.updateExcluded -> caffeinate.start
        let acquireEvents = f.timeline.events
        guard let unlockIdx = acquireEvents.firstIndex(of: "unlock"),
              let showIdx = acquireEvents.firstIndex(of: "curtain.show(excluding:nil)"),
              let createIdx = acquireEvents.firstIndex(of: "virtualDisplay.create(makeMain:true)"),
              let updateIdx = acquireEvents.firstIndex(of: "curtain.updateExcluded(77)"),
              let caffStartIdx = acquireEvents.firstIndex(of: "caffeinate.start(4321)")
        else {
            return XCTFail("Missing expected lifecycle events in timeline: \(acquireEvents)")
        }
        XCTAssertLessThan(unlockIdx, showIdx, "Curtain must mount immediately after unlock")
        XCTAssertLessThan(showIdx, createIdx, "Curtain MUST be mounted before virtual display creation")
        XCTAssertLessThan(createIdx, updateIdx, "Excluded display ID must be updated after virtual display creation")
        XCTAssertLessThan(updateIdx, caffStartIdx)

        // Heartbeat
        f.clock.advance(by: 60)
        let hbResp = await f.stateMachine.handle(.heartbeat(leaseId: acquired.leaseId, ttlSeconds: 600))
        guard case let .heartbeat(hb) = hbResp else {
            return XCTFail("Expected heartbeat response, got \(hbResp)")
        }
        XCTAssertEqual(hb.leaseId, acquired.leaseId)
        XCTAssertEqual(hb.expiresAt, f.clock.now().addingTimeInterval(600))

        // Move window
        let moveResp = await f.stateMachine.handle(.moveWindow(app: "com.apple.Safari"))
        guard case let .moveWindow(moved) = moveResp else {
            return XCTFail("Expected moveWindow response, got \(moveResp)")
        }
        XCTAssertEqual(moved.movedWindows, 2)
        XCTAssertEqual(moved.displayId, 77)

        // Screenshot
        let shotResp = await f.stateMachine.handle(.screenshot(outPath: "/tmp/verify_mock.png"))
        guard case let .screenshot(shot) = shotResp else {
            return XCTFail("Expected screenshot response, got \(shotResp)")
        }
        XCTAssertEqual(shot.path, "/tmp/verify_mock.png")
        XCTAssertEqual(shot.width, 3840)
        XCTAssertEqual(shot.height, 2160)

        // Release
        let releaseResp = await f.stateMachine.handle(.release(leaseId: acquired.leaseId))
        guard case let .release(released) = releaseResp else {
            return XCTFail("Expected release response, got \(releaseResp)")
        }
        XCTAssertTrue(released.released)
        XCTAssertTrue(released.screenLocked)
        XCTAssertEqual(f.locker.lockScreenCallCount, 1)
        XCTAssertFalse(f.caffeinate.isRunning)
        XCTAssertEqual(f.caffeinate.stopCallCount, 1)
        XCTAssertEqual(f.curtain.hideCallCount, 1)

        let destroyCount = await f.displayHost.destroyCallCount
        XCTAssertEqual(destroyCount, 1)

        // Confirm lock before removing the display or its physical privacy curtain.
        let allEvents = f.timeline.events
        guard let destroyIdx = allEvents.firstIndex(of: "virtualDisplay.destroy"),
              let hideIdx = allEvents.firstIndex(of: "curtain.hide"),
              let caffStopIdx = allEvents.firstIndex(of: "caffeinate.stop"),
              let lockIdx = allEvents.firstIndex(of: "systemLocker.lockScreen")
        else {
            return XCTFail("Missing teardown events: \(allEvents)")
        }
        XCTAssertLessThan(lockIdx, destroyIdx)
        XCTAssertLessThan(lockIdx, hideIdx)
        XCTAssertLessThan(caffStopIdx, lockIdx)

        let finalSnap = await f.stateMachine.snapshot()
        XCTAssertEqual(finalSnap.phase, .idle)
        XCTAssertNil(finalSnap.activeLease)
        XCTAssertEqual(finalSnap.lastRevocationReason, .explicitRelease)
        XCTAssertTrue(f.snapshots.phases.contains(.unlocking))
        XCTAssertTrue(f.snapshots.phases.contains(.active))
        XCTAssertTrue(f.snapshots.phases.contains(.locking))
    }

    func testTTLExpirationWatchdogTriggersTeardownAndLock() async {
        let f = makeFixture(ttlCheckInterval: 0.02)

        let acquireResp = await f.stateMachine.handle(.acquire(ttlSeconds: 15))
        XCTAssertTrue(acquireResp.isOK)
        XCTAssertEqual(f.locker.lockScreenCallCount, 0)

        // Advance past 15s TTL
        f.clock.advance(by: 16)

        let expired = await waitUntil(timeoutSeconds: 1.5) {
            let snap = await f.stateMachine.snapshot()
            return snap.phase == .idle && f.locker.lockScreenCallCount == 1
        }
        XCTAssertTrue(expired, "TTL watchdog should trigger teardown and lock promptly")

        let snap = await f.stateMachine.snapshot()
        XCTAssertEqual(snap.lastRevocationReason, .ttlExpired)
        XCTAssertNil(snap.activeLease)
        XCTAssertFalse(f.caffeinate.isRunning)
        XCTAssertEqual(f.curtain.hideCallCount, 1)
        let destroyCount = await f.displayHost.destroyCallCount
        XCTAssertEqual(destroyCount, 1)
    }

    func testLegacyReAcquireFromSameWatchedPIDRefreshesLease() async {
        let f = makeFixture()

        let firstResp = await f.stateMachine.handle(.acquire(ttlSeconds: 300, watchPid: 111, makeVirtualMain: false))
        guard case let .acquire(first) = firstResp else {
            return XCTFail("Expected first acquire to succeed: \(firstResp)")
        }

        f.clock.advance(by: 120)
        let secondResp = await f.stateMachine.handle(.acquire(ttlSeconds: 600, watchPid: 111, makeVirtualMain: true))
        guard case let .acquire(second) = secondResp else {
            return XCTFail("Expected idempotent re-acquire to succeed: \(secondResp)")
        }

        XCTAssertEqual(second.leaseId, first.leaseId)
        XCTAssertEqual(second.virtualDisplayId, first.virtualDisplayId)
        XCTAssertEqual(second.bounds, first.bounds)
        XCTAssertEqual(second.expiresAt, f.clock.now().addingTimeInterval(600))
        XCTAssertGreaterThan(second.expiresAt, first.expiresAt)

        let createCount = await f.displayHost.createCallCount
        XCTAssertEqual(createCount, 1, "Idempotent re-acquire must NOT recreate the virtual display")
        XCTAssertEqual(f.unlock.callCount, 1)
        XCTAssertEqual(f.curtain.showCallCount, 1)
        XCTAssertEqual(f.locker.lockScreenCallCount, 0)
    }

    func testTaskExpiryAndProcessExitLeaveOtherTaskRunning() async {
        let watcher = MockProcessWatcher()
        let f = makeFixture(processWatcher: watcher)
        let shortRequest = IPCRequest.acquire(ttlSeconds: 5, watchPid: 111, taskName: "日程", agentId: "agent")
        let watchedRequest = IPCRequest.acquire(ttlSeconds: 30, watchPid: 222, taskName: "报表", agentId: "agent")
        guard case let .acquire(short) = await f.stateMachine.handle(shortRequest),
              case let .acquire(watched) = await f.stateMachine.handle(watchedRequest),
              case let .acquire(long) = await f.stateMachine.handle(watchedRequest) else {
            return XCTFail("Three independent requests must all receive leases")
        }
        XCTAssertNotEqual(watched.leaseId, long.leaseId, "Identical task descriptions do not identify a lease")
        // Give the last task a separate lifetime from the process we will simulate exiting.
        _ = await f.stateMachine.handle(.release(leaseId: long.leaseId))
        guard case let .acquire(remaining) = await f.stateMachine.handle(.acquire(ttlSeconds: 5, taskName: "发布", agentId: "reviewer")) else {
            return XCTFail("Expected remaining lease")
        }
        let renewed = await f.stateMachine.handle(.heartbeat(leaseId: remaining.leaseId, ttlSeconds: 600))
        XCTAssertTrue(renewed.isOK)
        f.clock.advance(by: 6)
        let expired = await waitUntil {
            let snapshot = await f.stateMachine.snapshot()
            return !snapshot.activeLeases.contains(where: { $0.leaseId == short.leaseId })
        }
        XCTAssertTrue(expired)
        watcher.simulateExit(pid: 222)
        let exited = await waitUntil {
            await f.stateMachine.snapshot().activeLeases.map(\.leaseId) == [remaining.leaseId]
        }
        XCTAssertTrue(exited)
        XCTAssertEqual(f.locker.lockScreenCallCount, 0)
        XCTAssertTrue(f.caffeinate.isRunning)
        let lastRelease = await f.stateMachine.handle(.release(leaseId: remaining.leaseId))
        XCTAssertTrue(lastRelease.isOK)
        XCTAssertEqual(f.locker.lockScreenCallCount, 1)
    }

    func testAuthenticatedLocalTakeoverRevokesEveryTask() async {
        let f = makeFixture()
        guard case let .acquire(first) = await f.stateMachine.handle(.acquire()),
              case let .acquire(second) = await f.stateMachine.handle(.acquire()) else {
            return XCTFail("Expected two leases")
        }
        XCTAssertNotEqual(first.leaseId, second.leaseId)
        f.curtain.emit(.localUserUnlocked)
        let finished = await waitUntil { await f.stateMachine.snapshot().activeLeases.isEmpty }
        XCTAssertTrue(finished)
        for id in [first.leaseId, second.leaseId] {
            let result = await f.stateMachine.handle(.heartbeat(leaseId: id))
            XCTAssertEqual(result.errorCode, .revokedByLocalUser)
        }
        XCTAssertEqual(f.locker.lockScreenCallCount, 0)
    }

    func testRealShortLivedSubprocessWatchPidExitTriggersPromptTeardownAndLock() async throws {
        let realWatcher = KqueueProcessWatcher()
        let f = makeFixture(ttlCheckInterval: 5.0, processWatcher: realWatcher)

        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["0.2"]
        let childExited = expectation(description: "Watched child exited")
        child.terminationHandler = { _ in childExited.fulfill() }
        try child.run()
        let childPID = child.processIdentifier

        let acquireResp = await f.stateMachine.handle(.acquire(ttlSeconds: 300, watchPid: childPID))
        XCTAssertTrue(acquireResp.isOK, "Acquire with watchPid failed: \(acquireResp)")

        let start = Date()
        let lockedAfterExit = await waitUntil(timeoutSeconds: 1.5) {
            let snap = await f.stateMachine.snapshot()
            return snap.phase == .idle && f.locker.lockScreenCallCount == 1
        }
        let elapsed = Date().timeIntervalSince(start)
        await fulfillment(of: [childExited], timeout: 2)

        XCTAssertTrue(lockedAfterExit, "Exiting watchPid must trigger teardown and lock promptly")
        XCTAssertLessThan(elapsed, 1.0, "Expected kqueue exit detection and lock in <1s, took \(elapsed)s")

        let snap = await f.stateMachine.snapshot()
        XCTAssertEqual(snap.lastRevocationReason, .watchedProcessExited)
        XCTAssertFalse(f.caffeinate.isRunning)
        let destroyCount = await f.displayHost.destroyCallCount
        XCTAssertEqual(destroyCount, 1)
        XCTAssertEqual(f.curtain.hideCallCount, 1)
    }

    func testLocalUserTakeoverRevokesLeaseWithoutLockingScreen() async {
        let f = makeFixture()

        let acquireResp = await f.stateMachine.handle(.acquire(ttlSeconds: 300))
        guard case let .acquire(acquired) = acquireResp else {
            return XCTFail("Acquire failed: \(acquireResp)")
        }

        // Simulate local user unlocking via Mac login password
        f.curtain.emit(.localUserUnlocked)

        let revoked = await waitUntil(timeoutSeconds: 1.5) {
            let snap = await f.stateMachine.snapshot()
            return snap.phase == .idle && snap.lastRevocationReason == .localUserTakeover
        }
        XCTAssertTrue(revoked)

        // CRITICAL: local takeover must NEVER call SystemLocker
        XCTAssertEqual(f.locker.lockScreenCallCount, 0)
        XCTAssertEqual(f.locker.lockScreenImmediateSyncCallCount, 0)
        XCTAssertFalse(f.caffeinate.isRunning)
        XCTAssertEqual(f.curtain.hideCallCount, 1)
        let destroyCount = await f.displayHost.destroyCallCount
        XCTAssertEqual(destroyCount, 1)

        // Subsequent agent commands must receive REVOKED_BY_LOCAL_USER
        let hbResp = await f.stateMachine.handle(.heartbeat(leaseId: acquired.leaseId, ttlSeconds: 300))
        XCTAssertEqual(hbResp.errorCode, .revokedByLocalUser)

        let shotResp = await f.stateMachine.handle(.screenshot(outPath: "/tmp/after_takeover.png"))
        XCTAssertEqual(shotResp.errorCode, .revokedByLocalUser)

        let moveResp = await f.stateMachine.handle(.moveWindow(app: "Finder"))
        XCTAssertEqual(moveResp.errorCode, .revokedByLocalUser)

        let relResp = await f.stateMachine.handle(.release(leaseId: acquired.leaseId))
        XCTAssertEqual(relResp.errorCode, .revokedByLocalUser)
        XCTAssertEqual(f.locker.lockScreenCallCount, 0)
    }

    func testLocalUserTakeoverMidTeardownReentrancyDoesNotLockOrBreakInvariants() async {
        let f = makeFixture()
        await f.displayHost.setDestroyDelayNanoseconds(120_000_000)

        let acquireResp = await f.stateMachine.handle(.acquire(ttlSeconds: 300))
        guard case let .acquire(acquired) = acquireResp else {
            return XCTFail("Acquire failed: \(acquireResp)")
        }

        // Trigger local takeover; destroyVirtualDisplay will suspend for 120ms.
        f.curtain.emit(.localUserUnlocked)

        // Wait until destroyVirtualDisplay has started so we hit the actor mid-suspension.
        let startedDestroy = await waitUntil(timeoutSeconds: 1.0, pollIntervalNanoseconds: 5_000_000) {
            await f.displayHost.destroyCallCount == 1
        }
        XCTAssertTrue(startedDestroy)

        // Concurrent non-force release & acquire during teardown MUST return REVOKED_BY_LOCAL_USER and NEVER lock.
        let midRelease = await f.stateMachine.handle(.release(leaseId: acquired.leaseId, force: false))
        XCTAssertEqual(midRelease.errorCode, .revokedByLocalUser)
        XCTAssertEqual(f.locker.lockScreenCallCount, 0)

        let midAcquire = await f.stateMachine.handle(.acquire(ttlSeconds: 300))
        XCTAssertEqual(midAcquire.errorCode, .revokedByLocalUser)
        XCTAssertEqual(f.locker.lockScreenCallCount, 0)

        // Wait for cleanup to finish and confirm lock was never invoked.
        let finished = await waitUntil(timeoutSeconds: 1.5) {
            f.curtain.hideCallCount == 1 && !f.caffeinate.isRunning
        }
        XCTAssertTrue(finished)
        XCTAssertEqual(f.locker.lockScreenCallCount, 0)
        XCTAssertEqual(f.locker.lockScreenImmediateSyncCallCount, 0)
    }

    func testKqueueProcessWatcherDroppedTokenDeallocatesWithoutCancel() async throws {
        final class DeinitProbe: @unchecked Sendable {
            private let onDeinit: @Sendable () -> Void
            init(onDeinit: @escaping @Sendable () -> Void) {
                self.onDeinit = onDeinit
            }
            deinit {
                onDeinit()
            }
        }

        final class AtomicFlag: @unchecked Sendable {
            private let lock = NSLock()
            private var value = false
            func set() { lock.withLock { value = true } }
            var isSet: Bool { lock.withLock { value } }
        }

        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["10"]
        let childExited = expectation(description: "Test child exited")
        child.terminationHandler = { _ in childExited.fulfill() }
        try child.run()

        let watcher = KqueueProcessWatcher()
        let probeDeallocated = AtomicFlag()
        weak var weakToken: AnyObject?

        do {
            let probe = DeinitProbe {
                probeDeallocated.set()
            }
            let token: any ProcessWatchToken = watcher.watch(pid: child.processIdentifier) {
                _ = probe
            }
            let tokenObject = token as AnyObject
            weakToken = tokenObject
            XCTAssertNotNil(weakToken, "Expected live weak reference to ProcessWatchToken before dropping")
            // Intentionally drop `token` at scope exit WITHOUT calling `token.cancel()`.
        }

        // Token itself must deallocate immediately once caller drops it (no strong retain cycle with DispatchSource).
        XCTAssertNil(weakToken, "Dropped ProcessWatchToken leaked (retain cycle with DispatchSourceProcess)")

        // Cancelled DispatchSourceProcess must also release its event handler closure & captured probe.
        let closureReleased = await waitUntil(timeoutSeconds: 1.5) {
            probeDeallocated.isSet
        }
        XCTAssertTrue(closureReleased, "onExit closure was not released after ProcessWatchToken deinit cancelled source")
        if child.isRunning { child.terminate() }
        await fulfillment(of: [childExited], timeout: 2)
    }

    func testBoundedRevokedByLocalUserLeaseIdsFIFOEvictionAt64() async {
        let f = makeFixture()
        let totalTakeovers = 70
        let fifoCap = 64
        var revokedLeaseIDs: [String] = []
        revokedLeaseIDs.reserveCapacity(totalTakeovers)

        for cycle in 0..<totalTakeovers {
            let acqResp = await f.stateMachine.handle(.acquire(ttlSeconds: 300))
            guard case let .acquire(acquired) = acqResp else {
                return XCTFail("Acquire failed on cycle \(cycle): \(acqResp)")
            }
            revokedLeaseIDs.append(acquired.leaseId)

            f.curtain.emit(.localUserUnlocked)
            let expectedHides = cycle + 1
            let tornDown = await waitUntil(timeoutSeconds: 1.5, pollIntervalNanoseconds: 2_000_000) {
                let snap = await f.stateMachine.snapshot()
                return snap.phase == .idle && f.curtain.hideCallCount == expectedHides
            }
            XCTAssertTrue(tornDown, "Local user takeover did not finish on cycle \(cycle)")
        }

        // No locks should have been triggered across all 70 local user takeovers.
        XCTAssertEqual(f.locker.lockScreenCallCount, 0)

        // Run one normal acquire + explicit release so `lastRevocationReason` transitions to `.explicitRelease`
        // (isolating the bounded `revokedByLocalUserLeaseIds` set lookup from the `lastRevocationReason` fallback).
        let finalAcquire = await f.stateMachine.handle(.acquire(ttlSeconds: 300))
        guard case let .acquire(finalLease) = finalAcquire else {
            return XCTFail("Final acquire failed: \(finalAcquire)")
        }
        let finalRelease = await f.stateMachine.handle(.release(leaseId: finalLease.leaseId))
        XCTAssertTrue(finalRelease.isOK)
        XCTAssertEqual(f.locker.lockScreenCallCount, 1)

        // Oldest 6 lease IDs (indices 0..<6) must be evicted at the 64-entry FIFO cap.
        let evictedCount = totalTakeovers - fifoCap
        for idx in 0..<evictedCount {
            let resp = await f.stateMachine.handle(.heartbeat(leaseId: revokedLeaseIDs[idx], ttlSeconds: 300))
            XCTAssertEqual(
                resp.errorCode,
                .noActiveLease,
                "Expected oldest revoked lease #\(idx) (\(revokedLeaseIDs[idx])) to be evicted beyond 64-entry cap"
            )
        }

        // Newest 64 lease IDs (indices 6..<70) must still return REVOKED_BY_LOCAL_USER.
        for idx in evictedCount..<totalTakeovers {
            let resp = await f.stateMachine.handle(.heartbeat(leaseId: revokedLeaseIDs[idx], ttlSeconds: 300))
            XCTAssertEqual(
                resp.errorCode,
                .revokedByLocalUser,
                "Expected recent revoked lease #\(idx) (\(revokedLeaseIDs[idx])) to remain tracked within 64-entry cap"
            )
        }
    }

    func testThreeConsecutiveWrongPasswordsLocksScreen() async {
        let f = makeFixture()

        let acquireResp = await f.stateMachine.handle(.acquire(ttlSeconds: 300))
        XCTAssertTrue(acquireResp.isOK)

        f.curtain.emit(.maxPasswordAttemptsExceeded)

        let locked = await waitUntil(timeoutSeconds: 1.5) {
            let snap = await f.stateMachine.snapshot()
            return snap.phase == .idle && f.locker.lockScreenCallCount == 1
        }
        XCTAssertTrue(locked, "3 wrong password attempts must tear down and lock screen")

        let snap = await f.stateMachine.snapshot()
        XCTAssertEqual(snap.lastRevocationReason, .localAuthFailedMaxAttempts)
        XCTAssertFalse(f.caffeinate.isRunning)
        XCTAssertEqual(f.curtain.hideCallCount, 1)
        let destroyCount = await f.displayHost.destroyCallCount
        XCTAssertEqual(destroyCount, 1)
    }

    func testNotOnConsoleRejectedWithoutSideEffects() async {
        let f = makeFixture(onConsole: false, screenLocked: true)

        let resp = await f.stateMachine.handle(.acquire(ttlSeconds: 300))
        XCTAssertEqual(resp.errorCode, .notOnConsole)
        XCTAssertEqual(f.unlock.callCount, 0)
        XCTAssertEqual(f.curtain.showCallCount, 0)
        let createCount = await f.displayHost.createCallCount
        XCTAssertEqual(createCount, 0)
        XCTAssertEqual(f.locker.lockScreenCallCount, 0)
    }

    func testTTLValidationBoundsAndMilestone3ShortTTL() async {
        let f = makeFixture()

        let tooSmall = await f.stateMachine.handle(.acquire(ttlSeconds: 4))
        XCTAssertEqual(tooSmall.errorCode, .invalidTTL)

        let tooLarge = await f.stateMachine.handle(.acquire(ttlSeconds: 1801))
        XCTAssertEqual(tooLarge.errorCode, .invalidTTL)

        // Milestone 3 explicitly uses `--ttl 15`
        let shortTTL = await f.stateMachine.handle(.acquire(ttlSeconds: 15))
        guard case let .acquire(acquired) = shortTTL else {
            return XCTFail("Expected ttl=15 to succeed, got \(shortTTL)")
        }

        let badHeartbeatLow = await f.stateMachine.handle(.heartbeat(leaseId: acquired.leaseId, ttlSeconds: 4))
        XCTAssertEqual(badHeartbeatLow.errorCode, .invalidTTL)

        let badHeartbeatHigh = await f.stateMachine.handle(.heartbeat(leaseId: acquired.leaseId, ttlSeconds: 1801))
        XCTAssertEqual(badHeartbeatHigh.errorCode, .invalidTTL)

        let maxHeartbeat = await f.stateMachine.handle(.heartbeat(leaseId: acquired.leaseId, ttlSeconds: 1800))
        XCTAssertTrue(maxHeartbeat.isOK)

        _ = await f.stateMachine.handle(.release(leaseId: acquired.leaseId))
    }

    func testUnlockFailureAndDisplayFailureRollbackAndLock() async {
        // Case 1: UnlockEngine throws unlockFailed
        let f1 = makeFixture(unlockError: DaemonError.unlockFailed("loginwindow timeout"))
        let resp1 = await f1.stateMachine.handle(.acquire(ttlSeconds: 300))
        XCTAssertEqual(resp1.errorCode, .unlockFailed)
        XCTAssertEqual(f1.locker.lockScreenCallCount, 1)
        let snap1 = await f1.stateMachine.snapshot()
        XCTAssertEqual(snap1.phase, .idle)
        XCTAssertEqual(snap1.lastRevocationReason, .unlockFailed)

        // Case 2: VirtualDisplay creation fails after curtain is already mounted
        let f2 = makeFixture(createDisplayError: DaemonError.virtualDisplayFailed("CGVirtualDisplay failed"))
        let resp2 = await f2.stateMachine.handle(.acquire(ttlSeconds: 300))
        XCTAssertEqual(resp2.errorCode, .virtualDisplayFailed)
        XCTAssertEqual(f2.curtain.showCallCount, 1)
        XCTAssertEqual(f2.curtain.hideCallCount, 1)
        XCTAssertEqual(f2.locker.lockScreenCallCount, 1)
        let snap2 = await f2.stateMachine.snapshot()
        XCTAssertEqual(snap2.phase, .idle)
    }

    func testReleaseMismatchAndForceRelease() async {
        let f = makeFixture()

        // Release while idle without --force
        let idleRelease = await f.stateMachine.handle(.release(leaseId: nil, force: false))
        XCTAssertEqual(idleRelease.errorCode, .noActiveLease)
        XCTAssertEqual(f.locker.lockScreenCallCount, 0)

        // Acquire then try wrong leaseId without --force
        let acquireResp = await f.stateMachine.handle(.acquire(ttlSeconds: 300))
        XCTAssertTrue(acquireResp.isOK)

        let mismatchResp = await f.stateMachine.handle(.release(leaseId: "lease_wrong", force: false))
        XCTAssertEqual(mismatchResp.errorCode, .leaseMismatch)
        XCTAssertEqual(f.locker.lockScreenCallCount, 0)

        // Force release with mismatched leaseId succeeds and locks
        let forceResp = await f.stateMachine.handle(.release(leaseId: "lease_wrong", force: true))
        guard case let .release(rel1) = forceResp else {
            return XCTFail("Expected force release success, got \(forceResp)")
        }
        XCTAssertTrue(rel1.released)
        XCTAssertTrue(rel1.screenLocked)
        XCTAssertEqual(f.locker.lockScreenCallCount, 1)

        // Force release while already idle still enforces lock screen
        let idleForceResp = await f.stateMachine.handle(.release(leaseId: nil, force: true))
        guard case let .release(rel2) = idleForceResp else {
            return XCTFail("Expected idle force release success, got \(idleForceResp)")
        }
        XCTAssertTrue(rel2.released)
        XCTAssertTrue(rel2.screenLocked)
        XCTAssertEqual(f.locker.lockScreenCallCount, 2)
    }

    func testEmergencyLockOnSignalSync() async {
        let f = makeFixture()

        // While idle, emergencyLockOnSignalSync is a no-op
        f.stateMachine.emergencyLockOnSignalSync()
        XCTAssertEqual(f.locker.lockScreenImmediateSyncCallCount, 0)

        // While active, emergencyLockOnSignalSync stops caffeinate & locks synchronously once
        let acq = await f.stateMachine.handle(.acquire(ttlSeconds: 300))
        XCTAssertTrue(acq.isOK)
        XCTAssertTrue(f.caffeinate.isRunning)

        f.stateMachine.emergencyLockOnSignalSync()
        XCTAssertFalse(f.caffeinate.isRunning)
        XCTAssertEqual(f.locker.lockScreenImmediateSyncCallCount, 1)

        // Repeated call does not double-trigger
        f.stateMachine.emergencyLockOnSignalSync()
        XCTAssertEqual(f.locker.lockScreenImmediateSyncCallCount, 1)
    }

    // MARK: - SystemLocker Unit Tests (100% Mocked, Zero Live Lock)

    func testSystemLockerImmediateAndFallbackPaths() async {
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func inc() { lock.lock(); value += 1; lock.unlock() }
            var count: Int { lock.lock(); defer { lock.unlock() }; return value }
        }

        // 1. Immediate lock succeeds and screen transitions to locked
        let session1 = MockSessionStateProvider(onConsole: true, screenLocked: false, screenLockedSequence: [false, true])
        let fallback1 = Counter()
        let locker1 = SystemLocker(
            sessionState: session1,
            lockImmediate: { true },
            fallbackLock: { fallback1.inc() },
            pollIntervalNanoseconds: 5_000_000,
            maxPollDuration: 0.2
        )
        let res1 = await locker1.lockScreen()
        XCTAssertTrue(res1)
        XCTAssertEqual(fallback1.count, 0)

        // 2. Immediate symbol unavailable -> invokes fallback which locks screen
        let session2 = MockSessionStateProvider(onConsole: true, screenLocked: false)
        let fallback2 = Counter()
        let locker2 = SystemLocker(
            sessionState: session2,
            lockImmediate: { false },
            fallbackLock: {
                fallback2.inc()
                session2.screenLocked = true
            },
            pollIntervalNanoseconds: 5_000_000,
            maxPollDuration: 0.2
        )
        let res2 = await locker2.lockScreen()
        XCTAssertTrue(res2)
        XCTAssertEqual(fallback2.count, 1)

        // 3. Immediate returns true but screen never locks -> falls back after poll timeout
        let session3 = MockSessionStateProvider(onConsole: true, screenLocked: false)
        let fallback3 = Counter()
        let locker3 = SystemLocker(
            sessionState: session3,
            lockImmediate: { true },
            fallbackLock: { fallback3.inc() },
            pollIntervalNanoseconds: 5_000_000,
            maxPollDuration: 0.04
        )
        let res3 = await locker3.lockScreen()
        XCTAssertFalse(res3)
        XCTAssertEqual(fallback3.count, 1)

        // 4. Synchronous fallback when immediate returns false
        let fallback4 = Counter()
        let locker4 = SystemLocker(
            sessionState: MockSessionStateProvider(onConsole: true, screenLocked: false),
            lockImmediate: { false },
            fallbackLock: { fallback4.inc() }
        )
        _ = locker4.lockScreenImmediateSync()
        XCTAssertEqual(fallback4.count, 1)
    }

    // MARK: - UnlockEngine Unit Tests (100% Mocked, Zero Live HID/Caffeinate)

    func testUnlockEngineNotOnConsoleThrowsErrNotOnConsole() async {
        let session = MockSessionStateProvider(onConsole: false, screenLocked: true)
        let creds = MockCredentialStore()
        final class Flag: @unchecked Sendable {
            private let lock = NSLock()
            private var value = false
            func set() { lock.lock(); value = true; lock.unlock() }
            var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
        }
        let wakeCalled = Flag()
        let injectCalled = Flag()

        let engine = UnlockEngine(
            sessionState: session,
            credentialStore: creds,
            wakeDisplay: { wakeCalled.set() },
            injectKeystrokes: { _ in injectCalled.set() },
            postWakeDelayNanoseconds: 0,
            pollIntervalNanoseconds: 5_000_000,
            unlockTimeoutSeconds: 0.1
        )

        do {
            try await engine.ensureUnlocked()
            XCTFail("Expected ERR_NOT_ON_CONSOLE")
        } catch let error as DaemonError {
            XCTAssertEqual(error.code, .notOnConsole)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        XCTAssertFalse(wakeCalled.isSet)
        XCTAssertFalse(injectCalled.isSet)
        XCTAssertEqual(creds.loadPasswordCallCount, 0)
    }

    func testUnlockEngineAlreadyUnlockedSkipsKeystrokeInjection() async throws {
        let session = MockSessionStateProvider(onConsole: true, screenLocked: false)
        let creds = MockCredentialStore()
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func inc() { lock.lock(); value += 1; lock.unlock() }
            var count: Int { lock.lock(); defer { lock.unlock() }; return value }
        }
        let wakeCount = Counter()
        let injectCount = Counter()

        let engine = UnlockEngine(
            sessionState: session,
            credentialStore: creds,
            wakeDisplay: { wakeCount.inc() },
            injectKeystrokes: { _ in injectCount.inc() },
            postWakeDelayNanoseconds: 0,
            pollIntervalNanoseconds: 5_000_000,
            unlockTimeoutSeconds: 0.1
        )

        try await engine.ensureUnlocked()
        XCTAssertEqual(wakeCount.count, 1)
        XCTAssertEqual(injectCount.count, 0)
        XCTAssertEqual(creds.loadPasswordCallCount, 0)
    }

    func testUnlockEngineLockedInjectsKeystrokesAndSucceedsOnPoll() async throws {
        // Sequence: initial locked check -> true; immediate check after inject -> true; first poll -> false!
        let session = MockSessionStateProvider(
            onConsole: true,
            screenLocked: true,
            screenLockedSequence: [true, true, false]
        )
        let creds = MockCredentialStore(storedPassword: "P@ssw0rd!2026")
        final class CapturedUnits: @unchecked Sendable {
            private let lock = NSLock()
            private var units: [UniChar] = []
            func set(_ u: [UniChar]) { lock.lock(); units = u; lock.unlock() }
            var value: [UniChar] { lock.lock(); defer { lock.unlock() }; return units }
        }
        let captured = CapturedUnits()

        let engine = UnlockEngine(
            sessionState: session,
            credentialStore: creds,
            wakeDisplay: {},
            injectKeystrokes: { units in
                captured.set(units)
            },
            postWakeDelayNanoseconds: 0,
            pollIntervalNanoseconds: 10_000_000,
            unlockTimeoutSeconds: 0.5
        )

        try await engine.ensureUnlocked()
        XCTAssertEqual(creds.loadPasswordCallCount, 1)
        XCTAssertEqual(String(utf16CodeUnits: captured.value, count: captured.value.count), "P@ssw0rd!2026")
    }

    func testUnlockEngineTimeoutThrowsUnlockFailed() async {
        let session = MockSessionStateProvider(onConsole: true, screenLocked: true)
        let creds = MockCredentialStore(storedPassword: "wrong-or-stuck")

        let engine = UnlockEngine(
            sessionState: session,
            credentialStore: creds,
            wakeDisplay: {},
            injectKeystrokes: { _ in },
            postWakeDelayNanoseconds: 0,
            pollIntervalNanoseconds: 10_000_000,
            unlockTimeoutSeconds: 0.06
        )

        do {
            try await engine.ensureUnlocked()
            XCTFail("Expected ERR_UNLOCK_FAILED on timeout")
        } catch let error as DaemonError {
            XCTAssertEqual(error.code, .unlockFailed)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}
