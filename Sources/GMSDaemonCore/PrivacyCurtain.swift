// Sources/GMSDaemonCore/PrivacyCurtain.swift
import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Darwin
import Foundation
import SharedProtocol
import SwiftUI

public final class PrivacyCurtain: PrivacyCurtainControlling, @unchecked Sendable {
    private static let maxPasswordAttempts = 3
    private static let maxPasswordLength = 256

    private let credentialStore: any CredentialStoring
    private let copyStore: PrivacyCurtainCopyStore
    private let sharedState = SharedState()
    private let eventTapRunner = EventTapRunner()
    private let screenObserverBox = ScreenObserverBox()

    @MainActor private var curtainWindows: [CGDirectDisplayID: CurtainWindow] = [:]
    @MainActor private var primaryPhysicalDisplayID: CGDirectDisplayID?
    @MainActor private var _viewModel: CurtainViewModel?

    @MainActor private var viewModel: CurtainViewModel {
        if let existing = _viewModel {
            return existing
        }
        let created = CurtainViewModel()
        _viewModel = created
        return created
    }

    public init(
        credentialStore: any CredentialStoring,
        copyStore: PrivacyCurtainCopyStore = PrivacyCurtainCopyStore()
    ) {
        self.credentialStore = credentialStore
        self.copyStore = copyStore
    }

    public func reloadCopy() {
        let latest = copyStore.load()
        Task { @MainActor [weak self] in
            self?._viewModel?.copy = latest
        }
    }

    deinit {
        screenObserverBox.removeAll()
        eventTapRunner.stop()
        sharedState.resetAndZeroize()
    }

    public func show(
        excludingDisplayID: UInt32?,
        onEvent: @escaping @Sendable (PrivacyCurtainEvent) -> Void
    ) async throws {
        let initialCapsLockOn = CGEventSource.flagsState(.hidSystemState).contains(.maskAlphaShift)
        let activeCopy = copyStore.load()

        sharedState.activate(
            excludedDisplayID: excludingDisplayID,
            virtualDisplayRect: Self.displayRectIfValid(excludingDisplayID),
            initialCapsLockOn: initialCapsLockOn,
            onEvent: onEvent
        )

        await MainActor.run {
            let vm = self.viewModel
            vm.reset()
            vm.copy = activeCopy
            vm.isCapsLockOn = initialCapsLockOn
            self.installScreenObserverIfNeeded()
            self.refreshCurtainWindows()
        }

        do {
            try startEventTapIfNeeded()
        } catch {
            await hide()
            throw error
        }
    }

    public func updateExcludedDisplayID(_ displayID: UInt32) async {
        let virtualRect = Self.displayRectIfValid(displayID)
        sharedState.updateExcludedDisplay(displayID: displayID, virtualDisplayRect: virtualRect)

        await MainActor.run {
            guard self.sharedState.isActive else { return }
            self.refreshCurtainWindows()
        }
    }

    public func hide() async {
        sharedState.deactivateAndZeroize()
        screenObserverBox.removeAll()
        eventTapRunner.stop()

        await MainActor.run {
            for (_, window) in self.curtainWindows {
                window.contentView = nil
                window.orderOut(nil)
                window.close()
            }
            self.curtainWindows.removeAll()
            self.primaryPhysicalDisplayID = nil
            self._viewModel?.reset()
            self._viewModel = nil
        }
    }

    // MARK: - Window & Screen Lifecycle (@MainActor)

