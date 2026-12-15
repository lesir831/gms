import Darwin
import Foundation
@testable import GMSConsole
import GMSManagement
import GMSDaemonCore
import SharedProtocol
import XCTest

final class ManagementTests: XCTestCase {
    private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    private var home: URL!
    private var skills: SkillStore!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        skills = SkillStore(home: home, source: root.appendingPathComponent("SkillBundle/remote-mac-gui"))
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: home)
    }

    func testOptionalSkillTargetsAreIndependentAndIdempotent() throws {
        for target in SkillTarget.allCases {
            XCTAssertEqual(skills.info(target).state, .absent)
            XCTAssertEqual(try skills.install(target).state, .installed)
            XCTAssertEqual(try skills.install(target).state, .installed)
            let wrapper = skills.location(target).appendingPathComponent("scripts/with-mac-gui.sh")
            let content = try String(contentsOf: wrapper, encoding: .utf8)
            XCTAssertTrue(content.contains("gms-cli -format json acquire"))
            XCTAssertTrue(content.contains("gms-cli -format json release"))
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: wrapper.path)
            XCTAssertEqual(skills.info(target).state, .outdated)
            XCTAssertEqual(try skills.install(target).state, .installed)
        }
        let note = skills.location(.codex).appendingPathComponent("notes.txt")
        try Data("local".utf8).write(to: note)
        try skills.uninstall(.codex)
        XCTAssertEqual(try Data(contentsOf: note), Data("local".utf8))
        XCTAssertEqual(skills.info(.gemini).state, .installed)
    }

    func testCustomSkillFilesArePreserved() throws {
        try skills.install(.codex)
        let file = skills.location(.codex).appendingPathComponent("SKILL.md")
        try Data("custom".utf8).write(to: file)
        XCTAssertEqual(skills.info(.codex).state, .modified)
        XCTAssertThrowsError(try skills.install(.codex))
        XCTAssertThrowsError(try skills.uninstall(.codex))
        XCTAssertEqual(try Data(contentsOf: file), Data("custom".utf8))
    }

    func testLinkedSkillUpgradeKeepsLinkAndUninstallOnlyDetaches() throws {
        try skills.install(.gemini)
        let file = skills.location(.gemini)
        let shared = home.appendingPathComponent("shared")
        try FileManager.default.moveItem(at: file, to: shared)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: shared)
        let newer = home.appendingPathComponent("new-release")
        try FileManager.default.copyItem(at: root.appendingPathComponent("SkillBundle/remote-mac-gui"), to: newer)
        try Data("new release".utf8).write(to: newer.appendingPathComponent("SKILL.md"))
        let update = SkillStore(home: home, source: newer)
        XCTAssertEqual(update.info(.gemini).state, .outdated)
        XCTAssertTrue(try update.install(.gemini).linked)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: file.path), shared.path)
        try update.uninstall(.gemini)
        XCTAssertEqual(update.info(.gemini).state, .absent)
        XCTAssertEqual(try String(contentsOf: shared.appendingPathComponent("SKILL.md"), encoding: .utf8), "new release")
    }

    func testServiceRefusesToStopWhenPreparationFails() throws {
        let binary = home.appendingPathComponent("GMSDaemon")
        try FileManager.default.createSymbolicLink(atPath: binary.path, withDestinationPath: "/usr/bin/true")
        var calls = [String]()
        let service = ServiceManager(home: home, daemon: binary, resources: root.appendingPathComponent("Resources")) {
            calls.append($0[0])
            return 0
        }
        try service.register()
        XCTAssertThrowsError(try service.unregister { throw ManagementError("busy") })
        XCTAssertEqual(calls, ["print"])
        XCTAssertNotNil(service.installedDaemon)
        try service.unregister {}
        XCTAssertEqual(calls, ["print", "print", "bootout"])
        XCTAssertNil(service.installedDaemon)
    }

    func testServiceSelfRestartAndSelfUnregisterOrder() throws {
        let binary = home.appendingPathComponent("GMSDaemon")
        try FileManager.default.createSymbolicLink(atPath: binary.path, withDestinationPath: "/usr/bin/true")
        var calls = [[String]]()
        var plistExistedAtBootout: Bool?
        let plistURL = home.appendingPathComponent("Library/LaunchAgents/" + IPCConstants.launchAgentPlistFileName)
        let service = ServiceManager(home: home, daemon: binary, resources: root.appendingPathComponent("Resources")) { args in
            calls.append(args)
            if args.first == "bootout" {
                plistExistedAtBootout = FileManager.default.fileExists(atPath: plistURL.path)
            }
            return 0
        }
        try service.register()
        try service.restartSelf {}
        XCTAssertEqual(calls.map(\.first), ["print", "kickstart"])
        XCTAssertEqual(calls[1].prefix(2), ["kickstart", "-k"])

        calls.removeAll()
        try service.unregisterSelf {}
        XCTAssertEqual(calls.map(\.first), ["print", "bootout"])
        XCTAssertEqual(plistExistedAtBootout, false)
        XCTAssertNil(service.installedDaemon)
    }

    private struct Probe: SetupChecking {
        let ready: Bool
        func check() -> SetupStatus {
            SetupStatus(accessibilityGranted: true, screenRecordingGranted: ready, credentialStored: ready)
        }
        @MainActor func request(_ command: IPCCommand) {}
    }

    private func machine(ready: Bool) -> LeaseStateMachine {
        let session = MockSessionStateProvider()
        return LeaseStateMachine(sessionState: session, unlockController: MockUnlockController(sessionState: session),
                                 virtualDisplayHost: MockVirtualDisplayHost(initialDisplayID: 87),
                                 privacyCurtain: MockPrivacyCurtain(), caffeinateManager: MockCaffeinateManager(),
                                 processWatcher: MockProcessWatcher(), systemLocker: MockSystemLocker(sessionState: session),
                                 permissions: Probe(ready: ready))
    }

    func testStatusWorksBeforeSetupAndAcquireNamesMissingRequirements() async throws {
        let leases = machine(ready: false)
        let status = await leases.handle(.status())
        guard case .status(let value) = status else { return XCTFail("Missing status") }
        XCTAssertEqual(value.setup?.missing, ["屏幕录制", "本机登录密码"])
        XCTAssertEqual(try IPCJSON.decodeLine(IPCResponse.self, from: IPCJSON.encodeLine(status)), status)
        for command in [IPCCommand.requestAccessibility, .requestScreenRecording] {
            let checked = await leases.handle(IPCRequest(command: command))
            XCTAssertTrue(checked.isOK)
        }
        let denied = await leases.handle(.acquire())
        XCTAssertEqual(denied.errorCode, .permissionDenied)
        XCTAssertTrue(denied.errorMessage?.contains("gms-cli setup") == true)
        let snapshot = await leases.snapshot()
        XCTAssertEqual(snapshot.phase, .idle)
    }

    func testLeaseWorksWithoutSkillAndExcludesMaintenance() async throws {
        let leases = machine(ready: true)
        let acquired = await leases.handle(.acquire())
        XCTAssertTrue(acquired.isOK)
        let busy = await leases.handle(IPCRequest(command: .prepareStop))
        XCTAssertFalse(busy.isOK)
        let released = await leases.handle(.release(force: true))
        XCTAssertTrue(released.isOK)
        let idle = await leases.handle(IPCRequest(command: .prepareStop))
        XCTAssertTrue(idle.isOK)
        let blocked = await leases.handle(.acquire())
        XCTAssertFalse(blocked.isOK)
    }

    func testTerminalWidthAndSanitization() {
        XCTAssertEqual(Console.cells("GMS 中文"), 8)
        XCTAssertEqual(Console.fit("一二三四", 5), "一二…")
        XCTAssertEqual(Console.fit("abc", 0), "")
        XCTAssertFalse(Console.fit("test\u{1B}[2J\nline", 50).contains("\u{1B}"))
    }
}
