import AppKit
import Darwin
import Foundation
import GMSConsole
import GMSDaemonCore
import SharedProtocol

@main
struct GMSDaemonEntry {
    static let openControlCenterNotification = Notification.Name("net.lesir.gms.openControlCenter")
    static let activateUINotification = Notification.Name("net.lesir.gms.activateUI")
    static let closeUIForLeaseNotification = Notification.Name("net.lesir.gms.closeUIForLease")
    static let curtainCopyUpdatedNotification = Notification.Name("net.lesir.gms.curtainCopyUpdated")

    @MainActor static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        // The foreground helper has the same signing identity and Keychain access
        // as the service. It never enters AppKit or handles a socket request.
        if args == ["--configure-password"] {
            let store = CredentialStore()
            Darwin.exit(PasswordPrompt.run { try store.saveVerifiedPassword($0) })
        }
        if args == ["--version"] || args == ["-v"] {
            print("GMS \(IPCConstants.version) (\(IPCConstants.bundleIdentifier))")
            return
        }
        if args == ["--help"] || args == ["-h"] {
            print("GMS 桌面服务 · 双击 gms.app 打开控制中心（关闭窗口即退出界面），或运行 gms-cli setup 管理配置。")
            return
        }

        var socketPath = IPCConstants.defaultSocketPath()
        var customSocket = false
        var forceUI = false
        var forceDaemon = false
        var index = 0
        while index < args.count {
            let arg = args[index]
            if arg == "--ui" || arg == "--open-ui" {
                forceUI = true
                index += 1
            } else if arg == "--daemon" {
                forceDaemon = true
                index += 1
            } else if arg == "--socket", index + 1 < args.count, !args[index + 1].isEmpty {
                socketPath = args[index + 1]
                customSocket = true
                index += 2
            } else if arg.hasPrefix("--socket="), arg.count > 9 {
                socketPath = String(arg.dropFirst(9))
                customSocket = true
                index += 1
            } else if arg.hasPrefix("-psn_") {
                // macOS LaunchServices legacy process serial number argument when launched via Finder.
                index += 1
            } else {
                fputs("用法  GMSDaemon [--daemon | --ui] [--socket <路径>]\n", stderr)
                Darwin.exit(2)
            }
        }

        let isLaunchAgent = ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == IPCConstants.launchAgentLabel
        let runAsDaemon = isLaunchAgent || forceDaemon || (customSocket && !forceUI)

        if runAsDaemon {
            runHeadlessDaemon(socketPath: socketPath, isLaunchAgent: isLaunchAgent, customSocket: customSocket)
        } else {
            runControlCenterGUI(socketPath: socketPath)
        }
    }

    @MainActor
    private static func runHeadlessDaemon(socketPath: String, isLaunchAgent: Bool, customSocket: Bool) {
        do {
            guard let lock = try ProcessFileLock.acquire(
                at: URL(fileURLWithPath: socketPath).appendingPathExtension("lock").path,
                wait: isLaunchAgent
            ) else {
                return
            }
            withExtendedLifetime(lock) {
                let app = NSApplication.shared
                app.setActivationPolicy(.accessory)
                let delegate = HeadlessDaemonDelegate(socketPath: socketPath, customSocket: customSocket)
                app.delegate = delegate
                withExtendedLifetime(delegate) { app.run() }
            }
        } catch {
            fputs("无法取得桌面服务锁：\(error.localizedDescription)\n", stderr)
            Darwin.exit(1)
        }
    }

    @MainActor
    private static func runControlCenterGUI(socketPath: String) {
        let uiLockPath = Self.uiLockPath(for: socketPath)
        do {
            guard let lock = try ProcessFileLock.acquire(at: uiLockPath, wait: false) else {
                // An ephemeral Control Center window is already open; bring it to front and exit.
                DistributedNotificationCenter.default().postNotificationName(
                    activateUINotification,
                    object: socketPath,
                    userInfo: nil,
                    deliverImmediately: true
                )
                return
            }
            withExtendedLifetime(lock) {
                let app = NSApplication.shared
                app.setActivationPolicy(.regular)
                let delegate = ControlCenterAppDelegate(socketPath: socketPath)
                app.delegate = delegate
                withExtendedLifetime(delegate) { app.run() }
            }
        } catch {
            fputs("无法打开 GMS 控制中心：\(error.localizedDescription)\n", stderr)
            Darwin.exit(1)
        }
    }

    static func uiLockPath(for socketPath: String) -> String {
        URL(fileURLWithPath: socketPath)
            .deletingLastPathComponent()
            .appendingPathComponent("ui.lock")
            .path
    }
}