    @MainActor
    private func installScreenObserverIfNeeded() {
        guard !screenObserverBox.hasObserver else { return }
        let observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.sharedState.isActive else { return }
                self.refreshCurtainWindows()
            }
        }
        screenObserverBox.replace(with: observer)
    }

    @MainActor
    private func refreshCurtainWindows() {
        let excludedID = sharedState.excludedDisplayID
        let screens = NSScreen.screens

        var physicalScreens: [(displayID: CGDirectDisplayID, screen: NSScreen)] = []
        for screen in screens {
            guard let displayID = Self.displayID(for: screen) else { continue }
            if let excludedID, displayID == excludedID {
                continue
            }
            physicalScreens.append((displayID: displayID, screen: screen))
        }

        let desiredIDs = Set(physicalScreens.map(\.displayID))

        // Close curtains on excluded (virtual) displays or disconnected displays.
        for (existingID, window) in curtainWindows where !desiredIDs.contains(existingID) {
            window.contentView = nil
            window.orderOut(nil)
            window.close()
            curtainWindows.removeValue(forKey: existingID)
        }

        let chosenPrimaryID = Self.selectPrimaryPhysicalDisplayID(from: physicalScreens)
        primaryPhysicalDisplayID = chosenPrimaryID

        for entry in physicalScreens {
            let isPrimary = (entry.displayID == chosenPrimaryID)
            if let existing = curtainWindows[entry.displayID] {
                if existing.isPrimaryCurtain != isPrimary {
                    existing.isPrimaryCurtain = isPrimary
                    existing.contentView = nil
                    existing.contentView = makeContentView(isPrimary: isPrimary)
                }
                existing.setFrame(entry.screen.frame, display: true)
                existing.level = Self.curtainWindowLevel
                existing.orderFrontRegardless()
            } else {
                let window = makeCurtainWindow(for: entry.screen, isPrimary: isPrimary)
                curtainWindows[entry.displayID] = window
                window.orderFrontRegardless()
            }
        }

        let primaryRect = chosenPrimaryID.flatMap { Self.displayRectIfValid($0) }
        let virtualRect = Self.displayRectIfValid(excludedID)
        sharedState.updateDisplayGeometry(
            virtualDisplayRect: virtualRect,
            primaryPhysicalRect: primaryRect
        )
    }

    @MainActor
    private func makeCurtainWindow(for screen: NSScreen, isPrimary: Bool) -> CurtainWindow {
        let window = CurtainWindow(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isPrimaryCurtain = isPrimary
        window.backgroundColor = .black
        window.isOpaque = true
        window.hasShadow = false
        window.level = Self.curtainWindowLevel
        window.collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .stationary,
            .ignoresCycle
        ]
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.contentView = makeContentView(isPrimary: isPrimary)
        window.setFrame(screen.frame, display: true)
        return window
    }

    @MainActor
    private func makeContentView(isPrimary: Bool) -> NSView {
        let rootView = PrivacyCurtainOverlayView(
            viewModel: viewModel,
            isPrimaryPhysicalScreen: isPrimary
        )
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.black.cgColor
        return hostingView
    }

    private static var curtainWindowLevel: NSWindow.Level {
        NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()) + 1)
    }

    private static func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return nil
        }
        return CGDirectDisplayID(number.uint32Value)
    }

    private static func selectPrimaryPhysicalDisplayID(
        from physicalScreens: [(displayID: CGDirectDisplayID, screen: NSScreen)]
    ) -> CGDirectDisplayID? {
        let mainID = CGMainDisplayID()
        if let mainMatch = physicalScreens.first(where: { $0.displayID == mainID }) {
            return mainMatch.displayID
        }
        if let builtinMatch = physicalScreens.first(where: { CGDisplayIsBuiltin($0.displayID) != 0 }) {
            return builtinMatch.displayID
        }
        return physicalScreens.first?.displayID
    }

    private static func displayRectIfValid(_ displayID: UInt32?) -> CGRect? {
        guard let displayID, displayID != kCGNullDirectDisplay else {
            return nil
        }
        let bounds = CGDisplayBounds(displayID)
        guard bounds.size.width > 0 && bounds.size.height > 0 else {
            return nil
        }
        return bounds
    }

    // MARK: - Event Tap Interception

    private func startEventTapIfNeeded() throws {
        try eventTapRunner.start { [weak self] type, event, tapPort in
            guard let self else {
                return Unmanaged.passUnretained(event)
            }
            return self.handleTapEvent(type: type, event: event, tapPort: tapPort)
        }
    }

    private func handleTapEvent(
        type: CGEventType,
        event: CGEvent,
        tapPort: CFMachPort
    ) -> Unmanaged<CGEvent>? {
        autoreleasepool {
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if sharedState.isActive {
                    CGEvent.tapEnable(tap: tapPort, enable: true)
                }
                return Unmanaged.passUnretained(event)
            }

            // 1. Always allow events tagged with our daemon/CLI magic userData.
            if event.getIntegerValueField(.eventSourceUserData) == IPCConstants.eventSourceUserData {
                return Unmanaged.passUnretained(event)
            }

            let snapshot = sharedState.snapshot()
            guard snapshot.isActive else {
                return Unmanaged.passUnretained(event)
            }

            // 2. Allow synthetic events from external trusted processes when targeting the virtual display.
            let sourcePID = event.getIntegerValueField(.eventSourceUnixProcessID)
            if sourcePID != 0 {
                if Self.isKeyboardEvent(type) {
                    return snapshot.hasActiveVirtualDisplay ? Unmanaged.passUnretained(event) : nil
                }
                if Self.isMouseOrScrollEvent(type) {
                    if let virtualRect = snapshot.virtualDisplayRect,
                       virtualRect.contains(event.location) {
                        return Unmanaged.passUnretained(event)
                    }
                    return nil
                }
                return nil
            }

            // 3. Physical hardware input (eventSourceUnixProcessID == 0).
            if Self.isMouseMoveEvent(type) {
                if !snapshot.isUnlockUIRevealed {
                    revealUnlockUIIfNeeded()
                }
                if let primaryRect = snapshot.primaryPhysicalRect {
                    let location = event.location
                    let enteringVirtual = snapshot.virtualDisplayRect?.contains(location) ?? false
                    if enteringVirtual || !primaryRect.contains(location) {
                        let maxX = max(primaryRect.minX, primaryRect.maxX - 1.0)
                        let maxY = max(primaryRect.minY, primaryRect.maxY - 1.0)
                        let clampedPoint = CGPoint(
                            x: min(max(location.x, primaryRect.minX), maxX),
                            y: min(max(location.y, primaryRect.minY), maxY)
                        )
                        CGWarpMouseCursorPosition(clampedPoint)
                        return nil
                    }
                }
                return Unmanaged.passUnretained(event)
            }

            if Self.isMouseClickDragOrScrollEvent(type) {
                if !snapshot.isUnlockUIRevealed {
                    revealUnlockUIIfNeeded()
                }
                return nil
            }

            if Self.isKeyboardEvent(type) {
                syncCapsLockStateIfNeeded(from: event.flags)

                let wasAlreadyRevealed = snapshot.isUnlockUIRevealed
                if type == .keyDown {
                    if !wasAlreadyRevealed {
                        revealUnlockUIIfNeeded()
                    }
                    handlePhysicalKeyDown(event, wasPanelAlreadyRevealed: wasAlreadyRevealed)
                }
                return nil
            }

            return nil
        }
    }

    private func syncCapsLockStateIfNeeded(from flags: CGEventFlags) {
        let capsLockOn = flags.contains(.maskAlphaShift)
        guard sharedState.updateCapsLockIfChanged(capsLockOn) else {
            return
        }
        Task { @MainActor [weak self] in
            guard let self, self.sharedState.isActive else { return }
            self._viewModel?.isCapsLockOn = capsLockOn
        }
    }

    private func revealUnlockUIIfNeeded() {
        let capsLockOn = CGEventSource.flagsState(.hidSystemState).contains(.maskAlphaShift)
        guard sharedState.markUnlockUIRevealedIfNeeded(capsLockOn: capsLockOn) else {
            return
        }
        Task { @MainActor [weak self] in
            guard let self, self.sharedState.isActive else { return }
            let vm = self.viewModel
            vm.isCapsLockOn = capsLockOn
            withAnimation(.easeInOut(duration: 0.2)) {
                vm.isUnlockUIRevealed = true
            }
        }
    }

    private func handlePhysicalKeyDown(_ event: CGEvent, wasPanelAlreadyRevealed: Bool) {
        let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))

        // UX-09: When the unlock panel was not yet revealed, pressing non-character/wake keys
        // (Space, Return, Escape, Tab, Delete, arrows, etc.) only reveals the panel cleanly
        // without inserting stray characters or showing an empty-password error.
        if !wasPanelAlreadyRevealed && Self.isWakeOnlyKeyCode(keyCode) {
            return
        }

        if keyCode == kVK_Escape {
            switch sharedState.handleEscapeKey() {
            case .ignored:
                return
            case .clearedBuffer:
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self._viewModel?.passwordLength = 0
                    self._viewModel?.errorMessage = nil
                }
                return
            case .collapsedPanel:
                Task { @MainActor [weak self] in
                    guard let self, self.sharedState.isActive else { return }
                    withAnimation(.easeInOut(duration: 0.2)) {
                        self._viewModel?.isUnlockUIRevealed = false
                    }
                    self._viewModel?.passwordLength = 0
                    self._viewModel?.errorMessage = nil
                }
                return
            }
        }

        if keyCode == kVK_Delete {
            guard let newLength = sharedState.backspacePasswordBuffer() else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self._viewModel?.passwordLength = newLength
            }
            return
        }

        if keyCode == kVK_Return || keyCode == kVK_ANSI_KeypadEnter {
            submitPasswordForVerification()
            return
        }

        // Ignore Command / Control chords (e.g. Cmd+Q, Cmd+Tab, Ctrl+C).
        let blockedModifiers: CGEventFlags = [.maskCommand, .maskControl]
        if !event.flags.intersection(blockedModifiers).isEmpty {
            return
        }

        var buffer = [UniChar](repeating: 0, count: 16)
        var actualLength = 0
        event.keyboardGetUnicodeString(
            maxStringLength: buffer.count,
            actualStringLength: &actualLength,
            unicodeString: &buffer
        )
        defer {
            Self.zeroize(&buffer)
        }

        guard actualLength > 0 else { return }
        let units = Array(buffer.prefix(actualLength))
        let printableUnits = Self.filterPrintableUTF16Units(units)
        guard !printableUnits.isEmpty else { return }

        // If waking from idle with a whitespace character (e.g. layout-mapped space), only reveal panel.
        if !wasPanelAlreadyRevealed, printableUnits.allSatisfy({ $0 == 0x20 }) {
            return
        }

        guard let newLength = sharedState.appendPasswordUnits(
            printableUnits,
            maxLength: Self.maxPasswordLength
        ) else {
            return
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            self._viewModel?.passwordLength = newLength
            self._viewModel?.errorMessage = nil
        }
    }

    private func submitPasswordForVerification() {
        switch sharedState.beginPasswordVerification() {
        case .ignored:
            return
        case .empty:
            Task { @MainActor [weak self] in
                self?._viewModel?.errorMessage = "请输入 Mac 登录密码"
            }
            return
        case let .candidate(candidateUnits, attemptID):
            Task { @MainActor [weak self] in
                self?._viewModel?.isAuthenticating = true
                self?._viewModel?.errorMessage = nil
            }

            Task.detached(priority: .userInitiated) { [weak self] in
                var mutableUnits = candidateUnits
                defer {
                    PrivacyCurtain.zeroize(&mutableUnits)
                }
                guard let self else { return }

                let outcome: PasswordVerificationOutcome
                do {
                    let password = String(utf16CodeUnits: mutableUnits, count: mutableUnits.count)
                    let verified = try self.credentialStore.verifyLocalPassword(password)
                    outcome = verified ? .succeeded : .wrongPassword
                } catch {
                    outcome = .systemError
                }

                await self.completePasswordVerification(outcome: outcome, attemptID: attemptID)
            }
        }
    }

    @MainActor
    private func completePasswordVerification(outcome: PasswordVerificationOutcome, attemptID: UUID) {
        switch outcome {
        case .succeeded:
            guard let callback = sharedState.finishPasswordVerificationSuccess(attemptID: attemptID) else { return }
            _viewModel?.isAuthenticating = false
            _viewModel?.passwordLength = 0
            _viewModel?.errorMessage = nil
            callback(.localUserUnlocked)

        case .systemError:
            guard sharedState.finishPasswordVerificationSystemError(attemptID: attemptID) else { return }
            _viewModel?.isAuthenticating = false
            _viewModel?.passwordLength = 0
            _viewModel?.errorMessage = "本机验证暂时不可用，请稍后重新输入 Mac 登录密码"

        case .wrongPassword:
            guard let result = sharedState.finishPasswordVerificationFailure(
                attemptID: attemptID, maxAttempts: Self.maxPasswordAttempts
            ) else { return }
            let remainingAttempts = max(0, Self.maxPasswordAttempts - result.failureCount)
            _viewModel?.isAuthenticating = false
            _viewModel?.passwordLength = 0
            _viewModel?.failureCount = result.failureCount
            if result.exceededMaxAttempts {
                _viewModel?.errorMessage = "连续输错 3 次，正在安全锁定屏幕..."
                result.callback?(.maxPasswordAttemptsExceeded)
            } else if remainingAttempts == 1 {
                _viewModel?.errorMessage = "密码不正确，仅剩最后 1 次机会（再次输错将立即锁屏）"
            } else {
                _viewModel?.errorMessage = "密码不正确，还可重试 \(remainingAttempts) 次"
            }
        }
    }

    // MARK: - Event Type & Buffer Utilities

    private static func isKeyboardEvent(_ type: CGEventType) -> Bool {
        type == .keyDown || type == .keyUp || type == .flagsChanged
    }

    private static func isMouseMoveEvent(_ type: CGEventType) -> Bool {
        type == .mouseMoved
    }

    private static func isMouseClickDragOrScrollEvent(_ type: CGEventType) -> Bool {
        switch type {
        case .leftMouseDown, .leftMouseUp,
             .rightMouseDown, .rightMouseUp,
             .otherMouseDown, .otherMouseUp,
             .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
             .scrollWheel:
            return true
        default:
            return false
        }
    }

    private static func isMouseOrScrollEvent(_ type: CGEventType) -> Bool {
        isMouseMoveEvent(type) || isMouseClickDragOrScrollEvent(type)
    }

    private static func isWakeOnlyKeyCode(_ keyCode: Int) -> Bool {
        switch keyCode {
        case kVK_Space,
             kVK_Return,
             kVK_ANSI_KeypadEnter,
             kVK_Escape,
             kVK_Tab,
             kVK_Delete,
             kVK_ForwardDelete,
             kVK_LeftArrow,
             kVK_RightArrow,
             kVK_UpArrow,
             kVK_DownArrow,
             kVK_Home,
             kVK_End,
             kVK_PageUp,
             kVK_PageDown,
             kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6,
             kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12:
            return true
        default:
            return false
        }
    }

    private static func filterPrintableUTF16Units(_ units: [UInt16]) -> [UInt16] {
        var result: [UInt16] = []
        result.reserveCapacity(units.count)
        for unit in units {
            // Skip ASCII control chars (0x00...0x1F) and DEL (0x7F) and macOS function key PUA range (0xF700...0xF8FF).
            if unit < 0x20 || unit == 0x7F || (unit >= 0xF700 && unit <= 0xF8FF) {
                continue
            }
            result.append(unit)
        }
        return result
    }

    fileprivate static func zeroize(_ buffer: inout [UInt16]) {
        guard !buffer.isEmpty else { return }
        buffer.withUnsafeMutableBufferPointer { ptr in
            if let base = ptr.baseAddress {
                let byteCount = ptr.count * MemoryLayout<UInt16>.stride
                _ = memset_s(base, byteCount, 0, byteCount)
            }
        }
        buffer.removeAll(keepingCapacity: false)
    }
}

