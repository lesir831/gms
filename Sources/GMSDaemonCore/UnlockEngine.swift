// Sources/GMSDaemonCore/UnlockEngine.swift
import AppKit
import CoreGraphics
import Darwin
import Dispatch
import Foundation
import SharedProtocol

public final class UnlockEngine: UnlockControlling, @unchecked Sendable {
    private final class TaggedEventSourceBox: @unchecked Sendable {
        private let source: CGEventSource
        private let recipient: pid_t

        init(recipient: pid_t) throws {
            self.recipient = recipient
            guard let source = CGEventSource(stateID: .hidSystemState) else {
                throw DaemonError.unlockFailed("Failed to create CGEventSource for HID keystroke injection")
            }
            source.userData = IPCConstants.eventSourceUserData
            self.source = source
        }

        func postVirtualKey(_ keyCode: CGKeyCode) throws {
            try autoreleasepool {
                guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
                      let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
                else {
                    throw DaemonError.unlockFailed("Failed to create CGEvent for virtual key \(keyCode)")
                }

                keyDown.flags = []
                keyUp.flags = []
                keyDown.setIntegerValueField(.eventSourceUserData, value: IPCConstants.eventSourceUserData)
                keyUp.setIntegerValueField(.eventSourceUserData, value: IPCConstants.eventSourceUserData)

                keyDown.postToPid(recipient)
                keyUp.postToPid(recipient)
            }
        }

        func postText(_ units: ArraySlice<UniChar>) throws {
            try autoreleasepool {
                guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                      let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false)
                else {
                    throw DaemonError.unlockFailed("Failed to create Unicode CGEvent for password injection")
                }

                keyDown.flags = []
                keyUp.flags = []
                keyDown.setIntegerValueField(.eventSourceUserData, value: IPCConstants.eventSourceUserData)
                keyUp.setIntegerValueField(.eventSourceUserData, value: IPCConstants.eventSourceUserData)
                units.withUnsafeBufferPointer { buffer in
                    keyDown.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: buffer.baseAddress)
                    keyUp.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: buffer.baseAddress)
                }

