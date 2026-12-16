// Sources/GMSDaemonCore/LeaseStateMachine.swift
import AppKit
import Darwin
import Foundation
import SharedProtocol
import OSLog

/// Core actor managing the GUI lease lifecycle (`idle -> unlocking -> active -> locking -> idle`),
/// idempotent acquisition, TTL watchdog, `watchPid` process monitoring, privacy curtain events,
/// and synchronous signal / system-sleep emergency locking.
public actor LeaseStateMachine: IPCRequestHandling {
    // MARK: - Concurrency-Safe Nonisolated Helpers

    /// NSLock-protected guard enabling synchronous teardown of `caffeinate` and immediate screen
    /// locking from POSIX signal handlers and `NSWorkspace.willSleepNotification` without hopping
    /// onto the actor executor.
    private final class EmergencyLockGuard: @unchecked Sendable {
        private let lock = NSLock()
        private var isLeaseProtected: Bool = false
        private let caffeinateManager: any CaffeinateManaging
        private let systemLocker: any SystemLocking

        init(caffeinateManager: any CaffeinateManaging, systemLocker: any SystemLocking) {
            self.caffeinateManager = caffeinateManager
            self.systemLocker = systemLocker
        }

        func setProtected(_ protected: Bool) {
            lock.lock()
            isLeaseProtected = protected
            lock.unlock()
        }

        @discardableResult
        func triggerEmergencyLockIfNeeded() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard isLeaseProtected else {
                return false
            }

            // Trigger immediate screen lock FIRST so a slow or failing caffeinate stop can never delay lock.
            let locked = systemLocker.lockScreenImmediateSync()
            caffeinateManager.stop()
            if locked { isLeaseProtected = false }
            return locked
        }
    }

    /// Holds TTL timer and process watch token in a lock-protected Sendable box so `actor deinit`
    /// can cleanly cancel all background sources without accessing actor-isolated state.
    private final class WatchdogBox: @unchecked Sendable {
        private let lock = NSLock()
        private var ttlTimer: DispatchSourceTimer?
        private var processWatchTokens: [String: any ProcessWatchToken] = [:]

        func replaceTTLTimer(_ timer: DispatchSourceTimer?) {
            let oldTimer: DispatchSourceTimer?
            lock.lock()
            oldTimer = ttlTimer
            ttlTimer = timer
            lock.unlock()

            oldTimer?.cancel()
        }

        func setProcessWatchToken(_ token: (any ProcessWatchToken)?, for leaseId: String) {
            let oldToken: (any ProcessWatchToken)?
            lock.lock()
            oldToken = processWatchTokens[leaseId]
            processWatchTokens[leaseId] = token
            lock.unlock()

            oldToken?.cancel()
        }

        func cancelAll() {
            lock.lock()
            let oldTimer = ttlTimer
            ttlTimer = nil
            let oldTokens = processWatchTokens
            processWatchTokens.removeAll()
            lock.unlock()

            oldTimer?.cancel()
            for token in oldTokens.values { token.cancel() }
        }

        deinit {
            cancelAll()
        }
    }

    /// Holds POSIX signal DispatchSources and `NSWorkspace.willSleepNotification` observer cleanly.
    private final class LifecycleHooksBox: @unchecked Sendable {
        private let lock = NSLock()
        private var installed = false
        private var signalSources: [DispatchSourceSignal] = []
        private var sleepObserver: (any NSObjectProtocol)?

        func installIfNeeded(
            signalQueue: DispatchQueue,
            onSignal: @escaping @Sendable (Int32) -> Void,
            onWillSleep: @escaping @Sendable () -> Void
        ) {
            lock.lock()
            if installed {
                lock.unlock()
                return
            }
            installed = true

            var createdSources: [DispatchSourceSignal] = []
            for sig in [SIGTERM, SIGINT, SIGHUP] {
                Darwin.signal(sig, SIG_IGN)
                let source = DispatchSource.makeSignalSource(signal: sig, queue: signalQueue)
                source.setEventHandler {
                    onSignal(sig)
                }
                source.resume()
                createdSources.append(source)
            }
            signalSources = createdSources

            let observer = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.willSleepNotification,
                object: nil,
                queue: nil
            ) { _ in
                onWillSleep()
            }
            sleepObserver = observer
            lock.unlock()
        }

        func uninstall() {
            let sourcesToCancel: [DispatchSourceSignal]
            let observerToRemove: (any NSObjectProtocol)?

            lock.lock()
            sourcesToCancel = signalSources
            signalSources = []
            observerToRemove = sleepObserver
            sleepObserver = nil
            installed = false
            lock.unlock()

            for source in sourcesToCancel {
                source.cancel()
            }
            if let observerToRemove {
                NSWorkspace.shared.notificationCenter.removeObserver(observerToRemove)
            }
        }

        deinit {
            uninstall()
        }
    }

    // MARK: - Dependencies

    private let permissions: (any SetupChecking)?
    private var stoppingUntil: ContinuousClock.Instant?
    private let sessionState: any SessionStateProviding
    private let unlockController: any UnlockControlling
    private let virtualDisplayHost: any VirtualDisplayHosting
    private let privacyCurtain: any PrivacyCurtainControlling
    private let caffeinateManager: any CaffeinateManaging
    private let processWatcher: any ProcessWatching
    private let systemLocker: any SystemLocking
    private let daemonPID: Int32
    private let ttlCheckInterval: TimeInterval
    private let now: @Sendable () -> Date

    private let emergencyGuard: EmergencyLockGuard
    private let watchdogBox = WatchdogBox()
    private let lifecycleHooksBox = LifecycleHooksBox()
    private let timerQueue = DispatchQueue(label: "net.lesir.gms.lease-ttl-watchdog", qos: .userInitiated)
    private let signalQueue = DispatchQueue(label: "net.lesir.gms.signal-lifecycle", qos: .userInteractive)

    // MARK: - Actor-Isolated State

    private static let maxTrackedRevokedLeaseIDs: Int = 64

    private var phase: LeasePhase = .idle
    // Keep enough room for all labels, including JSON escaping, in one IPC status response.
    private static let maxLeases = 32
    private static let logger = Logger(subsystem: "net.lesir.gms", category: "leases")
    private var activeLeases: [ActiveLeaseInfo] = []
    private struct PendingAcquisition {
        let request: IPCRequest
        let ttl: Int
        let continuation: CheckedContinuation<IPCResponse, Never>
    }
    private var pendingAcquisitions: [UInt64: [PendingAcquisition]] = [:]
    private var lastRevocationReason: LeaseRevocationReason?
    private var revokedByLocalUserLeaseIds: Set<String> = []
    private var revokedByLocalUserLeaseIdOrder: [String] = []
    private var isLocalTakeoverCleaningUp: Bool = false
    private var acquisitionTask: Task<IPCResponse, Never>?
    private struct DisplayCommand {
        let leaseId: String?
        let task: Task<IPCResponse, Never>
    }
    private var displayCommands: [UUID: DisplayCommand] = [:]
    private var releaseWaiters: [CheckedContinuation<Bool, Never>] = []
    private var pendingRelock: (curtainGeneration: UInt64, reason: LeaseRevocationReason)?
    private var generation: UInt64 = 0
    private var onSnapshotChange: (@Sendable (DaemonStateSnapshot) -> Void)?

    // MARK: - Initializer & Deinit

    public init(
        sessionState: any SessionStateProviding,
        unlockController: any UnlockControlling,
        virtualDisplayHost: any VirtualDisplayHosting,
        privacyCurtain: any PrivacyCurtainControlling,
        caffeinateManager: any CaffeinateManaging,
        processWatcher: any ProcessWatching,
        systemLocker: any SystemLocking,
        permissions: (any SetupChecking)? = nil,
        daemonPID: Int32 = getpid(),
        ttlCheckInterval: TimeInterval = 1.0,
        now: @escaping @Sendable () -> Date = { Date() },
        onSnapshotChange: (@Sendable (DaemonStateSnapshot) -> Void)? = nil
    ) {
        self.permissions = permissions
        self.sessionState = sessionState
        self.unlockController = unlockController
        self.virtualDisplayHost = virtualDisplayHost
        self.privacyCurtain = privacyCurtain
        self.caffeinateManager = caffeinateManager
        self.processWatcher = processWatcher
        self.systemLocker = systemLocker
        self.daemonPID = daemonPID
        self.ttlCheckInterval = ttlCheckInterval
        self.now = now
        self.onSnapshotChange = onSnapshotChange
        self.emergencyGuard = EmergencyLockGuard(
            caffeinateManager: caffeinateManager,
            systemLocker: systemLocker
        )
    }

    deinit {
        watchdogBox.cancelAll()
        lifecycleHooksBox.uninstall()
    }

    // MARK: - Public Inspection & Lifecycle API

    public func snapshot() -> DaemonStateSnapshot {
        DaemonStateSnapshot(
            phase: phase,
            activeLeases: activeLeases,
            lastRevocationReason: lastRevocationReason,
            updatedAt: now()
        )
    }

    public func setOnSnapshotChange(_ handler: (@Sendable (DaemonStateSnapshot) -> Void)?) {
        self.onSnapshotChange = handler
    }

    /// Registers POSIX `SIGTERM`, `SIGINT`, `SIGHUP` signal sources and `NSWorkspace.willSleepNotification`
    /// so an active or unlocking lease synchronously terminates `caffeinate` and locks the screen.
    public func installSystemLifecycleHooks() {
        lifecycleHooksBox.installIfNeeded(
            signalQueue: signalQueue,
            onSignal: { [weak self] sig in
                self?.emergencyLockOnSignalSync()
                Darwin.signal(sig, SIG_DFL)
                Darwin.raise(sig)
            },
            onWillSleep: { [weak self] in
                guard let self else { return }
                self.emergencyLockOnSignalSync()
                Task {
                    await self.handleSystemSleepTeardown()
                }
            }
        )
    }

    /// Synchronously stops `caffeinate` and triggers immediate screen lock if a lease is currently
    /// active, unlocking, or mid-locking. Safe to invoke from signal or `willSleep` handlers.
    nonisolated public func emergencyLockOnSignalSync() {
        _ = emergencyGuard.triggerEmergencyLockIfNeeded()
    }

    // MARK: - IPCRequestHandling

    public func handle(_ request: IPCRequest) async -> IPCResponse {
        switch request.command {
        case .status:
            return await handleStatus()
        case .requestAccessibility, .requestScreenRecording:
            guard let permissions, phase == .idle else {
                return .error(.invalidRequest, message: "请在服务空闲时配置权限。")
            }
            await permissions.request(request.command)
            return await handleStatus()
        case .prepareStop:
            // Serialize maintenance with lease admission. An interrupted CLI cannot leave us paused.
            guard phase == .idle, !isLocalTakeoverCleaningUp else {
                return .error(.invalidRequest, message: "桌面仍在使用或正在清理，请稍后再试。")
            }
            stoppingUntil = .now + .seconds(10)
            return .status(screenLocked: sessionState.isScreenLocked(),
                           sessionOnConsole: sessionState.isSessionOnConsole(), activeLease: nil)
        case .acquire:
            let normalizedTask = request.taskName.flatMap { AgentIdentity.normalizeTaskDescription($0) }
            let normalizedAgent = request.agentId.flatMap {
                IPCConstants.isValidTaskLabel($0) ? AgentIdentity.canonicalDisplayName(for: $0) : nil
            }
            let task = normalizedTask ?? "-"
            let agent = normalizedAgent ?? "-"
            if let stoppingUntil, .now < stoppingUntil {
                Self.logger.notice("acquire failed task=\(task, privacy: .public) agent=\(agent, privacy: .public) code=\(IPCErrorCode.invalidRequest.rawValue, privacy: .public)")
                return .error(.invalidRequest, message: "服务正在维护，请稍后再试。")
            }
            if phase == .idle, let missing = permissions?.check().missing, !missing.isEmpty {
                Self.logger.notice("acquire failed task=\(task, privacy: .public) agent=\(agent, privacy: .public) code=\(IPCErrorCode.permissionDenied.rawValue, privacy: .public)")
                return .error(.permissionDenied, message: "待配置：" + missing.joined(separator: "、") + "。请运行 gms-cli setup。")
            }
            // Record submission even if unlock is interrupted before the service can respond.
            Self.logger.notice("acquire requested task=\(task, privacy: .public) agent=\(agent, privacy: .public) watchPid=\(request.watchPid ?? 0)")
            let response = await handleAcquire(request)
            if case let .acquire(lease) = response {
                Self.logger.notice("acquire granted task=\(task, privacy: .public) agent=\(agent, privacy: .public) lease=\(lease.leaseId, privacy: .public)")
            } else {
                Self.logger.notice("acquire failed task=\(task, privacy: .public) agent=\(agent, privacy: .public) code=\(response.errorCode?.rawValue ?? "-", privacy: .public)")
            }
            return response
        case .heartbeat:
            return handleHeartbeat(request)
        case .moveWindow, .screenshot:
            return await handleDisplayCommand(request)
        case .release:
            return await handleRelease(request)
        }
    }

    // MARK: - Command Handlers

    private func handleStatus() async -> IPCResponse {
        let observation = await sessionState.observeDesktop()
        return .status(
            screenLocked: observation.screenLocked,
            sessionOnConsole: observation.sessionOnConsole,
            activeLeases: activeLeases.map { $0.toDTO() },
            systemAsleep: observation.systemAsleep,
            displaysAsleep: observation.displaysAsleep,
            windowCaptureState: observation.windowCaptureState,
            setup: permissions?.check()
        )
    }

    private func handleAcquire(_ request: IPCRequest) async -> IPCResponse {
        let ttl = request.ttlSeconds ?? IPCConstants.defaultTTLSeconds
        guard IPCConstants.isValidTTL(ttl) else {
            return DaemonError.invalidTTL(ttl).toIPCResponse()
        }
        if let rawTask = request.taskName, AgentIdentity.normalizeTaskDescription(rawTask) == nil {
            return DaemonError.invalidRequest("Invalid taskName or agentId").toIPCResponse()
        }
        if let rawAgent = request.agentId {
            guard IPCConstants.isValidTaskLabel(rawAgent),
                  !rawAgent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return DaemonError.invalidRequest("Invalid taskName or agentId").toIPCResponse()
            }
        }
        if request.agentId != nil, request.taskName == nil {
            return DaemonError.invalidRequest("Missing taskName: provide a concise one-line task description").toIPCResponse()
        }

        switch phase {
        case .active:
            guard let desktop = activeLeases.first else {
                return DaemonError.internalError("No shared desktop for active tasks").toIPCResponse()
            }
            return registerLease(request, ttl: ttl, display: desktop.virtualDisplay, main: desktop.makeVirtualMain)

        case .unlocking:
            guard (pendingAcquisitions[generation]?.count ?? 0) + 1 < Self.maxLeases else {
                return DaemonError.invalidRequest("Too many active desktop tasks").toIPCResponse()
            }
            // Reserve the lease before returning any successful acquire to a client. A fast
            // first task may release while another caller is still reading its response.
            return await withCheckedContinuation { continuation in
                pendingAcquisitions[generation, default: []].append(
                    PendingAcquisition(request: request, ttl: ttl, continuation: continuation)
                )
            }

        case .locking:
            return DaemonError.internalError("Lease teardown is currently in progress; retry shortly").toIPCResponse()

        case .idle:
            if isLocalTakeoverCleaningUp {
                return DaemonError.revokedByLocalUser("Lease was revoked by local user authentication; cleanup in progress").toIPCResponse()
            }

            guard sessionState.isSessionOnConsole() else {
                return DaemonError.notOnConsole().toIPCResponse()
            }

            let opGeneration = advanceGeneration()
            phase = .unlocking
            lastRevocationReason = nil
            emergencyGuard.setProtected(true)
            notifySnapshot()

            let task = Task { await acquireDesktop(request, ttl: ttl, generation: opGeneration) }
            acquisitionTask = task
            let result = await task.value
            // Failure or interruption leaves no desktop on which queued callers can run.
            for waiting in pendingAcquisitions.removeValue(forKey: opGeneration) ?? [] {
                waiting.continuation.resume(returning: result)
            }
            if generation == opGeneration {
                acquisitionTask = nil
            }
            return result
        }
    }

    private func acquireDesktop(_ request: IPCRequest, ttl: Int, generation opGeneration: UInt64) async -> IPCResponse {
        var stage = AcquireStage.unlocking
        do {
            try Task.checkCancellation()
            try await unlockController.ensureUnlocked()
            if let interruptedResponse = checkAcquireInterrupted(expectedGeneration: opGeneration) {
                return interruptedResponse
            }

            // Mount privacy curtain immediately (<50ms window after unlock) before creating the virtual display.
            stage = .mountingCurtain
            try await privacyCurtain.show(excludingDisplayID: nil) { [weak self] event in
                guard let self else { return }
                Task {
                    await self.handlePrivacyCurtainEvent(event, expectedGeneration: opGeneration)
                }
            }
            if let interruptedResponse = checkAcquireInterrupted(expectedGeneration: opGeneration) {
                return interruptedResponse
            }

            stage = .creatingVirtualDisplay
            let makeVirtualMain = request.makeVirtualMain ?? false
            let displayInfo = try await virtualDisplayHost.createVirtualDisplay(makeMain: makeVirtualMain)
            if let interruptedResponse = checkAcquireInterrupted(expectedGeneration: opGeneration) {
                return interruptedResponse
            }

            stage = .configuringCurtain
            await privacyCurtain.updateExcludedDisplayID(displayInfo.displayID)
            if let interruptedResponse = checkAcquireInterrupted(expectedGeneration: opGeneration) {
                return interruptedResponse
            }

            stage = .startingCaffeinate
            try caffeinateManager.start(watchingPID: daemonPID)

            phase = .active
            let first = registerLease(request, ttl: ttl, display: displayInfo, main: makeVirtualMain)
            for waiting in pendingAcquisitions.removeValue(forKey: opGeneration) ?? [] {
                let result = registerLease(waiting.request, ttl: waiting.ttl, display: displayInfo, main: makeVirtualMain)
                waiting.continuation.resume(returning: result)
            }
            return first
        } catch {
            if generation != opGeneration {
                // Interrupted externally (e.g. local user takeover or forced release); avoid overriding that transition.
                if lastRevocationReason == .localUserTakeover {
                    return DaemonError.revokedByLocalUser().toIPCResponse()
                }
                return mapAcquireError(error, stage: stage).toIPCResponse()
            }

            acquisitionTask = nil
            _ = await teardownAndLock(reason: .unlockFailed)
            return mapAcquireError(error, stage: stage).toIPCResponse()
        }
    }

    private func registerLease(_ request: IPCRequest, ttl: Int, display: VirtualDisplayInfo, main: Bool) -> IPCResponse {
        let acquiredAt = now()
        let deadline = acquiredAt.addingTimeInterval(TimeInterval(ttl))
        let watchPid = request.watchPid.flatMap { $0 > 0 ? $0 : nil }
        let lease: ActiveLeaseInfo
        // Older clients used repeated acquire with their unique watched process as a heartbeat.
        if request.taskName == nil, request.agentId == nil, let watchPid,
           let index = activeLeases.firstIndex(where: { $0.watchPid == watchPid && $0.taskName == nil && $0.agentId == nil }) {
            activeLeases[index].expiresAt = deadline
            lease = activeLeases[index]
        } else {
            guard activeLeases.count < Self.maxLeases else {
                return DaemonError.invalidRequest("Too many active desktop tasks").toIPCResponse()
            }
            let canonicalTask = request.taskName.flatMap { AgentIdentity.normalizeTaskDescription($0) }
            let canonicalAgent = request.agentId.flatMap { AgentIdentity.canonicalDisplayName(for: $0) }
            lease = ActiveLeaseInfo(
                leaseId: makeLeaseID(), acquiredAt: acquiredAt, expiresAt: deadline,
                virtualDisplay: display, watchPid: watchPid, makeVirtualMain: main,
                taskName: canonicalTask, agentId: canonicalAgent
            )
            activeLeases.append(lease)
            if let watchPid { attachProcessWatcher(pid: watchPid, leaseId: lease.leaseId) }
        }
        scheduleNextExpiry()
        notifySnapshot()
        return .acquire(
            leaseId: lease.leaseId, expiresAt: lease.expiresAt,
            virtualDisplayId: display.displayID, bounds: display.bounds,
            taskName: lease.taskName, agentId: lease.agentId
        )
    }

    private func handleHeartbeat(_ request: IPCRequest) -> IPCResponse {
        guard let leaseId = request.leaseId?.trimmingCharacters(in: .whitespacesAndNewlines),
              !leaseId.isEmpty else {
            return DaemonError.invalidRequest("Missing required parameter: leaseId").toIPCResponse()
        }

        if revokedByLocalUserLeaseIds.contains(leaseId) {
            return DaemonError.revokedByLocalUser().toIPCResponse()
        }

        guard phase == .active else {
            if lastRevocationReason == .localUserTakeover {
                return DaemonError.revokedByLocalUser().toIPCResponse()
            }
            return DaemonError.noActiveLease().toIPCResponse()
        }

        guard let index = activeLeases.firstIndex(where: { $0.leaseId == leaseId }) else {
            return DaemonError.leaseMismatch().toIPCResponse()
        }

        let ttl = request.ttlSeconds ?? IPCConstants.defaultTTLSeconds
        guard IPCConstants.isValidTTL(ttl) else {
            return DaemonError.invalidTTL(ttl).toIPCResponse()
        }

        let deadline = now().addingTimeInterval(TimeInterval(ttl))
        activeLeases[index].expiresAt = deadline
        scheduleNextExpiry()
        notifySnapshot()
        return .heartbeat(leaseId: leaseId, expiresAt: deadline)
    }

    private func handleDisplayCommand(_ request: IPCRequest) async -> IPCResponse {
        if let id = request.leaseId, revokedByLocalUserLeaseIds.contains(id) {
            return DaemonError.revokedByLocalUser().toIPCResponse()
        }
        guard phase == .active else {
            if lastRevocationReason == .localUserTakeover {
                return DaemonError.revokedByLocalUser().toIPCResponse()
            }
            return DaemonError.noActiveLease().toIPCResponse()
        }
        if let id = request.leaseId, !activeLeases.contains(where: { $0.leaseId == id }) {
            return DaemonError.leaseMismatch().toIPCResponse()
        }
        let desktopGeneration = generation
        let id = UUID()
        let task = Task {
            if Task.isCancelled { return DaemonError.noActiveLease().toIPCResponse() }
            if request.command == .moveWindow { return await handleMoveWindow(request) }
            return await handleScreenshot(request)
        }
        displayCommands[id] = DisplayCommand(leaseId: request.leaseId, task: task)
        let result = await task.value
        displayCommands[id] = nil
        if let leaseId = request.leaseId, revokedByLocalUserLeaseIds.contains(leaseId) {
            return DaemonError.revokedByLocalUser().toIPCResponse()
        }
        if generation != desktopGeneration && lastRevocationReason == .localUserTakeover {
            return DaemonError.revokedByLocalUser().toIPCResponse()
        }
        guard generation == desktopGeneration,
              request.leaseId.map({ id in activeLeases.contains { $0.leaseId == id } }) ?? true else {
            return DaemonError.noActiveLease().toIPCResponse()
        }
        return result
    }

    private func handleMoveWindow(_ request: IPCRequest) async -> IPCResponse {
        guard let app = request.app?.trimmingCharacters(in: .whitespacesAndNewlines), !app.isEmpty else {
            return DaemonError.invalidRequest("Missing required parameter: app").toIPCResponse()
        }

        do {
            let output = try await virtualDisplayHost.moveWindows(appIdentifier: app)
            return .moveWindow(movedWindows: output.movedWindows, displayId: output.displayId)
        } catch let error as DaemonError {
            return error.toIPCResponse()
        } catch {
            return DaemonError.windowMoveFailed(error.localizedDescription).toIPCResponse()
        }
    }

    private func handleScreenshot(_ request: IPCRequest) async -> IPCResponse {
        guard let outPath = request.outPath?.trimmingCharacters(in: .whitespacesAndNewlines), !outPath.isEmpty else {
            return DaemonError.invalidRequest("Missing required parameter: outPath").toIPCResponse()
        }

        do {
            let output = try await virtualDisplayHost.captureScreenshot(to: outPath)
            return .screenshot(path: output.path, width: output.width, height: output.height)
        } catch let error as DaemonError {
            return error.toIPCResponse()
        } catch {
            return DaemonError.screenshotFailed(error.localizedDescription).toIPCResponse()
        }
    }

    private func handleRelease(_ request: IPCRequest) async -> IPCResponse {
        let force = request.force ?? false
        let providedLeaseId = request.leaseId?.trimmingCharacters(in: .whitespacesAndNewlines)

        switch phase {
        case .active:
            if !force {
                guard let leaseId = providedLeaseId, !leaseId.isEmpty else {
                    return DaemonError.invalidRequest("Missing required parameter: leaseId").toIPCResponse()
                }
                if revokedByLocalUserLeaseIds.contains(leaseId) {
                    return DaemonError.revokedByLocalUser().toIPCResponse()
                }
                guard activeLeases.contains(where: { $0.leaseId == leaseId }) else {
                    return DaemonError.leaseMismatch().toIPCResponse()
                }
                if activeLeases.count > 1 {
                    removeLease(leaseId)
                    scheduleNextExpiry()
                    notifySnapshot()
                    return .release(released: true, screenLocked: sessionState.isScreenLocked(), remainingLeases: activeLeases.count)
                }
            }

            let locked = await teardownAndLock(reason: .explicitRelease)
            return releaseResponse(locked: locked)

        case .idle:
            if force {
                if isLocalTakeoverCleaningUp {
                    return DaemonError.revokedByLocalUser().toIPCResponse()
                }
                let locked = await teardownAndLock(reason: .explicitRelease)
                return releaseResponse(locked: locked)
            }

            if let providedLeaseId, !providedLeaseId.isEmpty,
               revokedByLocalUserLeaseIds.contains(providedLeaseId) {
                return DaemonError.revokedByLocalUser().toIPCResponse()
            }

            if lastRevocationReason == .localUserTakeover {
                return DaemonError.revokedByLocalUser().toIPCResponse()
            }

            return DaemonError.noActiveLease().toIPCResponse()

        case .unlocking:
            if force {
                let locked = await teardownAndLock(reason: .explicitRelease)
                return releaseResponse(locked: locked)
            }
            return DaemonError.noActiveLease("Lease acquisition is currently in progress; pass force=true to abort").toIPCResponse()

        case .locking:
            if force {
                if let pendingRelock {
                    let locked = await teardownAndLock(reason: pendingRelock.reason)
                    return releaseResponse(locked: locked)
                }
                let locked = await withCheckedContinuation { releaseWaiters.append($0) }
                return releaseResponse(locked: locked)
            }
            return DaemonError.noActiveLease("Lease is already being released").toIPCResponse()
        }
    }

    // MARK: - Automatic Revocation & Watchdog Callbacks

    private func handlePrivacyCurtainEvent(_ event: PrivacyCurtainEvent, expectedGeneration: UInt64) async {
        let currentLease = generation == expectedGeneration && (phase == .active || phase == .unlocking)
        guard currentLease || pendingRelock?.curtainGeneration == expectedGeneration else { return }

        switch event {
        case .localUserUnlocked:
            // Local owner authenticated: revoke lease and hand back desktop WITHOUT locking screen.
            // Transition phase out of `.active` BEFORE suspending on async teardown so concurrent
            // IPC requests never observe `.active` with `activeLease == nil` or lock the screen.
            emergencyGuard.setProtected(false)
            pendingRelock = nil
            cancelDisplayCommands()
            for lease in activeLeases {
                recordRevokedByLocalUser(leaseId: lease.leaseId)
            }
            _ = advanceGeneration()
            watchdogBox.cancelAll()
            activeLeases.removeAll()
            lastRevocationReason = .localUserTakeover
            phase = .idle
            isLocalTakeoverCleaningUp = true

            defer {
                isLocalTakeoverCleaningUp = false
                notifySnapshot()
            }

            await cancelAndDrainAcquisition()
            await virtualDisplayHost.destroyVirtualDisplay()
            await privacyCurtain.hide()
            caffeinateManager.stop()

        case .maxPasswordAttemptsExceeded:
            _ = await teardownAndLock(reason: .localAuthFailedMaxAttempts)
        }
    }

    private func scheduleNextExpiry() {
        if let deadline = activeLeases.map(\.expiresAt).min() {
            startTTLWatchdog(leaseGeneration: generation, expiresAt: deadline)
        }
    }

    private func removeLease(_ leaseId: String) {
        activeLeases.removeAll { $0.leaseId == leaseId }
        watchdogBox.setProcessWatchToken(nil, for: leaseId)
        for command in displayCommands.values where command.leaseId == leaseId {
            command.task.cancel()
        }
    }

    private func checkTTLExpiration(expectedGeneration: UInt64) async {
        guard generation == expectedGeneration, phase == .active else { return }
        let time = now()
        let expired = activeLeases.filter { $0.expiresAt <= time }
        if expired.count == activeLeases.count {
            _ = await teardownAndLock(reason: .ttlExpired)
            return
        }
        for lease in expired { removeLease(lease.leaseId) }
        if !expired.isEmpty { notifySnapshot() }
        if !expired.isEmpty || ttlCheckInterval >= 1.0 { scheduleNextExpiry() }
    }

    private func handleWatchedProcessExited(leaseId: String) async {
        guard phase == .active, activeLeases.contains(where: { $0.leaseId == leaseId }) else { return }
        if activeLeases.count == 1 {
            _ = await teardownAndLock(reason: .watchedProcessExited)
            return
        }
        removeLease(leaseId)
        scheduleNextExpiry()
        notifySnapshot()
    }

    private func handleSystemSleepTeardown() async {
        guard phase == .active || phase == .unlocking else {
            return
        }

        _ = await teardownAndLock(reason: .systemSignalOrSleep)
    }

    private func cancelDisplayCommands() {
        for command in displayCommands.values { command.task.cancel() }
        displayCommands.removeAll()
    }

    private func cancelAndDrainAcquisition() async {
        guard let task = acquisitionTask else { return }
        acquisitionTask = nil
        task.cancel()
        _ = await task.value
    }

    // MARK: - Internal State Helpers

    private enum AcquireStage {
        case unlocking
        case mountingCurtain
        case creatingVirtualDisplay
        case configuringCurtain
        case startingCaffeinate
    }

    private func checkAcquireInterrupted(expectedGeneration: UInt64) -> IPCResponse? {
        guard generation != expectedGeneration else {
            return nil
        }
        if lastRevocationReason == .localUserTakeover {
            return DaemonError.revokedByLocalUser().toIPCResponse()
        }
        return DaemonError.unlockFailed("Lease acquisition was interrupted before completion").toIPCResponse()
    }

    @discardableResult
    private func teardownAndLock(reason: LeaseRevocationReason) async -> Bool {
        let curtainGeneration = pendingRelock?.curtainGeneration ?? generation
        pendingRelock = nil
        let teardownGeneration = advanceGeneration()
        cancelDisplayCommands()
        watchdogBox.cancelAll()
        activeLeases.removeAll()
        phase = .locking
        notifySnapshot()

        // Any suspended unlock/display operation must finish before the final lock or a new acquisition.
        await cancelAndDrainAcquisition()
        caffeinateManager.stop()
        let locked = await systemLocker.lockScreen()
        if locked {
            await virtualDisplayHost.destroyVirtualDisplay()
            await privacyCurtain.hide()
            phase = .idle
            emergencyGuard.setProtected(false)
        } else {
            // Keep the physical curtain up until lock confirmation or authenticated local takeover.
            pendingRelock = (curtainGeneration, reason)
            let retry = DispatchSource.makeTimerSource(queue: timerQueue)
            retry.schedule(deadline: .now() + .seconds(5))
            retry.setEventHandler { [weak self] in
                Task { await self?.retryPendingLock(expectedGeneration: teardownGeneration) }
            }
            watchdogBox.replaceTTLTimer(retry)
            retry.resume()
        }

        lastRevocationReason = reason
        notifySnapshot()
        let waiters = releaseWaiters
        releaseWaiters.removeAll()
        for waiter in waiters {
            waiter.resume(returning: locked)
        }
        return locked
    }

    private func retryPendingLock(expectedGeneration: UInt64) async {
        guard generation == expectedGeneration, let pendingRelock else { return }
        _ = await teardownAndLock(reason: pendingRelock.reason)
    }

    private func releaseResponse(locked: Bool) -> IPCResponse {
        if locked { return .release(released: true, screenLocked: true, remainingLeases: 0) }
        return DaemonError.internalError("Screen lock is unconfirmed; cleanup will retry before removing the privacy curtain").toIPCResponse()
    }

    private func startTTLWatchdog(leaseGeneration: UInt64, expiresAt: Date) {
        let timer = DispatchSource.makeTimerSource(queue: timerQueue)

        if ttlCheckInterval >= 1.0 {
            // One-shot deadline timer eliminates 1 Hz idle wakeups during long active leases.
            let remainingSeconds = max(expiresAt.timeIntervalSince(now()), 0.01)
            let clampedSeconds = min(remainingSeconds, 86_400.0)
            let delayNanoseconds = Int(clampedSeconds * 1_000_000_000)
            timer.schedule(
                deadline: .now() + .nanoseconds(delayNanoseconds),
                leeway: .milliseconds(50)
            )
        } else {
            // Preserve sub-second interval polling for injectable-clock unit tests.
            let clampedSeconds = max(ttlCheckInterval, 0.01)
            let intervalNanoseconds = Int(clampedSeconds * 1_000_000_000)
            let leewayNanoseconds = min(intervalNanoseconds / 4, 10_000_000)
            timer.schedule(
                deadline: .now() + .nanoseconds(intervalNanoseconds),
                repeating: .nanoseconds(intervalNanoseconds),
                leeway: .nanoseconds(max(leewayNanoseconds, 1_000_000))
            )
        }

        timer.setEventHandler { [weak self] in
            autoreleasepool {
                guard let self else { return }
                Task {
                    await self.checkTTLExpiration(expectedGeneration: leaseGeneration)
                }
            }
        }
        watchdogBox.replaceTTLTimer(timer)
        timer.resume()
    }

    private func recordRevokedByLocalUser(leaseId: String) {
        guard !revokedByLocalUserLeaseIds.contains(leaseId) else {
            return
        }
        revokedByLocalUserLeaseIds.insert(leaseId)
        revokedByLocalUserLeaseIdOrder.append(leaseId)
        while revokedByLocalUserLeaseIdOrder.count > Self.maxTrackedRevokedLeaseIDs {
            let evicted = revokedByLocalUserLeaseIdOrder.removeFirst()
            revokedByLocalUserLeaseIds.remove(evicted)
        }
    }

    private func attachProcessWatcher(pid: Int32, leaseId: String) {
        let token = processWatcher.watch(pid: pid) { [weak self] in
            guard let self else { return }
            Task {
                await self.handleWatchedProcessExited(leaseId: leaseId)
            }
        }
        watchdogBox.setProcessWatchToken(token, for: leaseId)
    }

    private func advanceGeneration() -> UInt64 {
        generation &+= 1
        return generation
    }

    private func notifySnapshot() {
        onSnapshotChange?(snapshot())
    }

    private func makeLeaseID() -> String {
        let hex = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        return "lease_\(hex)"
    }

    private func mapAcquireError(_ error: any Error, stage: AcquireStage) -> DaemonError {
        if let daemonError = error as? DaemonError {
            return daemonError
        }

        switch stage {
        case .unlocking:
            return DaemonError.unlockFailed(error.localizedDescription)
        case .creatingVirtualDisplay:
            return DaemonError.virtualDisplayFailed(error.localizedDescription)
        case .mountingCurtain, .configuringCurtain, .startingCaffeinate:
            return DaemonError.internalError(error.localizedDescription)
        }
    }
}