// MARK: - Lock-Protected Shared State & Screen Observer Box

extension PrivacyCurtain {
    private enum PasswordVerificationOutcome {
        case succeeded
        case wrongPassword
        case systemError
    }

    enum EscapeAction {
        case ignored
        case clearedBuffer
        case collapsedPanel
    }

    struct TapSnapshot: Sendable {
        let isActive: Bool
        let hasActiveVirtualDisplay: Bool
        let virtualDisplayRect: CGRect?
        let primaryPhysicalRect: CGRect?
        let isUnlockUIRevealed: Bool
    }

    enum VerificationStart {
        case ignored
        case empty
        case candidate([UInt16], attemptID: UUID)
    }

    struct FailureResult {
        let failureCount: Int
        let exceededMaxAttempts: Bool
        let callback: (@Sendable (PrivacyCurtainEvent) -> Void)?
    }

    final class ScreenObserverBox: @unchecked Sendable {
        private let lock = NSLock()
        private var observer: NSObjectProtocol?

        var hasObserver: Bool {
            lock.lock()
            defer { lock.unlock() }
            return observer != nil
        }

        func replace(with newObserver: NSObjectProtocol) {
            lock.lock()
            let previous = observer
            observer = newObserver
            lock.unlock()

            if let previous {
                NotificationCenter.default.removeObserver(previous)
            }
        }

