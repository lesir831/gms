import CoreGraphics
import CPrivateBridge
import Foundation
import ScreenCaptureKit
import SharedProtocol

public struct DesktopObservation: Sendable {
    // A live userspace reply proves the CPU is running, including during dark wake.
    // A fully suspended Mac cannot supply a status sample.
    public let systemAsleep = false
    public let sessionOnConsole: Bool?
    public let screenLocked: Bool?
    public let displaysAsleep: Bool?
    public let windowCaptureState: WindowCaptureState

    public init(
        sessionOnConsole: Bool?,
        screenLocked: Bool?,
        displaysAsleep: Bool? = nil,
        windowCaptureState: WindowCaptureState = .unknown
    ) {
        self.sessionOnConsole = sessionOnConsole
        self.screenLocked = screenLocked
        self.displaysAsleep = displaysAsleep
        self.windowCaptureState = windowCaptureState
    }
}

extension DefaultSessionStateProvider {
    public func observeDesktop() async -> DesktopObservation {
        var state = Self.readSession()
        var captureState: WindowCaptureState
        if let blocked = Self.captureBlocker(onConsole: state.onConsole, locked: state.locked) {
            captureState = blocked
        } else {
            captureState = await WindowCaptureProbe.shared.result()
            // A lock, session switch or permission change can occur while ScreenCaptureKit works.
            state = Self.readSession()
            captureState = Self.captureBlocker(onConsole: state.onConsole, locked: state.locked) ?? captureState
        }
        return DesktopObservation(
            sessionOnConsole: state.onConsole,
            screenLocked: state.locked,
            displaysAsleep: Self.allOnlineDisplaysAsleep(),
            windowCaptureState: captureState
        )
    }

    static func captureBlocker(
        onConsole: Bool?, locked: Bool?,
        hasPermission: () -> Bool = CGPreflightScreenCaptureAccess
    ) -> WindowCaptureState? {
        guard let onConsole else { return .unknown }
        guard onConsole else { return .offConsole }
        guard let locked else { return .unknown }
        guard !locked else { return .screenLocked }
        return hasPermission() ? nil : .permissionRequired
    }

    private static func readSession() -> (onConsole: Bool?, locked: Bool?) {
        var onConsole: ObjCBool = false
        var locked: ObjCBool = false
        guard MRGGetSessionState(&onConsole, &locked) else { return (nil, nil) }
        return (onConsole.boolValue, locked.boolValue)
    }

    private static func allOnlineDisplaysAsleep() -> Bool? {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return nil }
        let capacity = count
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(capacity))
        guard CGGetOnlineDisplayList(capacity, &displays, &count) == .success, count > 0 else { return nil }
        return displays.prefix(Int(count)).allSatisfy { CGDisplayIsAsleep($0) != 0 }
    }
}

/// Share one ScreenCaptureKit operation across simultaneous status requests. A stalled
/// WindowServer must not block status, nor accumulate new probes on every poll.
actor WindowCaptureProbe {
    private static let probeTimeout: Duration = .seconds(2)
    static let shared = WindowCaptureProbe(timeout: probeTimeout, capture: captureSample)

    private let timeout: Duration
    private let capture: @Sendable () async -> WindowCaptureState
    private var inFlight = false
    private var timedOut = false
    private var waiters: [CheckedContinuation<WindowCaptureState, Never>] = []

    init(timeout: Duration, capture: @escaping @Sendable () async -> WindowCaptureState) {
        self.timeout = timeout
        self.capture = capture
    }

    func result() async -> WindowCaptureState {
        if timedOut { return .unknown }
        return await withCheckedContinuation { waiter in
            waiters.append(waiter)
            guard !inFlight else { return }
            inFlight = true
            let deadline = Task {
                do { try await Task.sleep(for: timeout) } catch { return }
                guard !Task.isCancelled else { return }
                timedOut = true
                finishWaiters(with: .unknown)
            }
            Task {
                let state = await capture()
                deadline.cancel()
                inFlight = false
                timedOut = false
                finishWaiters(with: state)
            }
        }
    }

    private func finishWaiters(with state: WindowCaptureState) {
        for waiter in waiters { waiter.resume(returning: state) }
        waiters.removeAll()
    }

    private static func captureSample() async -> WindowCaptureState {
        let deadline = ContinuousClock.now + probeTimeout
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            let candidates = content.windows.lazy.filter {
                $0.windowLayer == 0 && !$0.frame.isEmpty && $0.owningApplication != nil
                    && $0.owningApplication?.processID != ProcessInfo.processInfo.processIdentifier
            }.prefix(3)
            guard !candidates.isEmpty else { return .noWindows }

            let config = SCStreamConfiguration()
            config.width = 16
            config.height = 16
            config.showsCursor = false
            // A single window can disappear between enumeration and capture.
            for window in candidates {
                guard ContinuousClock.now < deadline else { return .unknown }
                if let image = try? await SCScreenshotManager.captureImage(
                    contentFilter: SCContentFilter(desktopIndependentWindow: window),
                    configuration: config
                ), image.width > 0, image.height > 0 {
                    return .available
                }
                if !CGPreflightScreenCaptureAccess() { return .permissionRequired }
            }
            return .unavailable
        } catch {
            return CGPreflightScreenCaptureAccess() ? .unavailable : .permissionRequired
        }
    }
}
