import Darwin
import Foundation
import GMSConsole
import GMSManagement
import SharedProtocol

private struct Report: Encodable {
    var ok = true
    var message: String
    var errorCode: IPCErrorCode?
    var version = IPCConstants.version
    var socket: String?
    var serviceOnline: Bool?
    var launchAgentInstalled: Bool?
    var launchAgentLoaded: Bool?
    var setup: SetupStatus?
    var ready: Bool?
    var tasks: Int?
    var skills: [SkillInfo]?
}

final class Management {
    let client: UnixSocketClient
    let json: Bool
    let ui = Console()
    let service: ServiceManager
    let skills: SkillStore
    let binary: URL
    let resources: URL
    let home = FileManager.default.homeDirectoryForCurrentUser
    let localSocket = IPCConstants.defaultSocketPath(environment: [:])

    init(socket: String, json: Bool) {
        client = UnixSocketClient(socketPath: socket, timeoutSeconds: 5)
        self.json = json
        binary = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]))
            .resolvingSymlinksInPath().standardizedFileURL
        let bin = binary.deletingLastPathComponent()
        let contents = bin.deletingLastPathComponent()
        if contents.lastPathComponent == "Contents" {
            resources = contents.appendingPathComponent("Resources")
        } else {
            // A SwiftPM build uses the same assets as the signed application.
            resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent()
        }
        service = ServiceManager(home: home, daemon: bin.appendingPathComponent("GMSDaemon"),
                                 resources: contents.lastPathComponent == "Contents" ? resources : resources.appendingPathComponent("Resources"))
        skills = SkillStore(home: home, source: resources.appendingPathComponent("SkillBundle/" + SkillStore.identifier))
    }

    func run(_ command: String, _ args: [String]) throws -> CLIExitCode {
        switch command {
        case "doctor" where args.isEmpty, "setup" where args.isEmpty && json:
            return try doctor()
        case "setup" where args.isEmpty:
            try interactive { try dashboard() }
        case "password" where args.isEmpty:
            guard !json && Console.isInteractive else {
                throw usage("请在交互式终端运行 gms-cli password。密码仅可在隐藏输入框中填写。")
            }
            let saved = try ui.session { try enterPassword() }
            let badge = saved ? Label("✓ 已保存", .good) : Label("已取消", .muted)
            var page = Page("本机登录密码", badge: badge)
            page.text(saved ? "已验证本机登录密码并保存至钥匙串。" : "密码未更改。")
            print(page.rendered())
        case "skill":
            return try skillCommand(args)
        case "service":
            if args.isEmpty && !json {
                try interactive { try serviceMenu() }
            } else if args == ["status"] || args.isEmpty {
                return try doctor(serviceOnly: true)
            } else {
                guard args.count == 1, let action = ServiceAction(rawValue: args[0]) else {
                    throw usage("用法  gms-cli service [status|start|stop|restart|install|uninstall]")
                }
                let message = try changeService(action)
                var page = Page(action.title, badge: Label("✓ 完成", .good))
                page.text(message)
                return try emit(Report(message: message), page: page)
            }
        case "install" where args.isEmpty:
            return try install()
        case "uninstall" where args.isEmpty:
            var approved = false
            try interactive {
                approved = try ui.confirm("卸载 GMS", "移除服务、应用和命令。保留本机钥匙串和已安装的 Skill。", action: "卸载")
            }
            if approved { return try uninstall() }
        default:
            // Do not echo unexpected input, especially after the password command.
            throw usage("命令参数无效。请运行 gms-cli --help 查看用法。")
        }
        return .success
    }

    func status(_ command: IPCCommand = .status) throws -> StatusPayload {
        let response = try client.send(IPCRequest(command: command))
        guard case let .status(value) = response else {
            throw ManagementError(ChineseOutput.message(response))
        }
        return value
    }

    private func interactive(_ body: () throws -> Void) throws {
        guard !json && Console.isInteractive else {
            throw usage("此操作需要交互式终端。诊断请运行 gms-cli doctor -format json。")
        }
        try ui.session(body)
    }

    private func usage(_ message: String) -> CLIError {
        CLIError(code: .invalidRequest, message: message, exitCode: .usageError)
    }

    private func emit(_ report: Report, page: Page) throws -> CLIExitCode {
        if json { print(try IPCJSON.encodeString(report)) }
        else { print(page.rendered()) }
        return report.ok ? .success : .runtimeError
    }

    private func diagnostic(serviceOnly: Bool = false) -> (Report, Page) {
        let result = Result { try status() }
        let desktop = try? result.get()
        let online = desktop != nil
        let loaded = service.isLoaded
        let registered = service.installedDaemon != nil
        let ready = desktop?.setup?.missing.isEmpty == true
        let list = serviceOnly ? [] : SkillTarget.allCases.map(skills.info)
        let ok = serviceOnly ? online : ready
        let title = !online ? "桌面服务离线" : (ok ? "桌面服务在线" : "桌面服务在线，配置未完成")
        var report = Report(ok: ok, message: title, socket: client.socketPath, serviceOnline: online,
                            launchAgentInstalled: registered, launchAgentLoaded: loaded,
                            setup: desktop?.setup, ready: ready, tasks: desktop?.activeLeases.count,
                            skills: serviceOnly ? nil : list)
        let badge = !online ? Label("× 服务离线", .failure) :
            (ok ? Label(serviceOnly ? "● 运行中" : "✓ 配置就绪", .good) : Label("! 待配置", .warning))
        var page = Page(serviceOnly ? "后台服务" : "环境诊断", badge: badge)
        let path = (client.socketPath as NSString).abbreviatingWithTildeInPath
        if case let .failure(error) = result {
            report.errorCode = .daemonUnavailable
            let hint = registered ? "gms-cli service start" : "gms-cli install"
            report.message += "。请检查服务或运行 " + hint + "。"
            let connection = (error as? CLIError)?.connection
            page.text(connection?.reason ?? error.localizedDescription)
            if client.socketPath == localSocket {
                page.text("› " + hint, .command)
            } else {
                page.text("请检查自定义服务路径。", .warning)
            }
            page.gap()
        }
        let startup = (registered ? "已安装" : "未安装") + (loaded ? " · 已加载" : " · 未加载")
        page.fields([
            Field("桌面服务", online ? "● 在线" : "× 离线", online ? .good : .failure),
            Field("登录自启", startup, registered && loaded ? .normal : .warning),
            Field("当前版本", "v" + IPCConstants.version),
            Field("活动任务", desktop.map { "\($0.activeLeases.count) 项" } ?? "未知")
        ], paired: true)
        page.fields([Field("通信路径", path, .muted)])

        if !serviceOnly {
            if let setup = desktop?.setup {
                let missing = setup.missing
                page.section("本机配置", Label("\(3 - missing.count) / 3", ready ? .good : .warning))
                func check(_ name: String, _ value: Bool, _ done: String, _ pending: String) -> Field {
                    Field(name, value ? "✓ " + done : "! " + pending, value ? .good : .warning)
                }
                page.fields([check("辅助功能", setup.accessibilityGranted, "已授权", "待授权"),
                             check("屏幕录制", setup.screenRecordingGranted, "已授权", "待授权"),
                             check("登录密码", setup.credentialStored, "已存入钥匙串", "待配置")])
                if !ready {
                    report.errorCode = .permissionDenied
                    page.text("› gms-cli setup", .command)
                }
            } else if online {
                report.errorCode = .invalidRequest
                page.text("当前服务未返回权限信息，升级后请重启服务。", .warning)
            }
            page.section("智能体 Skill", Label("可选", .muted))
            page.fields(list.map(skillField), paired: true)
        }
        return (report, page)
    }

    private func doctor(serviceOnly: Bool = false) throws -> CLIExitCode {
        let (report, page) = diagnostic(serviceOnly: serviceOnly)
        return try emit(report, page: page)
    }

    func showDiagnostics() throws { try ui.present(diagnostic().1) }

    func skillLabel(_ info: SkillInfo) -> String {
        info.state.label + (info.linked ? " · 链接" : "")
    }

    private func skillField(_ info: SkillInfo) -> Field {
        let tone: Tone
        let prefix: String
        switch info.state {
        case .installed: (tone, prefix) = (.good, "✓ ")
        case .absent: (tone, prefix) = (.muted, "○ ")
        case .outdated, .modified: (tone, prefix) = (.warning, "! ")
        }
        return Field(info.target.name, prefix + skillLabel(info), tone, keyTone: .normal)
    }

    private func skillPage(_ entries: [SkillInfo]) -> Page {
        let count = entries.filter { $0.state == .installed }.count
        var page = Page("智能体 Skill", badge: Label("已安装 \(count) / \(entries.count)", .accent))
        for (index, info) in entries.enumerated() {
            if index > 0 { page.gap() }
            page.item(info.target.name, detail: skillField(info).value)
            page.text((info.path as NSString).abbreviatingWithTildeInPath, .muted, indent: 2)
        }
        page.gap()
        page.text("› gms-cli skill", .command)
        return page
    }

    private func skillCommand(_ args: [String]) throws -> CLIExitCode {
        if args == ["list"] || (args.isEmpty && (json || !Console.isInteractive)) {
            let entries = SkillTarget.allCases.map(skills.info)
            return try emit(Report(message: "智能体 Skill", skills: entries), page: skillPage(entries))
        }
        if args == ["sync"] {
            var updated = [SkillInfo]()
            for target in SkillTarget.allCases where skills.info(target).state == .outdated {
                updated.append(try skills.install(target))
            }
            let conflicts = SkillTarget.allCases.filter { skills.info($0).state == .modified }
            var summary = "已更新 \(updated.count) 份现有 Skill。"
            if !conflicts.isEmpty {
                summary += "已保留需检查的目录：" + conflicts.map(\.name).joined(separator: "、")
            }
            var page = Page("同步 Skill", badge: conflicts.isEmpty ? Label("✓ 完成", .good) : Label("! 需检查", .warning))
            page.text(summary)
            page.fields(updated.map(skillField))
            return try emit(Report(message: summary, skills: updated), page: page)
        }
        let action = args.first
        guard args.isEmpty || ["install", "add", "uninstall", "remove"].contains(action ?? "") else {
            throw usage("用法  gms-cli skill [list|install|uninstall] [--target gemini|codex|claude|agents]")
        }
        let remove = action == "uninstall" || action == "remove"
        if args.count <= 1 {
            try interactive { try skillMenu(removing: action == nil ? nil : remove) }
            return .success
        }
        guard args.count == 3, args[1] == "--target", let target = SkillTarget(rawValue: args[2]) else {
            throw usage("请选择 --target gemini、codex、claude 或 agents。")
        }
        if remove { try skills.uninstall(target) }
        else { try skills.install(target) }
        let result = skills.info(target)
        var page = Page(target.name, badge: Label(remove ? "✓ 已移除" : "✓ 已安装", .good))
        page.text((result.path as NSString).abbreviatingWithTildeInPath, .command)
        return try emit(Report(message: target.name + "  ·  " + skillLabel(result), skills: [result]), page: page)
    }

    func enterPassword() throws -> Bool {
        let (code, text) = PasswordPrompt.invoke(service.daemon)
        if code == 130 { return false }
        guard code == 0 else {
            throw CLIError(code: .permissionDenied,
                           message: text.isEmpty ? "未能保存密码，请检查终端和钥匙串。" : text,
                           exitCode: .runtimeError)
        }
        return true
    }
}