        func removeAll() {
            lock.lock()
            let existing = observer
            observer = nil
            lock.unlock()

            if let existing {
                NotificationCenter.default.removeObserver(existing)
            }
        }
    }

    final class SharedState: @unchecked Sendable {
        private let lock = NSLock()
        private var _isActive = false
        private var _excludedDisplayID: UInt32?
        private var _virtualDisplayRect: CGRect?
        private var _primaryPhysicalRect: CGRect?
        private var _isUnlockUIRevealed = false
        private var _isCapsLockOn = false
        private var _passwordAttemptID: UUID?
        private var _passwordBuffer: [UInt16] = []
        private var _consecutiveFailureCount = 0
        private var _hasEmittedTerminalEvent = false
        private var _onEvent: (@Sendable (PrivacyCurtainEvent) -> Void)?

        var isActive: Bool {
            lock.lock()
            defer { lock.unlock() }
            return _isActive
        }

        var excludedDisplayID: UInt32? {
            lock.lock()
            defer { lock.unlock() }
            return _excludedDisplayID
        }

        func activate(
            excludedDisplayID: UInt32?,
            virtualDisplayRect: CGRect?,
            initialCapsLockOn: Bool,
            onEvent: @escaping @Sendable (PrivacyCurtainEvent) -> Void
        ) {
            lock.lock()
            defer { lock.unlock() }
            PrivacyCurtain.zeroize(&_passwordBuffer)
            _isActive = true
            _excludedDisplayID = excludedDisplayID
            _virtualDisplayRect = virtualDisplayRect
            _isUnlockUIRevealed = false
            _isCapsLockOn = initialCapsLockOn
            _passwordAttemptID = nil
            _consecutiveFailureCount = 0
            _hasEmittedTerminalEvent = false
            _onEvent = onEvent
        }