private final class ProcessFileLock {
    private let descriptor: Int32

    private init(descriptor: Int32) {
        self.descriptor = descriptor
    }

    deinit {
        Darwin.close(descriptor)
    }

    static func acquire(at path: String, wait: Bool) throws -> ProcessFileLock? {
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        let flags = O_CREAT | O_CLOEXEC | O_NOFOLLOW | O_WRONLY | O_EXLOCK | (wait ? 0 : O_NONBLOCK)
        let descriptor = Darwin.open(path, flags, mode_t(0o600))
        if descriptor >= 0 {
            return ProcessFileLock(descriptor: descriptor)
        }

        let error = POSIXErrorCode(rawValue: errno) ?? .EIO
        if !wait && error == .EWOULDBLOCK {
            return nil
        }
        throw POSIXError(error)
    }

    static func isLocked(at path: String) -> Bool {
        let flags = O_CLOEXEC | O_NOFOLLOW | O_WRONLY | O_EXLOCK | O_NONBLOCK
        let descriptor = Darwin.open(path, flags)
        if descriptor >= 0 {
            Darwin.close(descriptor)
            return false
        }
        return errno == EWOULDBLOCK
    }
}

// MARK: - Headless Background Daemon Delegate (No Menu Bar, No Control Center UI)

@MainActor
private final class HeadlessDaemonDelegate: NSObject, NSApplicationDelegate {
    private let socketPath: String
    private let customSocket: Bool
    private let leases: LeaseStateMachine
    private let curtain: PrivacyCurtain
    private let server: UnixSocketServer
    private var reopenObserver: NSObjectProtocol?
    private var copyUpdatedObserver: NSObjectProtocol?

    init(socketPath: String, customSocket: Bool) {
        self.socketPath = socketPath
        self.customSocket = customSocket

        let session = DefaultSessionStateProvider()
        let store = CredentialStore()
        let copyStore = PrivacyCurtainCopyStore()
        let curtain = PrivacyCurtain(credentialStore: store, copyStore: copyStore)
        let leases = LeaseStateMachine(
            sessionState: session,
            unlockController: UnlockEngine(sessionState: session, credentialStore: store),
            virtualDisplayHost: VirtualDisplayHost(),
            privacyCurtain: curtain,
            caffeinateManager: SystemCaffeinateManager(),
            processWatcher: KqueueProcessWatcher(),
            systemLocker: SystemLocker(sessionState: session),
            permissions: PermissionManager(store: store)
        )
        self.curtain = curtain
        self.leases = leases
        self.server = UnixSocketServer(socketPath: socketPath, handler: leases)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        reopenObserver = DistributedNotificationCenter.default().addObserver(
            forName: GMSDaemonEntry.openControlCenterNotification,
            object: socketPath,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.launchOrActivateControlCenter()
            }
        }