enum ServiceAction: String {
    case start, restart, stop, install, uninstall

    var title: String {
        switch self {
        case .start: "启动服务"
        case .stop: "停止服务"
        case .restart: "重启服务"
        case .install: "启用登录自启"
        case .uninstall: "停用登录自启"
        }
    }

    var detail: String {
        switch self {
        case .start: "启动已注册的桌面服务，并检查连接"
        case .stop: "停止本次登录的服务，保留登录自启"
        case .restart: "重新加载服务，适用于更新系统权限后"
        case .install: "注册当前用户的 LaunchAgent 并启动服务"
        case .uninstall: "停止服务并移除登录自启配置，保留程序和密码"
        }
    }
}

extension Management {
    private func requireLocalService() throws {
        guard client.socketPath == localSocket else {
            throw usage("管理本机服务时请使用默认通信路径。")
        }
    }

    private func prepareStop() throws {
        _ = try status(.prepareStop)
    }

    func changeService(_ action: ServiceAction) throws -> String {
        try requireLocalService()
        switch action {
        case .stop:
            try service.stop(prepare: prepareStop)
            return "桌面服务已停止，登录自启配置已保留。"
        case .uninstall:
            try service.unregister(prepare: prepareStop)
            return "已停止服务并移除登录自启配置。"
        case .restart:
            try service.stop(prepare: prepareStop)
        case .install:
            guard resources.lastPathComponent == "Resources" else {
                throw ManagementError("请先通过 scripts/install_local.sh 安装正式程序包。")
            }
            try service.register()
        case .start: break
        }
        try service.start()
        for _ in 0..<40 {
            if (try? status()) != nil { return "桌面服务已启动，连接正常。" }
            usleep(150_000)
        }
        throw ManagementError("已请求启动，服务暂未响应。请运行 gms-cli doctor 检查。")
    }