        func updateExcludedDisplay(displayID: UInt32, virtualDisplayRect: CGRect?) {
            lock.lock()
            defer { lock.unlock() }
            _excludedDisplayID = displayID
            _virtualDisplayRect = virtualDisplayRect
        }

        func updateDisplayGeometry(virtualDisplayRect: CGRect?, primaryPhysicalRect: CGRect?) {
            lock.lock()
            defer { lock.unlock() }
            _virtualDisplayRect = virtualDisplayRect
            _primaryPhysicalRect = primaryPhysicalRect
        }

        func deactivateAndZeroize() {
            lock.lock()
            defer { lock.unlock() }
            _isActive = false
            _excludedDisplayID = nil
            _virtualDisplayRect = nil
            _primaryPhysicalRect = nil
            _isUnlockUIRevealed = false
            _isCapsLockOn = false
            _passwordAttemptID = nil
            _consecutiveFailureCount = 0
            _hasEmittedTerminalEvent = false
            _onEvent = nil
            PrivacyCurtain.zeroize(&_passwordBuffer)
        }

        func resetAndZeroize() {
            deactivateAndZeroize()
        }

        func snapshot() -> TapSnapshot {
            lock.lock()
            defer { lock.unlock() }
            return TapSnapshot(
                isActive: _isActive,
                hasActiveVirtualDisplay: _excludedDisplayID != nil && _virtualDisplayRect != nil,
                virtualDisplayRect: _virtualDisplayRect,
                primaryPhysicalRect: _primaryPhysicalRect,
                isUnlockUIRevealed: _isUnlockUIRevealed
            )
        }

        func updateCapsLockIfChanged(_ capsLockOn: Bool) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard _isActive, _isCapsLockOn != capsLockOn else {
                return false
            }
            _isCapsLockOn = capsLockOn
            return true
        }

        func markUnlockUIRevealedIfNeeded(capsLockOn: Bool) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard _isActive, !_isUnlockUIRevealed else {
                return false
            }
            _isUnlockUIRevealed = true
            _isCapsLockOn = capsLockOn
            return true
        }

        func handleEscapeKey() -> EscapeAction {
            lock.lock()
            defer { lock.unlock() }
            guard _isActive, _passwordAttemptID == nil, !_hasEmittedTerminalEvent else {
                return .ignored
            }
            if _passwordBuffer.isEmpty {
                if _isUnlockUIRevealed {
                    _isUnlockUIRevealed = false
                    return .collapsedPanel
                }
                return .ignored
            }
            PrivacyCurtain.zeroize(&_passwordBuffer)
            return .clearedBuffer
        }

        func backspacePasswordBuffer() -> Int? {
            lock.lock()
            defer { lock.unlock() }
            guard _isActive, _passwordAttemptID == nil, !_hasEmittedTerminalEvent else {
                return nil
            }
            guard !_passwordBuffer.isEmpty else {
                return 0
            }
            let lastIndex = _passwordBuffer.count - 1
            let lastUnit = _passwordBuffer[lastIndex]
            _passwordBuffer[lastIndex] = 0
            _passwordBuffer.removeLast()

            // Remove paired high surrogate if the popped element was a low surrogate.
            if (0xDC00...0xDFFF).contains(lastUnit),
               !_passwordBuffer.isEmpty,
               (0xD800...0xDBFF).contains(_passwordBuffer[_passwordBuffer.count - 1]) {
                _passwordBuffer[_passwordBuffer.count - 1] = 0
                _passwordBuffer.removeLast()
            }
            return Self.characterCount(of: _passwordBuffer)
        }

        func appendPasswordUnits(_ units: [UInt16], maxLength: Int) -> Int? {
            lock.lock()
            defer { lock.unlock() }
            guard _isActive, _passwordAttemptID == nil, !_hasEmittedTerminalEvent else {
                return nil
            }
            let remainingCapacity = max(0, maxLength - _passwordBuffer.count)
            if remainingCapacity > 0 {
                _passwordBuffer.append(contentsOf: units.prefix(remainingCapacity))
            }
            return Self.characterCount(of: _passwordBuffer)
        }

        func beginPasswordVerification() -> VerificationStart {
            lock.lock()
            defer { lock.unlock() }
            guard _isActive, _passwordAttemptID == nil, !_hasEmittedTerminalEvent else {
                return .ignored
            }
            guard !_passwordBuffer.isEmpty else {
                return .empty
            }
            let copy = _passwordBuffer
            PrivacyCurtain.zeroize(&_passwordBuffer)
            let attemptID = UUID()
            _passwordAttemptID = attemptID
            return .candidate(copy, attemptID: attemptID)
        }

        // Called under lock. A delayed result must never authorize or update a subsequent curtain.
        private func consumePasswordAttempt(_ attemptID: UUID) -> Bool {
            guard _isActive, !_hasEmittedTerminalEvent, _passwordAttemptID == attemptID else { return false }
            _passwordAttemptID = nil
            return true
        }

        func finishPasswordVerificationSuccess(attemptID: UUID) -> (@Sendable (PrivacyCurtainEvent) -> Void)? {
            lock.lock()
            defer { lock.unlock() }
            guard consumePasswordAttempt(attemptID) else { return nil }
            _hasEmittedTerminalEvent = true
            return _onEvent
        }

        func finishPasswordVerificationSystemError(attemptID: UUID) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return consumePasswordAttempt(attemptID)
        }

        func finishPasswordVerificationFailure(attemptID: UUID, maxAttempts: Int) -> FailureResult? {
            lock.lock()
            defer { lock.unlock() }
            guard consumePasswordAttempt(attemptID) else { return nil }
            _consecutiveFailureCount += 1
            let exceeded = _consecutiveFailureCount >= maxAttempts
            var callback: (@Sendable (PrivacyCurtainEvent) -> Void)?
            if exceeded {
                _hasEmittedTerminalEvent = true
                callback = _onEvent
            }
            return FailureResult(
                failureCount: _consecutiveFailureCount,
                exceededMaxAttempts: exceeded,
                callback: callback
            )
        }

        private static func characterCount(of utf16Units: [UInt16]) -> Int {
            var count = 0
            for unit in utf16Units {
                if !(0xDC00...0xDFFF).contains(unit) {
                    count += 1
                }
            }
            return count
        }
    }
}

