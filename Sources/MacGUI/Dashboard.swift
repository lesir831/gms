import Foundation
import GMSConsole
import GMSManagement
import SharedProtocol

extension Management {
    func dashboard() throws {
        var selection: Int?
        while true {
            let desktop = try? status()
            let setup = desktop?.setup
            let online = desktop != nil
            let states = SkillTarget.allCases.map { skills.info($0).state }
            let count = states.filter { $0 == .installed }.count
            let skillStatus = states.contains(.modified) ? "需检查" : (states.contains(.outdated) ? "可更新" : (count == 0 ? "可选" : "已安装 \(count) 项"))
            let statuses = [online, setup?.accessibilityGranted == true,
                            setup?.screenRecordingGranted == true, setup?.credentialStored == true]
            let completed = statuses.filter { $0 }.count
            let summary: String
            let badge: Label
            if !online {
                badge = Label("× 服务离线", .failure)
                summary = "请先启动后台服务。"
            } else if setup == nil {
                badge = Label("! 待升级", .warning)
                summary = "请升级后台程序后再检查配置。"
            } else if completed == 4 {
                badge = Label("● 配置就绪", .good)
                summary = ""
            } else {
                badge = Label("配置 \(completed) / 4", .warning)
                summary = "下一步  ·  " + (setup?.missing.first ?? "检查服务")
            }
            func grant(_ name: String, _ detail: String, _ done: Bool) -> Row {
                Row(name, detail, setup == nil ? "未知" : (done ? "✓ 已授权" : "! 待授权"), done ? .good : .warning)
            }
            let items = [
                Row("后台服务", "启停服务与管理登录自启", online ? "● 运行中" : "× 离线", online ? .good : .failure, group: "本机设置"),
                grant("辅助功能", "允许 GMS 操作桌面", statuses[1]),
                grant("屏幕录制", "允许 GMS 捕捉虚拟屏", statuses[2]),
                Row("登录密码", "验证或更新钥匙串中的本机密码",
                    setup == nil ? "未知" : (statuses[3] ? "✓ 已配置" : "! 待配置"), statuses[3] ? .good : .warning),
                Row("智能体 Skill", "选择智能体，安装或管理 Skill", skillStatus,
                    states.contains(.modified) || states.contains(.outdated) ? .warning : .normal, group: "任务与工具"),
                Row("桌面与任务", "查看桌面状态及任务，管理租约",
                    online ? "\(desktop?.activeLeases.count ?? 0) 项活动任务" : "离线", .normal),
                Row("环境诊断", "检查连接、授权及 Skill", "重新检测")
            ]
            guard let choice = try ui.choose("共享桌面", summary, items,
                    selected: selection ?? statuses.firstIndex(of: false) ?? 5, back: "退出", badge: badge) else { return }
            selection = choice
            do {
                switch choice {
                case 0: try serviceMenu()
                case 1, 2:
                    try permission(choice == 1 ? .requestAccessibility : .requestScreenRecording)
                case 3:
                    let saved = try enterPassword()
                    if saved { try ui.message("登录密码", ["已验证并保存至系统钥匙串。"], tone: .good) }
                case 4: try skillMenu()
                case 5: try tasks()
                default: try showDiagnostics()
                }
                if completed < 4 && choice < 4 { selection = nil }
            } catch let error as ConsoleError { throw error }
            catch { try ui.message("操作未完成", [error.localizedDescription], tone: .warning) }
        }
    }

    private func permission(_ command: IPCCommand) throws {
        let name = command == .requestAccessibility ? "辅助功能" : "屏幕录制"
        if let setup = try status().setup,
           command == .requestAccessibility ? setup.accessibilityGranted : setup.screenRecordingGranted {
            try ui.message(name, ["✓ GMS 已获得该权限。"], tone: .good)
            return
        }
        guard try ui.confirm(name, "将在这台 Mac 上打开系统设置。请在「隐私与安全性」中允许 GMS。", action: "请求授权") else { return }
        ui.working("请求" + name)
        _ = try status(command)
        try ui.message(name, ["完成系统授权后，按回车重新检测。", "若依然显示待授权，请在后台服务菜单中重启服务。"])
    }

