// Tests/GMSTests/BridgeAndCLITests.swift
import CPrivateBridge
import Darwin
import Foundation
import GMSDaemonCore
import GMSManagement
import SharedProtocol
import XCTest

final class BridgeAndCLITests: XCTestCase {
    // MARK: - CPrivateBridge Non-Destructive Smoke & Swift 6 Sendable Checks

    func testCPrivateBridgeDefaultsSendableAndSessionChecks() {
        let config = MRGVirtualDisplayConfig()
        XCTAssertEqual(config.name, "GMS Virtual Display")
        XCTAssertEqual(config.widthPoints, 1920)
        XCTAssertEqual(config.heightPoints, 1080)
        XCTAssertEqual(config.refreshRate, 60.0)
        XCTAssertTrue(config.hiDPI)

        // Compile-time Swift 6 strict-concurrency Sendable check
        func requireSendable<T: Sendable>(_: T.Type) {}
        requireSendable(MRGVirtualDisplayHandle.self)
        requireSendable(DefaultSessionStateProvider.self)

        // Non-destructive read-only session state queries (NEVER calls MRGLockScreenImmediate)
        let onConsole = MRGIsSessionOnConsole()
        let locked = MRGIsScreenLocked()
        let provider = DefaultSessionStateProvider()
        XCTAssertEqual(provider.isSessionOnConsole(), onConsole)
        XCTAssertEqual(provider.isScreenLocked(), locked)
    }

    func testCPrivateBridgeMRGGetSessionStateConsistency() {
        var combinedOnConsole: ObjCBool = false
        var combinedScreenLocked: ObjCBool = false
        MRGGetSessionState(&combinedOnConsole, &combinedScreenLocked)

        var onlyOnConsole: ObjCBool = false
        MRGGetSessionState(&onlyOnConsole, nil)

        var onlyScreenLocked: ObjCBool = false
        MRGGetSessionState(nil, &onlyScreenLocked)

        // Both pointers nil must be safely tolerated without crashing.
        MRGGetSessionState(nil, nil)

        let provider = DefaultSessionStateProvider()
        let combinedState = provider.sessionState()

        XCTAssertEqual(combinedState.onConsole, combinedOnConsole.boolValue)
        XCTAssertEqual(combinedState.screenLocked, combinedScreenLocked.boolValue)
        XCTAssertEqual(onlyOnConsole.boolValue, combinedOnConsole.boolValue)
        XCTAssertEqual(onlyScreenLocked.boolValue, combinedScreenLocked.boolValue)
        XCTAssertEqual(provider.isSessionOnConsole(), combinedState.onConsole)
        XCTAssertEqual(provider.isScreenLocked(), combinedState.screenLocked)
    }

    // MARK: - Management Isolated Temp-Home Tests (Skill + LaunchAgent Plist)