// MARK: - Dedicated RunLoop CGEventTap Runner

private extension PrivacyCurtain {
    final class EventTapCallbackBox {
        let handler: @Sendable (CGEventType, CGEvent, CFMachPort) -> Unmanaged<CGEvent>?
        var machPort: CFMachPort?

        init(handler: @escaping @Sendable (CGEventType, CGEvent, CFMachPort) -> Unmanaged<CGEvent>?) {
            self.handler = handler
        }
    }

    final class LockedErrorBox: @unchecked Sendable {
        private let lock = NSLock()
        private var _error: Error?

        func set(_ error: Error) {
            lock.lock()
            _error = error
            lock.unlock()
        }

        func get() -> Error? {
            lock.lock()
            defer { lock.unlock() }
            return _error
        }
    }

    final class OnceSignal: @unchecked Sendable {
        private let lock = NSLock()
        private var signaled = false
        private let semaphore: DispatchSemaphore

        init(_ semaphore: DispatchSemaphore) {
            self.semaphore = semaphore
        }

        func signalOnce() {
            lock.lock()
            let shouldSignal = !signaled
            signaled = true
            lock.unlock()
            if shouldSignal {
                semaphore.signal()
            }
        }
    }

    final class EventTapRunner: @unchecked Sendable {
        private let lock = NSLock()
        private var tapThread: Thread?
        private var runLoop: CFRunLoop?
        private var machPort: CFMachPort?
        private var exitSemaphore: DispatchSemaphore?
        private var isStartingOrRunning = false
        private var stopRequested = false

        deinit {
            stop()
        }

        var isRunning: Bool {
            lock.lock()
            defer { lock.unlock() }
            return isStartingOrRunning
        }

        private func isStopRequested() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return stopRequested
        }