    private func tasks() throws {
        let snapshot = try status()
        let manage = try ui.present(ChineseOutput.page(.status(snapshot)),
                                    next: snapshot.activeLeases.isEmpty ? "返回" : "管理任务")
        guard manage, !snapshot.activeLeases.isEmpty,
              try ui.confirm("结束全部任务", "这会撤销所有智能体的租约，并锁定本机屏幕。", action: "结束全部任务并锁屏") else { return }
        let response = try client.send(.release(force: true))
        try ui.present(ChineseOutput.page(response))
    }

    func serviceMenu() throws {
        var selected = 0
        while true {
            let installed = service.installedDaemon != nil
            let loaded = service.isLoaded
            let online = (try? status()) != nil
            let actions: [ServiceAction] = !installed ? [.install] :
                (loaded ? [.restart, .stop, .uninstall] : [.start, .uninstall])
            let summary = (online ? "服务在线" : "服务离线") + (installed ? "  ·  已启用登录自启" : "  ·  未启用登录自启")
            let rows = actions.map { Row($0.title, $0.detail, "", .normal) } +
                [Row("检查连接", "刷新桌面服务与登录自启状态", "诊断")]
            guard let i = try ui.choose("后台服务", summary, rows, selected: selected) else { return }
            selected = i
            if i == actions.count { try showDiagnostics(); continue }
            let action = actions[i]
            if action != .start && action != .install,
               try !ui.confirm(action.title, action.detail, action: action.title) { continue }
            ui.working(action.title)
            do {
                let result = try changeService(action)
                try ui.message(action.title, [result], tone: .good)
                return
            } catch let error as ConsoleError { throw error }
            catch { try ui.message("服务操作未完成", [error.localizedDescription], tone: .warning) }
        }
    }

    func skillMenu(removing: Bool? = nil) throws {
        var selected = 0
        while true {
            let list = SkillTarget.allCases.map(skills.info)
            let rows = list.map { info in
                let display = ui.compact && info.target == .gemini ? "Gemini" : info.target.name
                let destination = "~/" + info.target.directory + "/" + (ui.compact ? "" : SkillStore.identifier)
                return Row(display, destination,
                    skillLabel(info), info.state == .installed ? .good : (info.state == .absent ? .muted : .warning))
            }
            let title = removing.map { $0 ? "移除 Skill" : "安装 Skill" } ?? "智能体 Skill"
            let subtitle = ui.compact ? "选择要配置的智能体" : "remote-mac-gui  ·  可选，按智能体分别管理"
            guard let i = try ui.choose(title, subtitle, rows,
                                        selected: selected) else { return }
            selected = i
            let info = list[i]
            if info.state == .modified {
                try ui.message("已保留原文件", ["该目录包含自定义内容、缺少文件或链接异常。", info.path], tone: .warning)
                continue
            }
            let remove = removing ?? (info.state == .installed)
            if remove && info.state == .absent || !remove && info.state == .installed {
                try ui.message(info.target.name, [info.state.label, info.path])
                continue
            }
            let action = remove ? (info.linked ? "断开链接" : "移除") : (info.state == .outdated ? "更新" : "安装")
            let summary = info.linked ? (remove ? "只移除链接，保留来源目录。" : "将同步更新链接指向的共享文件。") : "~/" + info.target.directory + "/" + (ui.compact ? "" : SkillStore.identifier)
            guard try ui.confirm(action + " Skill", summary, action: action + " · " + info.target.name) else { continue }
            do {
                if remove { try skills.uninstall(info.target) }
                else { try skills.install(info.target) }
                try ui.message(info.target.name, [action + "完成", info.path], tone: .good)
                if removing != nil { return }
            } catch let error as ConsoleError { throw error }
            catch { try ui.message("Skill 操作未完成", [error.localizedDescription], tone: .warning) }
        }
    }
}