                keyDown.postToPid(recipient)
                keyUp.postToPid(recipient)
            }
        }
    }

    private static let returnKeyCode: CGKeyCode = 0x24
    private static let interKeystrokeDelayNanoseconds: UInt64 = 5_000_000
    private static let minimumPollIntervalNanoseconds: UInt64 = 1_000_000

    private let sessionState: any SessionStateProviding
    private let credentialStore: any CredentialStoring
    private let wakeDisplayHandler: @Sendable () async throws -> Void
    private let injectKeystrokesHandler: @Sendable ([UniChar]) async throws -> Void
    private let postWakeDelayNanoseconds: UInt64
    private let pollIntervalNanoseconds: UInt64
    private let unlockTimeoutSeconds: TimeInterval

    public init(
        sessionState: any SessionStateProviding = DefaultSessionStateProvider(),
        credentialStore: any CredentialStoring,
        wakeDisplay: (@Sendable () async throws -> Void)? = nil,
        injectKeystrokes: (@Sendable ([UniChar]) async throws -> Void)? = nil,
        postWakeDelayNanoseconds: UInt64 = 300_000_000,
        pollIntervalNanoseconds: UInt64 = 200_000_000,
        unlockTimeoutSeconds: TimeInterval = 5.0
    ) {
        self.sessionState = sessionState
        self.credentialStore = credentialStore
        self.wakeDisplayHandler = wakeDisplay ?? Self.defaultWakeDisplay
        self.injectKeystrokesHandler = injectKeystrokes ?? Self.defaultInjectKeystrokes
        self.postWakeDelayNanoseconds = postWakeDelayNanoseconds
        self.pollIntervalNanoseconds = pollIntervalNanoseconds
        self.unlockTimeoutSeconds = unlockTimeoutSeconds
    }

    public func ensureUnlocked() async throws {
        // 1. Pre-check that the user's console session is active.
        guard sessionState.isSessionOnConsole() else {
            throw DaemonError.notOnConsole(
                "Console session is not active (FileVault pre-login or switched user)."
            )
        }

        // 2. Wake display subsystem and allow loginwindow input field to focus.
        try await wakeDisplayHandler()
        if postWakeDelayNanoseconds > 0 {
            try await Task.sleep(nanoseconds: postWakeDelayNanoseconds)
        }

        // 3. Skip password injection entirely if already unlocked.
        guard try !consoleIsUnlocked() else {
            return
        }

        // 4. Load password from Keychain into a mutable UTF-16 buffer and zeroize via memset_s on exit.
        let password = try credentialStore.loadPassword()
        guard !password.isEmpty else {
            throw DaemonError.unlockFailed("Stored unlock password in Keychain is empty")
        }

        var utf16: [UniChar] = Array(password.utf16)
        defer {
            Self.zeroizeUTF16(&utf16)
        }

        try await injectKeystrokesHandler(utf16)

        // 5. Poll until loginwindow unlocks so the caller can immediately mount the physical curtain.
        if try consoleIsUnlocked() {
            return
        }

        let timeoutNanoseconds = UInt64(max(0.0, unlockTimeoutSeconds) * 1_000_000_000)
        let deadline = DispatchTime.now().uptimeNanoseconds &+ timeoutNanoseconds
        let pollInterval = pollIntervalNanoseconds > 0
            ? pollIntervalNanoseconds
            : Self.minimumPollIntervalNanoseconds

        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            if now >= deadline {
                break
            }

            try Task.checkCancellation()

            let remaining = deadline - now
            let sleepNanoseconds = min(pollInterval, remaining)
            if sleepNanoseconds > 0 {
                try await Task.sleep(nanoseconds: sleepNanoseconds)
            }

            if try consoleIsUnlocked() {
                return
            }
        }

        if try consoleIsUnlocked() {
            return
        }

        throw DaemonError.unlockFailed("Timed out waiting for loginwindow unlock")
    }

    private func consoleIsUnlocked() throws -> Bool {
        let state = sessionState.sessionState()
        guard state.onConsole else { throw DaemonError.notOnConsole() }
        return !state.screenLocked
    }

    // MARK: - Default System Implementations

    private static func defaultWakeDisplay() async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
        process.arguments = ["-u", "-t", "5"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { _ in }

        do {
            try process.run()
        } catch {
            throw DaemonError.unlockFailed(
                "Failed to launch caffeinate to wake display: \(error.localizedDescription)"
            )
        }
    }

    private static func defaultInjectKeystrokes(_ utf16: [UniChar]) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(3)
        var readySince: ContinuousClock.Instant?
        var readyPID: pid_t?
        while true {
            try Task.checkCancellation()
            guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
                  session[kCGSessionOnConsoleKey as String] as? Bool == true else {
                throw DaemonError.notOnConsole()
            }
            guard session["CGSSessionScreenIsLocked"] as? Bool == true else { return }
            if let recipient = secureLoginWindow(in: session), CGDisplayIsAsleep(CGMainDisplayID()) == 0,
               focusedFieldAcceptsPassword(in: recipient) {
                // loginwindow changes focus while presenting a freshly locked desktop.
                if readyPID != recipient {
                    readyPID = recipient
                    readySince = clock.now
                }
                if let readySince, clock.now - readySince >= .milliseconds(200) {
                    let events = try TaggedEventSourceBox(recipient: recipient)
                    try await sendPassword(utf16, checkRecipient: {
                        guard let current = CGSessionCopyCurrentDictionary() as? [String: Any],
                              secureLoginWindow(in: current) == recipient else {
                            throw DaemonError.unlockFailed("Secure login input changed during unlock")
                        }
                    }, postText: events.postText, postKey: events.postVirtualKey)
                    return
                }
            } else {
                readyPID = nil
                readySince = nil
            }
            guard clock.now < deadline else {
                throw DaemonError.unlockFailed("Timed out waiting for the awake loginwindow secure input field")
            }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    private static func secureLoginWindow(in session: [String: Any]) -> pid_t? {
        guard session[kCGSessionOnConsoleKey as String] as? Bool == true,
              session[kCGSessionUserIDKey as String] as? uid_t == getuid(),
              session["CGSSessionScreenIsLocked"] as? Bool == true,
              let pid = session["kCGSSessionSecureInputPID"] as? pid_t, pid > 0,
              NSRunningApplication(processIdentifier: pid)?.bundleURL?.path == "/System/Library/CoreServices/loginwindow.app"
        else { return nil }
        return pid
    }

    private static func focusedFieldAcceptsPassword(in pid: pid_t) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return false }
        let element = focused as! AXUIElement
        var subrole: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole) == .success
            && subrole as? String == kAXSecureTextFieldSubrole
    }

    static func sendPassword(
        _ units: [UniChar],
        checkRecipient: () throws -> Void,
        postText: (ArraySlice<UniChar>) throws -> Void,
        postKey: (CGKeyCode) throws -> Void
    ) async throws {
        // Escape dismisses the native lock UI. Only submit after all text was delivered.
        var index = units.startIndex
        while index < units.endIndex {
            try Task.checkCancellation()
            try checkRecipient()
            // Core Graphics expects each non-BMP scalar's UTF-16 pair in the same event.
            let next = index + (UTF16.isLeadSurrogate(units[index]) ? 2 : 1)
            guard next <= units.endIndex else { throw DaemonError.unlockFailed("Invalid UTF-16 input") }
            try postText(units[index..<next])
            index = next
            try await Task.sleep(nanoseconds: interKeystrokeDelayNanoseconds)
        }
        try Task.checkCancellation()
        try checkRecipient()
        try postKey(returnKeyCode)
    }

    private static func zeroizeUTF16(_ buffer: inout [UniChar]) {
        guard !buffer.isEmpty else {
            return
        }
        buffer.withUnsafeMutableBytes { rawBuffer in
            if let baseAddress = rawBuffer.baseAddress {
                _ = memset_s(baseAddress, rawBuffer.count, 0, rawBuffer.count)
            }
        }
    }
}
