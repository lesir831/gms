// Sources/GMSDaemonCore/VirtualDisplayHost.swift
import AppKit
import ApplicationServices
import CoreGraphics
import CPrivateBridge
import Foundation
import ImageIO
import ScreenCaptureKit
import SharedProtocol
import UniformTypeIdentifiers

public actor VirtualDisplayHost: VirtualDisplayHosting {
    private let widthPoints: UInt
    private let heightPoints: UInt
    private let refreshRate: Double
    private let hiDPI: Bool

    private var activeHandle: MRGVirtualDisplayHandle?
    private var activeInfo: VirtualDisplayInfo?
    private var originalDisplayBounds: [CGDirectDisplayID: CGRect] = [:]
    private var originalMainDisplayID: CGDirectDisplayID?
    private var madeVirtualMain: Bool = false

    public init(
        widthPoints: UInt = 1920,
        heightPoints: UInt = 1080,
        refreshRate: Double = 60.0,
        hiDPI: Bool = true
    ) {
        self.widthPoints = widthPoints
        self.heightPoints = heightPoints
        self.refreshRate = refreshRate
        self.hiDPI = hiDPI
    }

    public func createVirtualDisplay(makeMain: Bool) async throws -> VirtualDisplayInfo {
        if activeHandle != nil {
            destroyVirtualDisplay()
        }

        let previousMainID = CGMainDisplayID()
        let previousBounds = try Self.activeDisplayBounds()
        let virtualOrigin = Self.adjacentOrigin(to: Array(previousBounds.values), width: CGFloat(widthPoints), onLeft: makeMain)

        let config = MRGVirtualDisplayConfig()
        config.name = "GMS Virtual Display"
        config.widthPoints = widthPoints
        config.heightPoints = heightPoints
        config.refreshRate = refreshRate
        config.hiDPI = hiDPI

        guard let handle = MRGVirtualDisplayHandle(config: config) else {
            throw DaemonError.virtualDisplayFailed("Failed to create CGVirtualDisplay handle")
        }

        let virtualID = handle.displayID
        guard virtualID != kCGNullDirectDisplay, virtualID != 0 else {
            handle.invalidate()
            throw DaemonError.virtualDisplayFailed("Virtual display created with invalid displayID 0")
        }

        activeHandle = handle
        originalDisplayBounds = previousBounds
        originalMainDisplayID = previousMainID != kCGNullDirectDisplay ? previousMainID : nil
        let actualBounds: CGRect
        do {
            _ = try await waitForDisplay(handle, displayID: virtualID, arrangedAsMain: nil)
            let alreadyMain = CGMainDisplayID() == virtualID && CGDisplayIsActive(virtualID) != 0
                && CGDisplayIsInMirrorSet(virtualID) == 0
            if !makeMain || !alreadyMain {
                do {
                    try configureExtendedDesktop(
                        virtualID: virtualID, previousBounds: previousBounds,
                        virtualOrigin: virtualOrigin, makeMain: makeMain
                    )
                } catch {
                    // A headless Mac can remove its placeholder display as the virtual display appears.
                    // Restart the transaction with only the virtual origin. WindowServer arranges the rest.
                    guard makeMain, !previousBounds.isEmpty else { throw error }
                    try configureExtendedDesktop(
                        virtualID: virtualID, previousBounds: [:],
                        virtualOrigin: virtualOrigin, makeMain: true
                    )
                }
                madeVirtualMain = makeMain
            }
            actualBounds = try await waitForDisplay(handle, displayID: virtualID, arrangedAsMain: makeMain)
        } catch {
            if activeHandle === handle {
                destroyVirtualDisplay()
            }
            throw error
        }

        let displayBounds = DisplayBounds(
            x: Int(actualBounds.origin.x.rounded()),
            y: Int(actualBounds.origin.y.rounded()),
            width: Int(actualBounds.size.width.rounded()),
            height: Int(actualBounds.size.height.rounded())
        )

        let pixelScale = hiDPI ? 2 : 1
        let info = VirtualDisplayInfo(
            displayID: virtualID,
            bounds: displayBounds,
            pixelWidth: Int(widthPoints) * pixelScale,
            pixelHeight: Int(heightPoints) * pixelScale,
            isHiDPI: hiDPI,
            isMainDisplay: CGMainDisplayID() == virtualID
        )

        self.activeInfo = info

        return info
    }

    public func destroyVirtualDisplay() {
        let handle = self.activeHandle
        let origMainID = self.originalMainDisplayID
        let previousBounds = self.originalDisplayBounds
        let wasMain = self.madeVirtualMain

        self.activeHandle = nil
        self.activeInfo = nil
        self.originalDisplayBounds = [:]
        self.originalMainDisplayID = nil
        self.madeVirtualMain = false

        if wasMain,
           let origMainID,
           origMainID != kCGNullDirectDisplay,
           CGDisplayIsOnline(origMainID) != 0 {
            var configRef: CGDisplayConfigRef?
            if CGBeginDisplayConfiguration(&configRef) == .success, let config = configRef {
                var ok = true
                for (displayID, bounds) in previousBounds where CGDisplayIsActive(displayID) != 0 {
                    if !Self.setOrigin(bounds.origin, for: displayID, in: config) {
                        ok = false
                        break
                    }
                }
                if ok, let virtualID = handle?.displayID, virtualID != kCGNullDirectDisplay,
                   CGDisplayIsOnline(virtualID) != 0 {
                    let edge = Self.adjacentOrigin(to: Array(previousBounds.values), width: CGFloat(widthPoints), onLeft: false)
                    ok = Self.setOrigin(edge, for: virtualID, in: config)
                }
                if ok {
                    _ = CGCompleteDisplayConfiguration(config, .forAppOnly)
                } else {
                    _ = CGCancelDisplayConfiguration(config)
                }
            }
        }

        handle?.invalidate()
    }

    public func captureScreenshot(to outputPath: String) async throws -> ScreenshotOutput {
        guard let handle = activeHandle, let activeInfo else {
            throw DaemonError.screenshotFailed("No active virtual display for screenshot capture")
        }

        let trimmedPath = outputPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty else {
            throw DaemonError.invalidRequest("Screenshot output path must not be empty")
        }

        // Scope SCDisplay / SCContentFilter / SCStreamConfiguration to captureVirtualDisplayImage
        // so ScreenCaptureKit objects are released immediately before PNG encoding begins.
        let cgImage = try await captureVirtualDisplayImage(
            handle: handle,
            displayID: activeInfo.displayID,
            pixelWidth: activeInfo.pixelWidth,
            pixelHeight: activeInfo.pixelHeight
        )

        guard activeHandle === handle, handle.displayID == activeInfo.displayID else {
            throw DaemonError.screenshotFailed("Virtual display was released during capture")
        }
        try Task.checkCancellation()
        return try Self.writePNGImage(cgImage, to: trimmedPath)
    }

    private func captureVirtualDisplayImage(
        handle: MRGVirtualDisplayHandle,
        displayID: CGDirectDisplayID,
        pixelWidth: Int,
        pixelHeight: Int
    ) async throws -> CGImage {
        let targetDisplay = try await findShareableDisplay(
            displayID: displayID,
            attempts: 4,
            retryDelayNanoseconds: 100_000_000
        )

        guard activeHandle === handle, handle.displayID == displayID else {
            throw DaemonError.screenshotFailed("Virtual display was released before capture")
        }

        let filter = SCContentFilter(display: targetDisplay, excludingWindows: [])
        let streamConfig = SCStreamConfiguration()
        streamConfig.width = pixelWidth
        streamConfig.height = pixelHeight
        streamConfig.showsCursor = true
        streamConfig.capturesAudio = false

        do {
            return try await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: streamConfig
            )
        } catch {
            if !CGPreflightScreenCaptureAccess() {
                throw DaemonError.permissionDenied(
                    "Screen Recording permission is required to capture screenshots: \(error.localizedDescription)"
                )
            }
            throw DaemonError.screenshotFailed(
                "SCScreenshotManager.captureImage failed: \(error.localizedDescription)"
            )
        }
    }

    private static func writePNGImage(_ cgImage: CGImage, to trimmedPath: String) throws -> ScreenshotOutput {
        try autoreleasepool {
            let outputURL = URL(fileURLWithPath: trimmedPath)
            let parentDir = outputURL.deletingLastPathComponent()
            do {
                try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
            } catch {
                throw DaemonError.screenshotFailed(
                    "Failed to create parent directory for screenshot '\(trimmedPath)': \(error.localizedDescription)"
                )
            }

            let encoded = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(
                encoded as CFMutableData,
                UTType.png.identifier as CFString,
                1,
                nil
            ) else {
                throw DaemonError.screenshotFailed("Failed to create PNG image destination at '\(trimmedPath)'")
            }

            CGImageDestinationAddImage(destination, cgImage, nil)
            guard CGImageDestinationFinalize(destination) else {
                throw DaemonError.screenshotFailed("Failed to write PNG screenshot to '\(trimmedPath)'")
            }

            try Task.checkCancellation()
            do {
                try (encoded as Data).write(to: outputURL, options: .atomic)
            } catch {
                throw DaemonError.screenshotFailed(
                    "Failed to save screenshot '\(trimmedPath)': \(error.localizedDescription)"
                )
            }
            return ScreenshotOutput(
                path: trimmedPath,
                width: cgImage.width,
                height: cgImage.height
            )
        }
    }

    public func moveWindows(appIdentifier: String) async throws -> WindowMoveOutput {
        guard let handle = activeHandle, let activeInfo else {
            throw DaemonError.windowMoveFailed("No active virtual display to move windows to")
        }

        let normalizedTarget = appIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedTarget.isEmpty else {
            throw DaemonError.invalidRequest("Application identifier must not be empty")
        }

        guard AXIsProcessTrusted() else {
            throw DaemonError.permissionDenied(
                "Accessibility permission is required to move application windows"
            )
        }

        let matchingPIDs = await findMatchingApplicationPIDs(for: normalizedTarget)
        guard !matchingPIDs.isEmpty else {
            throw DaemonError.windowMoveFailed(
                "No running application matching '\(normalizedTarget)'"
            )
        }

        guard activeHandle === handle, handle.displayID == activeInfo.displayID,
              CGDisplayIsActive(activeInfo.displayID) != 0 else {
            throw DaemonError.windowMoveFailed("Target virtual display is no longer active")
        }
        let targetRect = CGDisplayBounds(activeInfo.displayID)
        guard !targetRect.isEmpty else {
            throw DaemonError.windowMoveFailed("Target virtual display has no usable bounds")
        }

        var movedCount = 0
        for pid in matchingPIDs {
            try Task.checkCancellation()
            movedCount += try moveApplicationWindows(pid: pid, onto: targetRect)
        }

        guard movedCount > 0 else {
            throw DaemonError.windowMoveFailed("No movable windows found for '\(normalizedTarget)'")
        }
        return WindowMoveOutput(
            movedWindows: movedCount,
            displayId: activeInfo.displayID
        )
    }

    public func currentDisplayInfo() async -> VirtualDisplayInfo? {
        activeInfo
    }

    // MARK: - Private Display Arrangement Helpers

    // Choose a free edge of the entire desktop, including monitors left of or above the main display.
    static func adjacentOrigin(to displays: [CGRect], width: CGFloat, onLeft: Bool) -> CGPoint {
        if onLeft, let leftmost = displays.min(by: { $0.minX < $1.minX }) {
            return CGPoint(x: leftmost.minX - width, y: leftmost.minY)
        }
        if let rightmost = displays.max(by: { $0.maxX < $1.maxX }) {
            return CGPoint(x: rightmost.maxX, y: rightmost.minY)
        }
        return .zero
    }

    private static func activeDisplayBounds() throws -> [CGDirectDisplayID: CGRect] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success else {
            throw DaemonError.virtualDisplayFailed("Could not enumerate active displays")
        }
        if count == 0 { return [:] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else {
            throw DaemonError.virtualDisplayFailed("Could not read active display arrangement")
        }
        var bounds: [CGDirectDisplayID: CGRect] = [:]
        for id in ids.prefix(Int(count)) where CGDisplayMirrorsDisplay(id) == kCGNullDirectDisplay {
            bounds[id] = CGDisplayBounds(id)
        }
        return bounds
    }

    private static func setOrigin(_ origin: CGPoint, for displayID: CGDirectDisplayID, in config: CGDisplayConfigRef) -> Bool {
        guard let x = Int32(exactly: origin.x.rounded()), let y = Int32(exactly: origin.y.rounded()) else {
            return false
        }
        return CGConfigureDisplayOrigin(config, displayID, x, y) == .success
    }

    private func configureExtendedDesktop(
        virtualID: CGDirectDisplayID,
        previousBounds: [CGDirectDisplayID: CGRect],
        virtualOrigin: CGPoint,
        makeMain: Bool
    ) throws {
        var configRef: CGDisplayConfigRef?
        let beginStatus = CGBeginDisplayConfiguration(&configRef)
        guard beginStatus == .success, let config = configRef else {
            throw DaemonError.virtualDisplayFailed(
                "CGBeginDisplayConfiguration failed with code \(beginStatus.rawValue)"
            )
        }

        // Explicitly disable hardware mirroring to preserve dual-plane isolation.
        let unmirrorStatus = CGConfigureDisplayMirrorOfDisplay(config, virtualID, kCGNullDirectDisplay)
        guard unmirrorStatus == .success else {
            _ = CGCancelDisplayConfiguration(config)
            throw DaemonError.virtualDisplayFailed(
                "CGConfigureDisplayMirrorOfDisplay failed with code \(unmirrorStatus.rawValue)"
            )
        }

        let targetOrigin = makeMain ? CGPoint.zero : virtualOrigin
        guard Self.setOrigin(targetOrigin, for: virtualID, in: config) else {
            _ = CGCancelDisplayConfiguration(config)
            throw DaemonError.virtualDisplayFailed("Failed to position the virtual display")
        }
        if makeMain {
            for (displayID, bounds) in previousBounds where CGDisplayIsActive(displayID) != 0 {
                let origin = CGPoint(x: bounds.minX - virtualOrigin.x, y: bounds.minY - virtualOrigin.y)
                guard Self.setOrigin(origin, for: displayID, in: config) else {
                    _ = CGCancelDisplayConfiguration(config)
                    throw DaemonError.virtualDisplayFailed("Failed to reposition display \(displayID)")
                }
            }
        }

        let completeStatus = CGCompleteDisplayConfiguration(config, .forAppOnly)
        guard completeStatus == .success else {
            throw DaemonError.virtualDisplayFailed(
                "CGCompleteDisplayConfiguration(.forAppOnly) failed with code \(completeStatus.rawValue)"
            )
        }
    }

    // WindowServer publishes a new display and applies its arrangement asynchronously.
    // Keep the provisional handle revocable during both waits.
    private func waitForDisplay(
        _ handle: MRGVirtualDisplayHandle,
        displayID: CGDirectDisplayID,
        arrangedAsMain: Bool?
    ) async throws -> CGRect {
        let deadline = ContinuousClock.now + .seconds(2)
        repeat {
            guard activeHandle === handle, handle.displayID == displayID else {
                throw DaemonError.virtualDisplayFailed("Virtual display was released during configuration")
            }
            let bounds = CGDisplayBounds(displayID)
            if CGDisplayIsOnline(displayID) != 0, !bounds.isEmpty {
                if let arrangedAsMain {
                    if CGDisplayIsActive(displayID) != 0, CGDisplayIsInMirrorSet(displayID) == 0,
                       !arrangedAsMain || CGMainDisplayID() == displayID {
                        return bounds
                    }
                } else {
                    return bounds
                }
            }
            try await Task.sleep(for: .milliseconds(25))
        } while ContinuousClock.now < deadline

        throw DaemonError.virtualDisplayFailed(
            arrangedAsMain == nil
                ? "WindowServer did not bring the virtual display online"
                : "WindowServer did not activate the requested extended display arrangement"
        )
    }

    // MARK: - Private ScreenCaptureKit Helpers

    private func findShareableDisplay(
        displayID: CGDirectDisplayID,
        attempts: Int,
        retryDelayNanoseconds: UInt64
    ) async throws -> SCDisplay {
        var lastError: Error?

        for attempt in 0..<max(1, attempts) {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(
                    false,
                    onScreenWindowsOnly: true
                )
                if let display = content.displays.first(where: { $0.displayID == displayID }) {
                    return display
                }
            } catch {
                lastError = error
                if !CGPreflightScreenCaptureAccess() {
                    throw DaemonError.permissionDenied(
                        "Screen Recording permission is required: \(error.localizedDescription)"
                    )
                }
            }

            if attempt + 1 < attempts {
                try await Task.sleep(nanoseconds: retryDelayNanoseconds)
            }
        }

        if let lastError {
            throw DaemonError.screenshotFailed(
                "Failed to query SCShareableContent: \(lastError.localizedDescription)"
            )
        }

        throw DaemonError.screenshotFailed(
            "Virtual display \(displayID) not found in SCShareableContent"
        )
    }

    // MARK: - Private Accessibility Window Move Helpers

    private func findMatchingApplicationPIDs(for target: String) async -> [pid_t] {
        await MainActor.run {
            NSWorkspace.shared.runningApplications.compactMap { app -> pid_t? in
                guard !app.isTerminated else { return nil }
                if let bundleID = app.bundleIdentifier,
                   bundleID.compare(target, options: .caseInsensitive) == .orderedSame {
                    return app.processIdentifier
                }
                if let localizedName = app.localizedName,
                   localizedName.compare(target, options: .caseInsensitive) == .orderedSame {
                    return app.processIdentifier
                }
                if let executableName = app.executableURL?.lastPathComponent,
                   executableName.compare(target, options: .caseInsensitive) == .orderedSame {
                    return app.processIdentifier
                }
                return nil
            }
        }
    }

    private func moveApplicationWindows(pid: pid_t, onto targetRect: CGRect) throws -> Int {
        try autoreleasepool {
            let appElement = AXUIElementCreateApplication(pid)
            var windowsValue: CFTypeRef?
            let copyError = AXUIElementCopyAttributeValue(
                appElement,
                kAXWindowsAttribute as CFString,
                &windowsValue
            )

            switch copyError {
            case .success:
                break
            case .apiDisabled:
                throw DaemonError.permissionDenied(
                    "Accessibility API is disabled; grant Accessibility permission to GMS"
                )
            case .noValue, .attributeUnsupported, .cannotComplete:
                return 0
            default:
                return 0
            }

            guard let windows = windowsValue as? [AXUIElement], !windows.isEmpty else {
                return 0
            }

            var moved = 0
            for (index, window) in windows.enumerated() {
                try Task.checkCancellation()
                let didMove = autoreleasepool { () -> Bool in
                    var positionSettable: DarwinBoolean = false
                    let settableError = AXUIElementIsAttributeSettable(
                        window,
                        kAXPositionAttribute as CFString,
                        &positionSettable
                    )
                    if settableError != .success || !positionSettable.boolValue {
                        return false
                    }

                    let currentSize = readWindowSize(window)
                    var clampedSize = currentSize
                    var needsResize = false

                    if let size = currentSize {
                        let newWidth = min(size.width, targetRect.size.width)
                        let newHeight = min(size.height, targetRect.size.height)
                        if newWidth < size.width || newHeight < size.height {
                            clampedSize = CGSize(width: max(newWidth, 1), height: max(newHeight, 1))
                            needsResize = true
                        }
                    }

                    let finalSize = clampedSize ?? CGSize(width: 0, height: 0)
                    let cascadeOffset = CGFloat((index % 8) * 24)
                    let maxOriginX = max(targetRect.origin.x, targetRect.maxX - finalSize.width)
                    let maxOriginY = max(targetRect.origin.y, targetRect.maxY - finalSize.height)
                    let targetOrigin = CGPoint(
                        x: min(targetRect.origin.x + cascadeOffset, maxOriginX),
                        y: min(targetRect.origin.y + cascadeOffset, maxOriginY)
                    )

                    // Move -> Clamp Size -> Re-apply Position to handle cross-DPI bounds clamping reliably.
                    let initialMoveOK = writeWindowPosition(targetOrigin, to: window)
                    if needsResize, let resized = clampedSize {
                        _ = writeWindowSize(resized, to: window)
                        return writeWindowPosition(targetOrigin, to: window) || initialMoveOK
                    }

                    return initialMoveOK
                }

                if didMove {
                    moved += 1
                }
            }

            return moved
        }
    }

    private func readWindowSize(_ window: AXUIElement) -> CGSize? {
        var sizeValue: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(
            window,
            kAXSizeAttribute as CFString,
            &sizeValue
        )
        guard status == .success, let rawValue = sizeValue else {
            return nil
        }
        guard CFGetTypeID(rawValue) == AXValueGetTypeID() else {
            return nil
        }
        let axValue = unsafeDowncast(rawValue, to: AXValue.self)
        guard AXValueGetType(axValue) == .cgSize else {
            return nil
        }
        var size = CGSize.zero
        guard AXValueGetValue(axValue, .cgSize, &size) else {
            return nil
        }
        return size
    }

    private func writeWindowPosition(_ origin: CGPoint, to window: AXUIElement) -> Bool {
        var mutableOrigin = origin
        guard let axPosition = AXValueCreate(.cgPoint, &mutableOrigin) else {
            return false
        }
        return AXUIElementSetAttributeValue(
            window,
            kAXPositionAttribute as CFString,
            axPosition
        ) == .success
    }

    private func writeWindowSize(_ size: CGSize, to window: AXUIElement) -> Bool {
        var mutableSize = size
        guard let axSize = AXValueCreate(.cgSize, &mutableSize) else {
            return false
        }
        return AXUIElementSetAttributeValue(
            window,
            kAXSizeAttribute as CFString,
            axSize
        ) == .success
    }
}
