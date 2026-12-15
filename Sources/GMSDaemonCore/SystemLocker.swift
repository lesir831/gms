// Sources/GMSDaemonCore/SystemLocker.swift
import CPrivateBridge
import CoreGraphics
import Foundation
import SharedProtocol

/// Executes macOS screen locking via `SACLockScreenImmediate()` with lock-state polling
/// and a `Ctrl + Cmd + Q` + `/usr/bin/pmset displaysleepnow` fallback.
public final class SystemLocker: SystemLocking, @unchecked Sendable {
    private let sessionState: any SessionStateProviding
    private let lockImmediate: @Sendable () -> Bool
    private let fallbackLock: @Sendable () -> Void
    private let pollIntervalNanoseconds: UInt64
    private let maxPollDuration: TimeInterval

    public init(
        sessionState: any SessionStateProviding = DefaultSessionStateProvider(),
        lockImmediate: @escaping @Sendable () -> Bool = { MRGLockScreenImmediate() },
        fallbackLock: @escaping @Sendable () -> Void = SystemLocker.defaultFallbackLock,
        pollIntervalNanoseconds: UInt64 = 100_000_000,
        maxPollDuration: TimeInterval = 2.0
    ) {
        self.sessionState = sessionState
        self.lockImmediate = lockImmediate
        self.fallbackLock = fallbackLock
        self.pollIntervalNanoseconds = pollIntervalNanoseconds
        self.maxPollDuration = maxPollDuration
    }

    /// Fallback lock trigger: posts `Ctrl + Cmd + Q` (keycode `0x0C`) tagged with
    /// `IPCConstants.eventSourceUserData` and asynchronously runs `/usr/bin/pmset displaysleepnow`.
    public static func defaultFallbackLock() {
        postLockScreenShortcut()
        triggerDisplaySleepNowAsync()
    }

    /// Best-effort synchronous immediate lock for signal / willSleep teardown paths.
    @discardableResult
    public func lockScreenImmediateSync() -> Bool {
        if sessionState.isScreenLocked() { return true }
        if lockImmediate(), pollUntilLockedSync(duration: maxPollDuration) { return true }
        fallbackLock()
        return pollUntilLockedSync(duration: min(maxPollDuration, 0.5))
    }

    /// Locks the screen via `lockImmediate`, polls `sessionState.isScreenLocked()` up to
    /// `maxPollDuration`, and falls back to `fallbackLock` + brief confirmation polling if still unlocked.
    @discardableResult
    public func lockScreen() async -> Bool {
        if sessionState.isScreenLocked() { return true }
        let immediateSucceeded = lockImmediate()

        if sessionState.isScreenLocked() {
            return true
        }

        if immediateSucceeded {
            if await pollUntilLocked(duration: maxPollDuration) {
                return true
            }
        }

        fallbackLock()

        let fallbackPollDuration = min(max(maxPollDuration, 0), 0.5)
        if await pollUntilLocked(duration: fallbackPollDuration) {
            return true
        }

        return sessionState.isScreenLocked()
    }

    // MARK: - Private Helpers

    private func pollUntilLockedSync(duration: TimeInterval) -> Bool {
        let durationNs = UInt64(min(max(duration, 0), 60) * 1_000_000_000)
        let deadline = DispatchTime.now().uptimeNanoseconds &+ durationNs
        while !sessionState.isScreenLocked() {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline else { return false }
            let delay = min(max(pollIntervalNanoseconds, 1), deadline - now)
            Thread.sleep(forTimeInterval: Double(delay) / 1_000_000_000)
        }
        return true
    }

    private func pollUntilLocked(duration: TimeInterval) async -> Bool {
        if sessionState.isScreenLocked() {
            return true
        }

        guard duration > 0 else {
            return false
        }

        let intervalNs = max(pollIntervalNanoseconds, 1)
        let clampedDuration = min(duration, 60.0)
        let durationNs = UInt64(clampedDuration * 1_000_000_000)
        let deadlineNs = DispatchTime.now().uptimeNanoseconds &+ durationNs

        while true {
            let nowNs = DispatchTime.now().uptimeNanoseconds
            if nowNs >= deadlineNs {
                break
            }

            let remainingNs = deadlineNs &- nowNs
            let sleepNs = min(intervalNs, remainingNs)

            do {
                try await Task.sleep(nanoseconds: sleepNs)
            } catch {
                // Respect cancellation without spinning, checking lock state one final time.
                return sessionState.isScreenLocked()
            }

            if sessionState.isScreenLocked() {
                return true
            }
        }

        return sessionState.isScreenLocked()
    }

    private static func postLockScreenShortcut() {
        autoreleasepool {
            let virtualKeyQ: CGKeyCode = 0x0C
            let flags: CGEventFlags = [.maskControl, .maskCommand]
            let source = CGEventSource(stateID: .hidSystemState)
            source?.userData = IPCConstants.eventSourceUserData

            if let keyDown = CGEvent(keyboardEventSource: source, virtualKey: virtualKeyQ, keyDown: true) {
                keyDown.flags = flags
                keyDown.setIntegerValueField(.eventSourceUserData, value: IPCConstants.eventSourceUserData)
                keyDown.post(tap: .cghidEventTap)
            }

            if let keyUp = CGEvent(keyboardEventSource: source, virtualKey: virtualKeyQ, keyDown: false) {
                keyUp.flags = flags
                keyUp.setIntegerValueField(.eventSourceUserData, value: IPCConstants.eventSourceUserData)
                keyUp.post(tap: .cghidEventTap)
            }
        }
    }

    private static func triggerDisplaySleepNowAsync() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["displaysleepnow"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { _ in }

        do {
            try process.run()
        } catch {
            // Best-effort fallback; ignore spawn failures.
        }
    }
}