        func start(
            handler: @escaping @Sendable (CGEventType, CGEvent, CFMachPort) -> Unmanaged<CGEvent>?
        ) throws {
            let startSemaphore = DispatchSemaphore(value: 0)
            let startSignal = OnceSignal(startSemaphore)
            let exitSemaphore = DispatchSemaphore(value: 0)
            let startErrorBox = LockedErrorBox()

            let thread = Thread { [weak self] in
                autoreleasepool {
                    guard let self else {
                        startSignal.signalOnce()
                        exitSemaphore.signal()
                        return
                    }

                    let finishWithFailure: (Error) -> Void = { error in
                        startErrorBox.set(error)
                        self.lock.lock()
                        self.machPort = nil
                        self.runLoop = nil
                        self.tapThread = nil
                        self.exitSemaphore = nil
                        self.isStartingOrRunning = false
                        self.stopRequested = false
                        self.lock.unlock()
                        startSignal.signalOnce()
                        exitSemaphore.signal()
                    }

                    if self.isStopRequested() {
                        self.lock.lock()
                        self.machPort = nil
                        self.runLoop = nil
                        self.tapThread = nil
                        self.exitSemaphore = nil
                        self.isStartingOrRunning = false
                        self.stopRequested = false
                        self.lock.unlock()
                        startSignal.signalOnce()
                        exitSemaphore.signal()
                        return
                    }

                    let box = EventTapCallbackBox(handler: handler)
                    let opaqueBox = Unmanaged.passRetained(box).toOpaque()

                    let mask = Self.interceptedEventMask
                    guard let port = CGEvent.tapCreate(
                        tap: .cghidEventTap,
                        place: .headInsertEventTap,
                        options: .defaultTap,
                        eventsOfInterest: mask,
                        callback: { _, type, event, userInfo in
                            autoreleasepool {
                                guard let userInfo else {
                                    return Unmanaged.passUnretained(event)
                                }
                                let box = Unmanaged<EventTapCallbackBox>.fromOpaque(userInfo).takeUnretainedValue()
                                guard let port = box.machPort else {
                                    return Unmanaged.passUnretained(event)
                                }
                                return box.handler(type, event, port)
                            }
                        },
                        userInfo: opaqueBox
                    ) else {
                        Unmanaged<EventTapCallbackBox>.fromOpaque(opaqueBox).release()
                        finishWithFailure(
                            DaemonError.permissionDenied(
                                "无法启动隐私保护拦截器：请先在「系统设置 → 隐私与安全性 → 辅助功能」中开启 GMS 权限（若已开启，请移除后重新勾选）。"
                            )
                        )
                        return
                    }

                    box.machPort = port
                    guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else {
                        CGEvent.tapEnable(tap: port, enable: false)
                        CFMachPortInvalidate(port)
                        box.machPort = nil
                        Unmanaged<EventTapCallbackBox>.fromOpaque(opaqueBox).release()
                        finishWithFailure(
                            DaemonError.internalError("无法初始化隐私保护拦截服务，请重启 GMS 后重试。")
                        )
                        return
                    }

                    let currentRunLoop = CFRunLoopGetCurrent()
                    self.lock.lock()
                    let alreadyStopped = self.stopRequested
                    if !alreadyStopped {
                        self.machPort = port
                        self.runLoop = currentRunLoop
                    }
                    self.lock.unlock()

                    if !alreadyStopped {
                        CFRunLoopAddSource(currentRunLoop, source, .commonModes)
                        CGEvent.tapEnable(tap: port, enable: true)

                        // Signal startSemaphore from inside the active CFRunLoop so any subsequent
                        // stop() calling CFRunLoopStop(currentRunLoop) cannot race ahead of CFRunLoopRun().
                        CFRunLoopPerformBlock(currentRunLoop, CFRunLoopMode.commonModes.rawValue) { [weak self] in
                            if self?.isStopRequested() ?? true {
                                CFRunLoopStop(currentRunLoop)
                            }
                            startSignal.signalOnce()
                        }
                        CFRunLoopWakeUp(currentRunLoop)

                        if !self.isStopRequested() {
                            CFRunLoopRun()
                        }
                        startSignal.signalOnce()
                        CFRunLoopRemoveSource(currentRunLoop, source, .commonModes)
                    } else {
                        startSignal.signalOnce()
                    }

                    CGEvent.tapEnable(tap: port, enable: false)
                    CFMachPortInvalidate(port)
                    box.machPort = nil
                    Unmanaged<EventTapCallbackBox>.fromOpaque(opaqueBox).release()

                    self.lock.lock()
                    self.machPort = nil
                    self.runLoop = nil
                    self.tapThread = nil
                    self.exitSemaphore = nil
                    self.isStartingOrRunning = false
                    self.stopRequested = false
                    self.lock.unlock()

                    exitSemaphore.signal()
                }
            }

            thread.name = "net.lesir.gms.privacy-curtain-event-tap"
            thread.qualityOfService = .userInteractive

            // Atomically claim the running slot under lock before spawning the thread.
            lock.lock()
            if isStartingOrRunning {
                lock.unlock()
                return
            }
            isStartingOrRunning = true
            stopRequested = false
            self.tapThread = thread
            self.exitSemaphore = exitSemaphore
            lock.unlock()

            thread.start()
            startSemaphore.wait()

            if let error = startErrorBox.get() {
                throw error
            }
        }

        func stop() {
            lock.lock()
            stopRequested = true
            let port = machPort
            let loop = runLoop
            let thread = tapThread
            let semaphore = exitSemaphore
            lock.unlock()

            if let port {
                CGEvent.tapEnable(tap: port, enable: false)
                CFMachPortInvalidate(port)
            }
            if let loop {
                CFRunLoopStop(loop)
            }

            if let semaphore, thread !== Thread.current {
                _ = semaphore.wait(timeout: .now() + .seconds(2))
            }
        }

        private static var interceptedEventMask: CGEventMask {
            let types: [CGEventType] = [
                .keyDown,
                .keyUp,
                .flagsChanged,
                .mouseMoved,
                .leftMouseDown,
                .leftMouseUp,
                .rightMouseDown,
                .rightMouseUp,
                .otherMouseDown,
                .otherMouseUp,
                .leftMouseDragged,
                .rightMouseDragged,
                .otherMouseDragged,
                .scrollWheel
            ]
            return types.reduce(CGEventMask(0)) { partial, eventType in
                partial | (CGEventMask(1) << eventType.rawValue)
            }
        }
    }
}

// MARK: - Curtain Window & SwiftUI Unlock Overlay

private final class CurtainWindow: NSWindow {
    var isPrimaryCurtain: Bool = false

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class CurtainViewModel: ObservableObject {
    @Published var copy: PrivacyCurtainCopy = .default
    @Published var isUnlockUIRevealed: Bool = false
    @Published var passwordLength: Int = 0
    @Published var failureCount: Int = 0
    @Published var errorMessage: String?
    @Published var isAuthenticating: Bool = false
    @Published var isCapsLockOn: Bool = false

    func reset() {
        isUnlockUIRevealed = false
        passwordLength = 0
        failureCount = 0
        errorMessage = nil
        isAuthenticating = false
        isCapsLockOn = false
    }
}

private struct BlinkingCursorView: View {
    @State private var isVisible = true

    var body: some View {
        RoundedRectangle(cornerRadius: 1, style: .continuous)
            .fill(Color.white.opacity(0.9))
            .frame(width: 2, height: 18)
            .opacity(isVisible ? 1.0 : 0.15)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.55).repeatForever(autoreverses: true)) {
                    isVisible = false
                }
            }
    }
}