        copyUpdatedObserver = DistributedNotificationCenter.default().addObserver(
            forName: GMSDaemonEntry.curtainCopyUpdatedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.curtain.reloadCopy()
            }
        }

        let socketPathCopy = socketPath
        let onSnapshot: @Sendable (DaemonStateSnapshot) -> Void = { snapshot in
            if snapshot.phase == .unlocking || snapshot.phase == .active {
                DistributedNotificationCenter.default().postNotificationName(
                    GMSDaemonEntry.closeUIForLeaseNotification,
                    object: socketPathCopy,
                    userInfo: nil,
                    deliverImmediately: true
                )
            }
        }

        Task {
            await leases.setOnSnapshotChange(onSnapshot)
            await leases.installSystemLifecycleHooks()
            do {
                try server.start()
            } catch {
                fputs("无法启动桌面服务：\(error.localizedDescription)\n", stderr)
                Darwin.exit(1)
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        launchOrActivateControlCenter()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let reopenObserver {
            DistributedNotificationCenter.default().removeObserver(reopenObserver)
            self.reopenObserver = nil
        }
        if let copyUpdatedObserver {
            DistributedNotificationCenter.default().removeObserver(copyUpdatedObserver)
            self.copyUpdatedObserver = nil
        }
        server.stop()
        leases.emergencyLockOnSignalSync()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Spawns a separate, LaunchServices-owned ephemeral GUI process (outside the LaunchAgent job
    /// so restarting/stopping the daemon never kills the Control Center window), or activates an
    /// already open Control Center window.
    private func launchOrActivateControlCenter() {
        let uiLockPath = GMSDaemonEntry.uiLockPath(for: socketPath)
        if ProcessFileLock.isLocked(at: uiLockPath) {
            DistributedNotificationCenter.default().postNotificationName(
                GMSDaemonEntry.activateUINotification,
                object: socketPath,
                userInfo: nil,
                deliverImmediately: true
            )
            return
        }

        var uiArgs = ["--ui"]
        if customSocket {
            uiArgs.append(contentsOf: ["--socket", socketPath])
        }

        if Bundle.main.bundleURL.pathExtension == "app" {
            let config = NSWorkspace.OpenConfiguration()
            config.createsNewApplicationInstance = true
            config.activates = true
            config.arguments = uiArgs
            NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { _, _ in }
            return
        }

        let proc = Process()
        proc.executableURL = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
        proc.arguments = uiArgs
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
    }
}

// MARK: - Ephemeral Control Center GUI Delegate (Exits When Window Closes)

@MainActor
private final class ControlCenterAppDelegate: NSObject, NSApplicationDelegate {
    private let socketPath: String
    private let model: ControlCenterModel
    private let windowController: ControlCenterWindowController
    private var activateObserver: NSObjectProtocol?
    private var leaseCloseObserver: NSObjectProtocol?

    init(socketPath: String) {
        self.socketPath = socketPath
        let copyStore = PrivacyCurtainCopyStore()
        let model = ControlCenterModel(
            socketPath: socketPath,
            credentialStore: CredentialStore(),
            curtainCopyStore: copyStore,
            onCurtainCopyUpdated: {
                DistributedNotificationCenter.default().postNotificationName(
                    GMSDaemonEntry.curtainCopyUpdatedNotification,
                    object: nil,
                    userInfo: nil,
                    deliverImmediately: true
                )
            }
        )
        self.model = model
        self.windowController = ControlCenterWindowController(model: model)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        activateObserver = DistributedNotificationCenter.default().addObserver(
            forName: GMSDaemonEntry.activateUINotification,
            object: socketPath,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.windowController.openControlCenter()
            }
        }

        leaseCloseObserver = DistributedNotificationCenter.default().addObserver(
            forName: GMSDaemonEntry.closeUIForLeaseNotification,
            object: socketPath,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.windowController.closeForRemoteLeaseAndExit()
            }
        }

        windowController.openControlCenter()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        windowController.openControlCenter()
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        windowController.confirmTerminateIfNeeded() ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let activateObserver {
            DistributedNotificationCenter.default().removeObserver(activateObserver)
            self.activateObserver = nil
        }
        if let leaseCloseObserver {
            DistributedNotificationCenter.default().removeObserver(leaseCloseObserver)
            self.leaseCloseObserver = nil
        }
        model.stopLiveUpdates()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
