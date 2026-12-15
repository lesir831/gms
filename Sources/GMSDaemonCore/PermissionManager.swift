import AppKit
import ApplicationServices
import CoreGraphics
import SharedProtocol

/// Only the desktop process can report its own privacy grants. Neither a terminal
/// nor an SSH client can check them on behalf of the application.
public protocol SetupChecking: Sendable {
    func check() -> SetupStatus
    @MainActor func request(_ command: IPCCommand)
}

public struct PermissionManager: SetupChecking {
    private let store: any CredentialStoring

    public init(store: any CredentialStoring) {
        self.store = store
    }

    public func check() -> SetupStatus {
        SetupStatus(accessibilityGranted: AXIsProcessTrusted(),
                    screenRecordingGranted: CGPreflightScreenCaptureAccess(),
                    credentialStored: store.hasStoredPassword())
    }

    @MainActor public func request(_ command: IPCCommand) {
        let pane: String
        switch command {
        case .requestAccessibility:
            guard !AXIsProcessTrusted() else { return }
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            pane = "Privacy_Accessibility"
        case .requestScreenRecording:
            guard !CGPreflightScreenCaptureAccess() else { return }
            _ = CGRequestScreenCaptureAccess()
            pane = "Privacy_ScreenCapture"
        default:
            return
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + pane) {
            NSWorkspace.shared.open(url)
        }
    }
}