private struct PrivacyCurtainOverlayView: View {
    @ObservedObject var viewModel: CurtainViewModel
    let isPrimaryPhysicalScreen: Bool

    private static let visibleDotCap = 24
    private static let overflowVisibleDotCount = 18

    // Low-glare OLED-friendly slate tones with WCAG AA+ contrast on pure black.
    private static let slateColor = Color(
        red: PrivacyCurtainPalette.primaryRGB.red,
        green: PrivacyCurtainPalette.primaryRGB.green,
        blue: PrivacyCurtainPalette.primaryRGB.blue
    )
    private static let subtitleSlateColor = Color(
        red: PrivacyCurtainPalette.subtitleRGB.red,
        green: PrivacyCurtainPalette.subtitleRGB.green,
        blue: PrivacyCurtainPalette.subtitleRGB.blue
    )
    private static let secondarySlateColor = Color(
        red: PrivacyCurtainPalette.secondaryRGB.red,
        green: PrivacyCurtainPalette.secondaryRGB.green,
        blue: PrivacyCurtainPalette.secondaryRGB.blue
    )

    private var maskedPasswordText: String {
        if viewModel.passwordLength <= Self.visibleDotCap {
            return String(repeating: "•", count: viewModel.passwordLength)
        }
        return "…" + String(repeating: "•", count: Self.overflowVisibleDotCount)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if isPrimaryPhysicalScreen {
                VStack(spacing: 24) {
                    VStack(spacing: 12) {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 38, weight: .medium))
                            .foregroundStyle(Self.slateColor)

                        Text(viewModel.copy.effectivePrimaryTitle)
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(Self.slateColor)
                            .multilineTextAlignment(.center)

                        Text(viewModel.copy.effectivePrimarySubtitle)
                            .font(.system(size: 14, weight: .regular))
                            .foregroundStyle(Self.subtitleSlateColor)
                            .multilineTextAlignment(.center)

                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.shield")
                                .font(.system(size: 12, weight: .medium))
                            Text(PrivacyCurtainCopy.fixedTakeoverNotice)
                                .font(.system(size: 12.5, weight: .medium))
                        }
                        .foregroundStyle(Self.subtitleSlateColor)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color.white.opacity(0.06))
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .stroke(Self.subtitleSlateColor.opacity(0.28), lineWidth: 1)
                        )
                        .padding(.top, 4)
                    }
                    .frame(maxWidth: 560)

                    if viewModel.isUnlockUIRevealed {
                        unlockPanel
                            .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    }
                }
                .padding(32)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 28, weight: .medium))
                        .foregroundStyle(Self.secondarySlateColor)

                    Text(viewModel.copy.effectiveSecondaryMessage)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Self.secondarySlateColor)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 480)

                    Text(PrivacyCurtainCopy.fixedSecondaryTakeoverNotice)
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(Self.secondarySlateColor.opacity(0.92))
                        .multilineTextAlignment(.center)
                }
                .padding(24)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var unlockPanel: some View {
        VStack(spacing: 14) {
            // Masked password display fed by CGEventTap physical keystrokes.
            HStack(spacing: 6) {
                if viewModel.passwordLength == 0 {
                    if !viewModel.isAuthenticating {
                        BlinkingCursorView()
                    }
                    Text("输入 Mac 登录密码后按回车确认")
                        .font(.system(size: 14))
                        .foregroundStyle(Self.slateColor.opacity(0.82))
                } else {
                    Text(maskedPasswordText)
                        .font(.system(size: 18, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Color.white.opacity(0.94))
                        .lineLimit(1)
                    if !viewModel.isAuthenticating {
                        BlinkingCursorView()
                    }
                }

                Spacer(minLength: 4)

                if viewModel.passwordLength > Self.visibleDotCap {
                    Text("\(viewModel.passwordLength) 位")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(Self.slateColor.opacity(0.9))
                }

                if viewModel.isAuthenticating {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .padding(.horizontal, 14)
            .frame(width: 368, height: 44)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.white.opacity(0.09))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color.white.opacity(0.45), lineWidth: 1.5)
            )
            .shadow(color: Self.slateColor.opacity(0.32), radius: 6, x: 0, y: 0)

            if viewModel.isCapsLockOn {
                HStack(spacing: 6) {
                    Image(systemName: "capslock.fill")
                        .font(.system(size: 12, weight: .semibold))
                    Text("大写锁定已开启")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(Color(red: 0.98, green: 0.78, blue: 0.32))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(
                    Capsule(style: .continuous)
                        .fill(Color(red: 0.98, green: 0.78, blue: 0.32).opacity(0.14))
                )
            }

            if let errorMessage = viewModel.errorMessage {
                Text(errorMessage)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color(red: 0.96, green: 0.45, blue: 0.45))
                    .multilineTextAlignment(.center)
            } else if viewModel.failureCount > 0 {
                Text("还可重试 \(max(0, 3 - viewModel.failureCount)) 次 · Delete 删字 · Esc 清空")
                    .font(.system(size: 12))
                    .foregroundStyle(Self.slateColor.opacity(0.88))
                    .multilineTextAlignment(.center)
            } else {
                Text("输入密码后按回车确认 · Delete 删字 · Esc 清空 · 连续输错 3 次将立即锁定屏幕")
                    .font(.system(size: 12))
                    .foregroundStyle(Self.slateColor.opacity(0.78))
                    .multilineTextAlignment(.center)
            }
        }
        .padding(22)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.white.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Self.slateColor.opacity(0.28), lineWidth: 1)
        )
    }
}
