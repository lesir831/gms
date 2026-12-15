// Sources/GMSDaemonCore/Protocols.swift
import CPrivateBridge
import Darwin
import Foundation
import SharedProtocol

// MARK: - Core Value Types & Errors

public enum LeasePhase: String, Codable, Sendable, Equatable {
    case idle = "IDLE"
    case unlocking = "UNLOCKING"
    case active = "ACTIVE"
    case locking = "LOCKING"
}

public enum LeaseRevocationReason: String, Codable, Sendable, Equatable {
    case explicitRelease
    case ttlExpired
    case watchedProcessExited
    case localUserTakeover
    case localAuthFailedMaxAttempts
    case systemSignalOrSleep
    case unlockFailed
}

public struct DaemonError: Error, Sendable, Equatable, LocalizedError {
    public let code: IPCErrorCode
    public let message: String

    public init(code: IPCErrorCode, message: String) {
        self.code = code
        self.message = message
    }

    public var errorDescription: String? {
        message
    }

    public func toIPCResponse() -> IPCResponse {
        .error(code, message: message)
    }

    public static func notOnConsole(_ message: String = "Session is not active on console (FileVault pre-login or switched user)") -> DaemonError {
        DaemonError(code: .notOnConsole, message: message)
    }

    public static func revokedByLocalUser(_ message: String = "Lease was revoked by local user authentication") -> DaemonError {
        DaemonError(code: .revokedByLocalUser, message: message)
    }

    public static func unlockFailed(_ message: String) -> DaemonError {
        DaemonError(code: .unlockFailed, message: message)
    }

    public static func permissionDenied(_ message: String) -> DaemonError {
        DaemonError(code: .permissionDenied, message: message)
    }

    public static func noActiveLease(_ message: String = "No active GUI lease") -> DaemonError {
        DaemonError(code: .noActiveLease, message: message)
    }

    public static func leaseMismatch(_ message: String = "Provided leaseId does not match the active lease") -> DaemonError {
        DaemonError(code: .leaseMismatch, message: message)
    }

    public static func invalidRequest(_ message: String) -> DaemonError {
        DaemonError(code: .invalidRequest, message: message)
    }

    public static func invalidTTL(_ ttl: Int) -> DaemonError {
        DaemonError(
            code: .invalidTTL,
            message: "TTL \(ttl)s is outside allowed range \(IPCConstants.minTTLSeconds)...\(IPCConstants.maxTTLSeconds)s"
        )
    }

    public static func virtualDisplayFailed(_ message: String) -> DaemonError {
        DaemonError(code: .virtualDisplayFailed, message: message)
    }

    public static func screenshotFailed(_ message: String) -> DaemonError {
        DaemonError(code: .screenshotFailed, message: message)
    }

    public static func windowMoveFailed(_ message: String) -> DaemonError {
        DaemonError(code: .windowMoveFailed, message: message)
    }

    public static func internalError(_ message: String) -> DaemonError {
        DaemonError(code: .internalError, message: message)
    }
}

public struct VirtualDisplayInfo: Sendable, Equatable {
    public let displayID: UInt32
    public let bounds: DisplayBounds
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let isHiDPI: Bool
    public let isMainDisplay: Bool

    public init(
        displayID: UInt32,
        bounds: DisplayBounds,
        pixelWidth: Int,
        pixelHeight: Int,
        isHiDPI: Bool = true,
        isMainDisplay: Bool = false
    ) {
        self.displayID = displayID
        self.bounds = bounds
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.isHiDPI = isHiDPI
        self.isMainDisplay = isMainDisplay
    }
}

public struct ScreenshotOutput: Sendable, Equatable {
    public let path: String
    public let width: Int
    public let height: Int

    public init(path: String, width: Int, height: Int) {
        self.path = path
        self.width = width
        self.height = height
    }
}

public struct WindowMoveOutput: Sendable, Equatable {
    public let movedWindows: Int
    public let displayId: UInt32

    public init(movedWindows: Int, displayId: UInt32) {
        self.movedWindows = movedWindows
        self.displayId = displayId
    }
}

public struct ActiveLeaseInfo: Sendable, Equatable {
    public let leaseId: String
    public let acquiredAt: Date
    public var expiresAt: Date
    public let virtualDisplay: VirtualDisplayInfo
    public let watchPid: Int32?
    public let makeVirtualMain: Bool
    public let taskName: String?
    public let agentId: String?

    public init(
        leaseId: String,
        acquiredAt: Date,
        expiresAt: Date,
        virtualDisplay: VirtualDisplayInfo,
        watchPid: Int32? = nil,
        makeVirtualMain: Bool = false,
        taskName: String? = nil,
        agentId: String? = nil
    ) {
        self.leaseId = leaseId
        self.acquiredAt = acquiredAt
        self.expiresAt = expiresAt
        self.virtualDisplay = virtualDisplay
        self.watchPid = watchPid
        self.makeVirtualMain = makeVirtualMain
        self.taskName = taskName
        self.agentId = agentId
    }