    private func install() throws -> CLIExitCode {
        try requireLocalService()
        let script = resources.appendingPathComponent("install_local.sh")
        guard FileManager.default.fileExists(atPath: script.path) else {
            throw ManagementError("请先运行 scripts/build_bundle.sh 和 scripts/install_local.sh 安装程序包。")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [script.path]
        var env = ProcessInfo.processInfo.environment
        env["APP_SRC"] = resources.deletingLastPathComponent().deletingLastPathComponent().path
        process.environment = env
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let result = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: result, as: UTF8.self)
        guard process.terminationStatus == 0 else { throw ManagementError(text) }
        var page = Page("安装 GMS", badge: Label("✓ 完成", .good))
        for line in text.split(separator: "\n").dropFirst() {
            let item = line.trimmingCharacters(in: .whitespaces)
            if item.hasPrefix("✓") {
                let pieces = item.dropFirst().split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
                if pieces.count == 2 {
                    let value = String(pieces[1]).trimmingCharacters(in: .whitespaces)
                    page.fields([Field("✓ " + pieces[0], value, keyTone: .good)])
                    continue
                }
            }
            page.text(item, item.contains("gms-cli setup") ? .command : .normal)
        }
        return try emit(Report(message: "安装完成。运行 gms-cli setup 进行配置。"), page: page)
    }

    private func uninstall() throws -> CLIExitCode {
        try requireLocalService()
        let fm = FileManager.default
        let app = URL(fileURLWithPath: "/Applications/gms.app", isDirectory: true)
        let link = home.appendingPathComponent(".local/bin/gms-cli")
        guard binary.path == app.appendingPathComponent("Contents/MacOS/gms-cli").path,
              Bundle(url: app)?.bundleIdentifier == IPCConstants.bundleIdentifier,
              service.installedDaemon == nil || service.installedDaemon == service.daemon.path else {
            throw ManagementError("请使用 /Applications 中已安装的 gms-cli 执行卸载。")
        }
        let ownsLink = (try? fm.destinationOfSymbolicLink(atPath: link.path)) == binary.path
        try service.unregister(prepare: prepareStop)
        try fm.trashItem(at: app, resultingItemURL: nil)
        if ownsLink { try fm.removeItem(at: link) }
        let message = "服务已卸载，应用已移到废纸篓。保留了钥匙串和 Skill。"
        var page = Page("卸载 GMS", badge: Label("✓ 完成", .good))
        page.text(message)
        return try emit(Report(message: message), page: page)
    }
}