    func testSkillInstallAndLaunchAgentPlistInIsolatedHome() throws {
        let tempHome = FileManager.default.temporaryDirectory
            .appendingPathComponent("mrg-pm-test-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: tempHome, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: tempHome)
        }

        let skill = SkillStore(home: tempHome, source: locateRepoRoot().appendingPathComponent("SkillBundle/remote-mac-gui"))
        XCTAssertEqual(skill.info(.gemini).state, .absent)
        try skill.install(.gemini)
        XCTAssertEqual(skill.info(.gemini).state, .installed)
        let skillMDURL = skill.location(.gemini).appendingPathComponent("SKILL.md")
        let wrapperURL = skill.location(.gemini).appendingPathComponent("scripts/with-mac-gui.sh")
        XCTAssertTrue(FileManager.default.fileExists(atPath: skillMDURL.path))
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: wrapperURL.path))

        let skillMDContent = try String(contentsOf: skillMDURL, encoding: .utf8)
        XCTAssertTrue(skillMDContent.contains("name: remote-mac-gui"))
        XCTAssertTrue(skillMDContent.contains("REVOKED_BY_LOCAL_USER"))
        XCTAssertTrue(skillMDContent.contains("ERR_NOT_ON_CONSOLE"))
        XCTAssertTrue(skillMDContent.contains("with-mac-gui.sh"))
        XCTAssertTrue(skillMDContent.contains("/Applications/gms.app/Contents/MacOS/gms-cli"))

        let wrapperContent = try String(contentsOf: wrapperURL, encoding: .utf8)
        let bundledSkill = locateRepoRoot().appendingPathComponent("SkillBundle/remote-mac-gui")
        XCTAssertEqual(skillMDContent, try String(contentsOf: bundledSkill.appendingPathComponent("SKILL.md"), encoding: .utf8))
        XCTAssertEqual(wrapperContent, try String(contentsOf: bundledSkill.appendingPathComponent("scripts/with-mac-gui.sh"), encoding: .utf8))

        let syntaxCheck = try runProcess(executable: "/bin/bash", arguments: ["-n", wrapperURL.path])
        XCTAssertEqual(syntaxCheck.status, 0, "with-mac-gui.sh failed bash -n: \(syntaxCheck.stderr)")

        // 2. Install LaunchAgent plist into isolated temp home (mocked launchctl, never touches real launchd)
        let fakeBinary = tempHome.appendingPathComponent("GMSDaemon")
        try FileManager.default.createSymbolicLink(atPath: fakeBinary.path, withDestinationPath: "/usr/bin/true")
        let appExe = fakeBinary.path
        var calls: [[String]] = []
        let manager = ServiceManager(home: tempHome, daemon: fakeBinary,
                                     resources: locateRepoRoot().appendingPathComponent("Resources")) { args in
            calls.append(args)
            return args.first == "print" ? 113 : 0
        }
        XCTAssertNil(manager.installedDaemon)
        try manager.register()
        try manager.start()
        XCTAssertEqual(manager.installedDaemon, appExe)

        let plistURL = manager.plist
        XCTAssertEqual(plistURL.lastPathComponent, "net.lesir.gms.plist")

        let plutilResult = try runProcess(executable: "/usr/bin/plutil", arguments: ["-lint", plistURL.path])
        XCTAssertEqual(plutilResult.status, 0, "plutil -lint failed: \(plutilResult.stdout) \(plutilResult.stderr)")

        let plistData = try Data(contentsOf: plistURL)
        let plistDict = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any]
        )
        XCTAssertEqual(plistDict["Label"] as? String, "net.lesir.gms")
        XCTAssertEqual(plistDict["LimitLoadToSessionType"] as? String, "Aqua")
        XCTAssertEqual(plistDict["KeepAlive"] as? Bool, true)
        XCTAssertEqual(plistDict["RunAtLoad"] as? Bool, true)
        XCTAssertEqual(plistDict["ProgramArguments"] as? [String], [appExe])

        let plistXML = try XCTUnwrap(String(data: plistData, encoding: .utf8))
        XCTAssertTrue(plistXML.contains("net.lesir.gms"))

        let uid = Darwin.getuid()
        XCTAssertEqual(calls.count, 2)
        XCTAssertEqual(calls[0], ["print", "gui/\(uid)/net.lesir.gms"])
        XCTAssertEqual(calls[1], ["bootstrap", "gui/\(uid)", plistURL.path])
    }

    // MARK: - Real `gms-cli` CLI & `with-mac-gui.sh` Integration Against Mocked UnixSocketServer

    func testMacGUICLIAndWithMacGUIShIntegration() async throws {
        let macGUIBinary = try locateMacGUIBinary()
        let repoRoot = locateRepoRoot()
        let wrapperScript = repoRoot
            .appendingPathComponent("SkillBundle/remote-mac-gui/scripts/with-mac-gui.sh")
            .path
        XCTAssertTrue(
            FileManager.default.isExecutableFile(atPath: wrapperScript),
            "with-mac-gui.sh must be executable at \(wrapperScript)"
        )

        let tempDir = "/tmp/mrg-cli-\(UUID().uuidString.prefix(8))"
        let socketPath = "\(tempDir)/daemon.sock"
        try FileManager.default.createDirectory(atPath: tempDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(atPath: tempDir)
        }

        let cliBinDir = macGUIBinary.deletingLastPathComponent().path
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "\(cliBinDir):/usr/bin:/bin"
        env[IPCConstants.socketEnvironmentVariable] = socketPath

        let clock = TestClock()
        let session = MockSessionStateProvider(onConsole: true, screenLocked: true)
        let displayHost = MockVirtualDisplayHost(initialDisplayID: 99)
        let locker = MockSystemLocker(sessionState: session)
        let stateMachine = LeaseStateMachine(
            sessionState: session,
            unlockController: MockUnlockController(sessionState: session),
            virtualDisplayHost: displayHost,
            privacyCurtain: MockPrivacyCurtain(),
            caffeinateManager: MockCaffeinateManager(),
            processWatcher: MockProcessWatcher(),
            systemLocker: locker,
            daemonPID: 7777,
            ttlCheckInterval: 5.0,
            now: { clock.now() }
        )

        let server = UnixSocketServer(socketPath: socketPath, handler: stateMachine)
        try server.start()
        defer { server.stop() }

        // 1. `--help`
        let helpRes = try runProcess(executable: macGUIBinary.path, arguments: ["--help"])
        XCTAssertEqual(helpRes.status, 0)
        XCTAssertTrue(helpRes.stdout.contains("gms-cli"))

        // 2. Direct CLI lifecycle: status -> acquire -> heartbeat -> move-window -> screenshot -> release
        let statusRes = try runProcess(executable: macGUIBinary.path, arguments: ["--socket", socketPath, "status"])
        XCTAssertEqual(statusRes.status, 0)
        XCTAssertTrue(statusRes.stdout.contains("Mac 桌面状态"))
        XCTAssertTrue(statusRes.stdout.contains("已锁屏"))
        XCTAssertTrue(statusRes.stdout.contains("GUI 窗口"))
        XCTAssertTrue(statusRes.stdout.contains("活动任务　无"))
        let idleJSON = try runProcess(executable: macGUIBinary.path, arguments: ["-format", "json", "status", "--socket", socketPath])
        XCTAssertEqual(idleJSON.status, 0)
        XCTAssertTrue(idleJSON.stdout.contains("\"activeLease\":null"))

        let acqRes = try runProcess(
            executable: macGUIBinary.path,
            arguments: ["--socket", socketPath, "acquire", "--ttl", "60", "--watch-pid", "\(ProcessInfo.processInfo.processIdentifier)",
                        "--task", "核对 Safari 页面", "--agent", "codex/review", "-format", "json"]
        )
        XCTAssertEqual(acqRes.status, 0, "acquire stderr: \(acqRes.stderr) stdout: \(acqRes.stdout)")
        let acqDecoded = try IPCJSON.decodeLine(IPCResponse.self, from: acqRes.stdout)
        guard case let .acquire(acq) = acqDecoded else {
            return XCTFail("Expected acquire payload, got \(acqRes.stdout)")
        }
        XCTAssertEqual(acq.virtualDisplayId, 99)
        XCTAssertEqual(acq.taskName, "核对 Safari 页面")
        XCTAssertEqual(acq.agentId, "Codex")

        let second = try runProcess(
            executable: macGUIBinary.path,
            arguments: ["acquire", "--format=json", "--socket", socketPath],
            environment: ["MAC_GUI_TASK": "检查日历", "ANTIGRAVITY_AGENT": "1"]
        )
        XCTAssertEqual(second.status, 0, second.stdout)
        guard case let .acquire(calendar) = try IPCJSON.decodeLine(IPCResponse.self, from: second.stdout) else {
            return XCTFail("Expected second lease")
        }
        XCTAssertNotEqual(acq.leaseId, calendar.leaseId)
        XCTAssertEqual(calendar.agentId, "agy")
        let activeStatus = try runProcess(executable: macGUIBinary.path, arguments: ["status", "--socket", socketPath])
        for text in ["已解锁", "活动任务　2 项", "核对 Safari 页面", "Codex", "检查日历", "agy"] {
            XCTAssertTrue(activeStatus.stdout.contains(text), activeStatus.stdout)
        }
        XCTAssertFalse(activeStatus.stdout.contains("codex/review"), activeStatus.stdout)
        let closeSecond = try runProcess(
            executable: macGUIBinary.path,
            arguments: ["release", "--socket", socketPath, "--lease-id", calendar.leaseId]
        )
        XCTAssertEqual(closeSecond.status, 0)
        XCTAssertTrue(closeSecond.stdout.contains("已解锁"))
        XCTAssertEqual(locker.lockScreenCallCount, 0)

        // A wrapper may enter and leave the existing desktop without ending its peer's lease.
        let wrappedStatus = try runProcess(
            executable: wrapperScript,
            arguments: ["--task", "检查提醒事项", "--agent", "claude-code", "--",
                        macGUIBinary.path, "status", "-format", "json"],
            environment: env
        )
        XCTAssertEqual(wrappedStatus.status, 0, wrappedStatus.stderr)
        guard case let .status(shared) = try IPCJSON.decodeLine(IPCResponse.self, from: wrappedStatus.stdout) else {
            return XCTFail("Expected shared status")
        }
        XCTAssertEqual(shared.activeLeases.count, 2)
        XCTAssertTrue(shared.activeLeases.contains { $0.taskName == "检查提醒事项" && $0.agentId == "Claude Code" })
        XCTAssertEqual(locker.lockScreenCallCount, 0)

        let hbRes = try runProcess(
            executable: macGUIBinary.path,
            arguments: ["--socket", socketPath, "heartbeat", "--lease-id", acq.leaseId, "--ttl", "120"]
        )
        XCTAssertEqual(hbRes.status, 0)

        let moveRes = try runProcess(
            executable: macGUIBinary.path,
            arguments: ["--socket", socketPath, "move-window", "--app", "Finder", "--lease-id", acq.leaseId, "-format=json"]
        )
        XCTAssertEqual(moveRes.status, 0)
        XCTAssertTrue(moveRes.stdout.contains("\"movedWindows\":2"))

        let shotOutPath = "\(tempDir)/shot.png"
        let shotRes = try runProcess(
            executable: macGUIBinary.path,
            arguments: ["--socket", socketPath, "screenshot", "--out", shotOutPath, "-format", "json"]
        )
        XCTAssertEqual(shotRes.status, 0)
        XCTAssertTrue(shotRes.stdout.contains("\"width\":3840"))

        let relRes = try runProcess(
            executable: macGUIBinary.path,
            arguments: ["--socket", socketPath, "release", "--lease-id", acq.leaseId, "-format", "json"]
        )
        XCTAssertEqual(relRes.status, 0)
        XCTAssertTrue(relRes.stdout.contains("\"screenLocked\":true"))
        XCTAssertEqual(locker.lockScreenCallCount, 1)

        // 3. CLI error paths (invalid TTL -> exit 2, missing socket -> exit 1)
        let badTTLRes = try runProcess(
            executable: macGUIBinary.path,
            arguments: ["--socket", socketPath, "acquire", "--ttl", "4", "-format", "json"]
        )
        XCTAssertEqual(badTTLRes.status, 2)
        XCTAssertTrue(badTTLRes.stdout.contains("ERR_INVALID_TTL"))

        let missingSockRes = try runProcess(
            executable: macGUIBinary.path,
            arguments: ["--socket", "\(tempDir)/does-not-exist.sock", "status"]
        )
        XCTAssertEqual(missingSockRes.status, 1)
        XCTAssertTrue(missingSockRes.stdout.isEmpty)
        XCTAssertTrue(missingSockRes.stderr.contains("无法连接桌面服务"))
        XCTAssertTrue(missingSockRes.stderr.contains("ERR_DAEMON_UNAVAILABLE"))

        // Missing --task must fail fast with usage error (exit 2), never auto-fabricating a PID name.
        let missingTaskRes = try runProcess(
            executable: macGUIBinary.path,
            arguments: ["acquire", "--socket", socketPath, "-format", "json"],
            environment: ["CODEX_THREAD_ID": "t-1"]
        )
        XCTAssertEqual(missingTaskRes.status, 2)
        XCTAssertEqual(try IPCJSON.decodeLine(IPCResponse.self, from: missingTaskRes.stdout).errorCode, .invalidRequest)

        let invalidName = try runProcess(executable: macGUIBinary.path, arguments: [
            "acquire", "--socket", socketPath, "-format", "json", "--task", "two\nlines"
        ])
        XCTAssertEqual(invalidName.status, 2)
        XCTAssertTrue(invalidName.stderr.isEmpty)
        XCTAssertEqual(try IPCJSON.decodeLine(IPCResponse.self, from: invalidName.stdout).errorCode, .invalidRequest)

        // `with-mac-gui.sh` also requires --task (or GMS_TASK / MAC_GUI_TASK).
        let missingWrapTask = try runProcess(
            executable: wrapperScript,
            arguments: ["/bin/echo", "should-require-task"],
            environment: env
        )
        XCTAssertEqual(missingWrapTask.status, 2)
        XCTAssertTrue(missingWrapTask.stdout.isEmpty)
        XCTAssertTrue(missingWrapTask.stderr.contains("--task"))

        // 4. `with-mac-gui.sh` wrapper integration (exit 0 case)
        let okWrapRes = try runProcess(
            executable: wrapperScript,
            arguments: ["--task", "输出验证文本", "--", "/bin/echo", "wrapped-ok"],
            environment: env
        )
        XCTAssertEqual(okWrapRes.status, 0, "with-mac-gui.sh failed: \(okWrapRes.stderr)")
        XCTAssertEqual(okWrapRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines), "wrapped-ok")
        XCTAssertEqual(locker.lockScreenCallCount, 2, "with-mac-gui.sh EXIT trap MUST release & lock")
        let lastMakeMain1 = await displayHost.lastMakeMain
        XCTAssertEqual(lastMakeMain1, true)
        let snap1 = await stateMachine.snapshot()
        XCTAssertEqual(snap1.phase, .idle)

        // 5. `with-mac-gui.sh` wrapper integration (non-zero child failure STILL releases & locks!)
        let failWrapRes = try runProcess(
            executable: wrapperScript,
            arguments: ["--task", "验证失败退出清理", "--", "/bin/sh", "-c", "exit 42"],
            environment: env
        )
        XCTAssertEqual(failWrapRes.status, 42, "with-mac-gui.sh must preserve failing child exit code")
        XCTAssertEqual(locker.lockScreenCallCount, 3, "with-mac-gui.sh EXIT trap MUST release & lock on failure")
        let snap2 = await stateMachine.snapshot()
        XCTAssertEqual(snap2.phase, .idle)

        // A lease already closed by the wrapped command must never be force-released again.
        let staleWrap = try runProcess(
            executable: wrapperScript,
            arguments: ["--task", "测试提前强制释放", "--", macGUIBinary.path, "release", "--force"],
            environment: env
        )
        XCTAssertNotEqual(staleWrap.status, 0)
        XCTAssertTrue(staleWrap.stderr.contains("ERR_NO_ACTIVE_LEASE"))
        XCTAssertEqual(locker.lockScreenCallCount, 4)

        session.onConsole = false
        let unavailable = try runProcess(
            executable: wrapperScript,
            arguments: ["--task", "验证非控制台拒绝", "--", "/bin/echo", "should-not-run"],
            environment: env
        )
        XCTAssertEqual(unavailable.status, 1)
        XCTAssertTrue(unavailable.stdout.isEmpty)
        XCTAssertTrue(unavailable.stderr.contains("ERR_NOT_ON_CONSOLE"))
    }

    func testCLIRendersDaemonDiagnosticsInChineseAndPreservesJSON() throws {
        struct ErrorFixture: IPCRequestHandling {
            let responses: [String: IPCResponse]
            func handle(_ request: IPCRequest) async -> IPCResponse {
                responses[request.app ?? ""] ?? .error(.internalError, message: "Unknown fixture")
            }
        }

        let fixtures: [(IPCErrorCode, String, String)] = [
            (.invalidRequest, "Too many active desktop tasks", "活动任务已达上限"),
            (.invalidRequest, "Missing required parameter: leaseId", "--lease-id"),
            (.internalError, "Screen lock is unconfirmed; cleanup will retry before removing the privacy curtain", "隐私遮罩仍在保护屏幕"),
            (.windowMoveFailed, "No movable windows found for 'Safari'", "没有可移动窗口　'Safari'"),
            (.permissionDenied, "Screen Recording permission is required: test", "允许 GMS 录制屏幕")
        ]
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("mrg-err-\(UUID().uuidString.prefix(8))")
        let socket = temp.appendingPathComponent("sock").path
        defer { try? FileManager.default.removeItem(at: temp) }
        let fixture = ErrorFixture(responses: Dictionary(uniqueKeysWithValues: fixtures.enumerated().map {
            (String($0.offset), IPCResponse.error($0.element.0, message: $0.element.1))
        }))
        let server = UnixSocketServer(socketPath: socket, handler: fixture)
        try server.start()
        defer { server.stop() }
        let cli = try locateMacGUIBinary().path
        for (index, expected) in fixtures.enumerated() {
            let args = ["--socket", socket, "move-window", "--app", String(index)]
            let human = try runProcess(executable: cli, arguments: args)
            XCTAssertEqual(human.status, 1)
            XCTAssertTrue(human.stdout.isEmpty)
            XCTAssertTrue(human.stderr.contains(expected.2), human.stderr)
            XCTAssertFalse(human.stderr.contains(expected.1))
            let json = try runProcess(executable: cli, arguments: args + ["-format", "json"])
            XCTAssertEqual(json.status, 1)
            XCTAssertTrue(json.stderr.isEmpty)
            XCTAssertEqual(try IPCJSON.decodeLine(IPCResponse.self, from: json.stdout),
                           .error(expected.0, message: expected.1))
        }
    }

    func testManagementCommandsNonInteractiveJSON() throws {
        let cli = try locateMacGUIBinary().path
        let missing = "/tmp/gms-\(UUID().uuidString).sock"
        for (args, code): ([String], Int32) in [
            (["--version"], 0), (["doctor", "--socket", missing], 1),
            (["setup", "--socket", missing], 1), (["skill", "list"], 0),
            (["password"], 2), (["password", "DO-NOT-ECHO"], 2),
            (["skill", "install"], 2), (["service", "stop", "--socket", missing], 2)
        ] {
            let result = try runProcess(executable: cli, arguments: ["-format", "json"] + args)
            XCTAssertEqual(result.status, code, "failed \(args) \(result.stdout)")
            XCTAssertEqual(result.stderr, "")
            XCTAssertFalse(result.stdout.contains("DO-NOT-ECHO"))
            XCTAssertFalse(result.stdout.contains("\u{1B}"))
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any])
            if args.first == "doctor" { XCTAssertEqual(payload["serviceOnline"] as? Bool, false) }
            if code != 0 { XCTAssertEqual(payload["ok"] as? Bool, false) }
        }
        let password = try runProcess(executable: cli, arguments: ["password"])
        XCTAssertEqual(password.status, 2)
        XCTAssertTrue(password.stderr.contains("交互式终端"))
    }

    // MARK: - Helpers

    private func locateMacGUIBinary() throws -> URL {
        let productsDir = Bundle(for: type(of: self)).bundleURL.deletingLastPathComponent()
        let directCandidate = productsDir.appendingPathComponent("gms-cli")
        if FileManager.default.isExecutableFile(atPath: directCandidate.path) {
            return directCandidate
        }

        let parentCandidate = productsDir.deletingLastPathComponent().appendingPathComponent("gms-cli")
        if FileManager.default.isExecutableFile(atPath: parentCandidate.path) {
            return parentCandidate
        }

        throw ManagementError("gms-cli binary not found next to test bundle at \(directCandidate.path)")
    }

    private func locateRepoRoot() -> URL {
        // Tests/GMSTests/BridgeAndCLITests.swift -> repo root is 3 levels up
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func runProcess(
        executable: String,
        arguments: [String],
        environment: [String: String]? = nil
    ) throws -> (status: Int32, stdout: String, stderr: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        if let environment {
            proc.environment = environment
        }
        proc.standardInput = FileHandle.nullDevice

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        try proc.run()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()

        return (
            status: proc.terminationStatus,
            stdout: String(data: outData, encoding: .utf8) ?? "",
            stderr: String(data: errData, encoding: .utf8) ?? ""
        )
    }
}