    public func toDTO() -> ActiveLeaseDTO {
        ActiveLeaseDTO(
            leaseId: leaseId,
            expiresAt: expiresAt,
            virtualDisplayId: virtualDisplay.displayID,
            bounds: virtualDisplay.bounds,
            watchPid: watchPid,
            makeVirtualMain: makeVirtualMain,
            taskName: taskName,
            agentId: agentId,
            acquiredAt: acquiredAt
        )
    }
}

public struct DaemonStateSnapshot: Sendable, Equatable {
    public let phase: LeasePhase
    public let activeLeases: [ActiveLeaseInfo]
    public var activeLease: ActiveLeaseInfo? { activeLeases.first }
    public let lastRevocationReason: LeaseRevocationReason?
    public let updatedAt: Date

    public init(
        phase: LeasePhase,
        activeLeases: [ActiveLeaseInfo] = [],
        lastRevocationReason: LeaseRevocationReason? = nil,
        updatedAt: Date = Date()
    ) {
        self.phase = phase
        self.activeLeases = activeLeases
        self.lastRevocationReason = lastRevocationReason
        self.updatedAt = updatedAt
    }
}

public enum PrivacyCurtainEvent: Sendable, Equatable {
    /// Local user authenticated with their Mac login password.
    /// Lease MUST be revoked as REVOKED_BY_LOCAL_USER without locking the screen.
    case localUserUnlocked
    /// Local user entered 3 consecutive wrong passwords.
    /// Virtual display MUST be destroyed and the system locked immediately.
    case maxPasswordAttemptsExceeded
}

// MARK: - Dependency Injection Protocols

public protocol SessionStateProviding: Sendable {
    func isSessionOnConsole() -> Bool
    func isScreenLocked() -> Bool
    func sessionState() -> (onConsole: Bool, screenLocked: Bool)
    func observeDesktop() async -> DesktopObservation
}

public extension SessionStateProviding {
    func sessionState() -> (onConsole: Bool, screenLocked: Bool) {
        (onConsole: isSessionOnConsole(), screenLocked: isScreenLocked())
    }

    func observeDesktop() async -> DesktopObservation {
        let state = sessionState()
        return DesktopObservation(sessionOnConsole: state.onConsole, screenLocked: state.screenLocked)
    }
}

public struct DefaultSessionStateProvider: SessionStateProviding {
    public init() {}

    public func isSessionOnConsole() -> Bool {
        MRGIsSessionOnConsole()
    }

    public func isScreenLocked() -> Bool {
        MRGIsScreenLocked()
    }

    public func sessionState() -> (onConsole: Bool, screenLocked: Bool) {
        var onConsole: ObjCBool = false
        var screenLocked: ObjCBool = false
        MRGGetSessionState(&onConsole, &screenLocked)
        return (onConsole: onConsole.boolValue, screenLocked: screenLocked.boolValue)
    }
}

public protocol CredentialStoring: Sendable {
    /// Offline verification against local OpenDirectory user record.
    func verifyLocalPassword(_ password: String) throws -> Bool
    /// Verifies and stores the password in Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`).
    func saveVerifiedPassword(_ password: String) throws
    /// Loads the stored plaintext password from Keychain.
    func loadPassword() throws -> String
    /// Returns true if a password is stored in Keychain.
    func hasStoredPassword() -> Bool
    /// Removes any stored password from Keychain.
    func deletePassword() throws
}

public protocol UnlockControlling: Sendable {
    /// Ensures the console session is awake and unlocked (injecting HID keystrokes if locked).
    func ensureUnlocked() async throws
}

public protocol VirtualDisplayHosting: Sendable {
    func createVirtualDisplay(makeMain: Bool) async throws -> VirtualDisplayInfo
    func destroyVirtualDisplay() async
    func captureScreenshot(to outputPath: String) async throws -> ScreenshotOutput
    func moveWindows(appIdentifier: String) async throws -> WindowMoveOutput
    func currentDisplayInfo() async -> VirtualDisplayInfo?
}

public protocol PrivacyCurtainControlling: Sendable {
    func show(
        excludingDisplayID: UInt32?,
        onEvent: @escaping @Sendable (PrivacyCurtainEvent) -> Void
    ) async throws
    func updateExcludedDisplayID(_ displayID: UInt32) async
    func hide() async
}

public protocol CaffeinateManaging: Sendable {
    /// Launches `/usr/bin/caffeinate -d -i -u -w <pid>`. Idempotent when already running.
    func start(watchingPID pid: Int32) throws
    /// Terminates the managed `caffeinate` process if running.
    func stop()
    /// Whether the managed `caffeinate` process is currently running.
    var isRunning: Bool { get }
}

public protocol ProcessWatchToken: Sendable {
    func cancel()
}

public protocol ProcessWatching: Sendable {
    /// Monitors `pid` via kernel process-exit notifications and invokes `onExit` at most once.
    func watch(pid: Int32, onExit: @escaping @Sendable () -> Void) -> any ProcessWatchToken
}

public protocol SystemLocking: Sendable {
    /// Locks the screen and polls up to 2.0s with Ctrl+Cmd+Q + pmset fallback.
    @discardableResult
    func lockScreen() async -> Bool

    /// Best-effort synchronous immediate lock for signal / willSleep teardown paths.
    @discardableResult
    func lockScreenImmediateSync() -> Bool
}

public protocol IPCRequestHandling: Sendable {
    func handle(_ request: IPCRequest) async -> IPCResponse
}

// MARK: - Default Concrete System Helpers

public final class SystemCaffeinateManager: CaffeinateManaging, @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var childAuditToken: audit_token_t?
    private let executablePath: String

    public init(executablePath: String = "/usr/bin/caffeinate") {
        self.executablePath = executablePath
    }

    public var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return process?.isRunning ?? false
    }

    public func start(watchingPID pid: Int32) throws {
        lock.lock()
        defer { lock.unlock() }

        if let existing = process, existing.isRunning {
            return
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executablePath)
        // Mandatory Red Line #4: -d (display), -i (idle), -u (user active), -w <daemon_pid>
        proc.arguments = ["-d", "-i", "-u", "-w", "\(pid)"]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice

        let procIdentity = ObjectIdentifier(proc)
        proc.terminationHandler = { [weak self] _ in
            guard let self else { return }
            self.lock.lock()
            if let current = self.process, ObjectIdentifier(current) == procIdentity {
                self.process = nil
                self.childAuditToken = nil
            }
            self.lock.unlock()
        }

        try proc.run()
        childAuditToken = Self.auditToken(for: proc.processIdentifier)
        self.process = proc
    }

    public func stop() {
        lock.lock()
        let child = process
        let token = childAuditToken
        process = nil
        childAuditToken = nil
        lock.unlock()

        guard let child, child.isRunning else { return }
        guard var target = token else {
            child.terminate()
            return
        }

        _ = proc_signal_with_audittoken(&target, SIGTERM)
        // Foundation's termination handler reaps the child. Signal its original identity only.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .milliseconds(500)) {
            guard child.isRunning, var target = token else { return }
            _ = proc_signal_with_audittoken(&target, SIGKILL)
        }
    }

    private static func auditToken(for pid: pid_t) -> audit_token_t? {
        var port = mach_port_t()
        guard task_name_for_pid(mach_task_self_, pid, &port) == KERN_SUCCESS else { return nil }
        defer { mach_port_deallocate(mach_task_self_, port) }

        var token = audit_token_t()
        let words = MemoryLayout<audit_token_t>.size / MemoryLayout<integer_t>.size
        var count = mach_msg_type_number_t(words)
        let result = withUnsafeMutablePointer(to: &token) {
            $0.withMemoryRebound(to: integer_t.self, capacity: words) {
                task_info(port, task_flavor_t(TASK_AUDIT_TOKEN), $0, &count)
            }
        }
        return result == KERN_SUCCESS && count == words ? token : nil
    }

    deinit {
        stop()
    }
}

public final class KqueueProcessWatcher: ProcessWatching, @unchecked Sendable {
    private final class Token: ProcessWatchToken, @unchecked Sendable {
        private let lock = NSLock()
        private var source: DispatchSourceProcess?
        private var cancelled = false
        private var fired = false

        init(source: DispatchSourceProcess? = nil) {
            self.source = source
        }

        func setSource(_ source: DispatchSourceProcess) {
            lock.lock()
            defer { lock.unlock() }
            if cancelled || fired {
                source.cancel()
            } else {
                self.source = source
            }
        }

        func fireOnce(_ onExit: @Sendable () -> Void) {
            let sourceToCancel: DispatchSourceProcess?
            lock.lock()
            if cancelled || fired {
                lock.unlock()
                return
            }
            fired = true
            sourceToCancel = source
            source = nil
            lock.unlock()

            sourceToCancel?.cancel()
            onExit()
        }

        func cancel() {
            let sourceToCancel: DispatchSourceProcess?
            lock.lock()
            if cancelled {
                lock.unlock()
                return
            }
            cancelled = true
            sourceToCancel = source
            source = nil
            lock.unlock()

            sourceToCancel?.cancel()
        }

        deinit {
            cancel()
        }
    }

    private let queue: DispatchQueue

    public init(queue: DispatchQueue = DispatchQueue(label: "net.lesir.gms.process-watcher", qos: .userInitiated)) {
        self.queue = queue
    }

    public func watch(pid: Int32, onExit: @escaping @Sendable () -> Void) -> any ProcessWatchToken {
        let token = Token()

        guard pid > 0 else {
            return token
        }

        // Fast-path check if process is already gone before creating the kqueue source.
        if kill(pid, 0) != 0 && errno == ESRCH {
            queue.async { [weak token] in
                token?.fireOnce(onExit)
            }
            return token
        }

        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
        source.setEventHandler { [weak token] in
            token?.fireOnce(onExit)
        }
        token.setSource(source)
        source.resume()

        // Close the TOCTOU race window if the process exited right as the kqueue filter registered.
        if kill(pid, 0) != 0 && errno == ESRCH {
            queue.async { [weak token] in
                token?.fireOnce(onExit)
            }
        }

        return token
    }
}
