import GMSConsole
import SharedProtocol

/// The overview and command pages share one index, including non-interactive help.
enum CommandHelp {
    private struct Entry {
        let name: String
        let summary: String
        let syntax: String
        let example: String?
        let details: [Field]

        init(_ name: String, _ summary: String, _ syntax: String = "", example: String? = nil,
             details: [Field] = []) {
            self.name = name
            self.summary = summary
            self.syntax = syntax
            self.example = example
            self.details = details
        }

        var row: Field { Field(name, summary, keyTone: .command) }
    }

    private static func flag(_ text: String, _ summary: String) -> Field {
        Field(text, summary, keyTone: .command)
    }

    private static let ttl = flag("--ttl <秒>", "有效期 \(IPCConstants.minTTLSeconds)–\(IPCConstants.maxTTLSeconds) 秒，默认 \(IPCConstants.defaultTTLSeconds) 秒")
    private static let lease = flag("--lease-id <ID>", "使用本任务取得的租约 ID")
    private static let sharedLease = flag("--lease-id <ID>", "指定本任务的租约，默认读取 $MAC_GUI_LEASE_ID")

    private static let desktop: [Entry] = [
        Entry("status", "查看桌面、任务与智能体", example: "status -format json"),
        Entry("acquire", "为一项任务申请共享桌面", "--task <简短描述> [选项]",
              example: "acquire --task \"检查 Safari 登录状态\"",
              details: [
                flag("--task <简短描述>", "必填；一句话说明本次任务目的（展示给机主），也可设 $GMS_TASK / $MAC_GUI_TASK"),
                flag("--agent <智能体>", "可选；默认自动识别 Claude Code / Codex / agy 等，也可设 $GMS_AGENT / $MAC_GUI_AGENT"),
                ttl,
                flag("--watch-pid <PID>", "默认监控父进程，退出时释放任务"),
                flag("--make-virtual-main", "创建虚拟屏时将它设为主屏")
              ]),
        Entry("heartbeat", "为指定任务续期", "--lease-id <ID> [--ttl <秒>]", details: [lease, ttl]),
        Entry("move-window", "将窗口移到共享虚拟屏", "--app <应用> [--lease-id <ID>]",
              example: "move-window --app com.apple.finder",
              details: [flag("--app <应用>", "填写应用名或 Bundle ID"), sharedLease]),
        Entry("screenshot", "将虚拟屏截图保存为 PNG", "--out <路径> [--lease-id <ID>]",
              example: "screenshot --out ./desktop.png",
              details: [flag("--out <路径>", "截图的保存位置"), sharedLease]),
        Entry("release", "释放租约，全部结束后锁屏", "--lease-id <ID> | --force",
              details: [lease, flag("--force", "结束全部任务并锁屏，会中断其他智能体")])
    ]

    private static let control: [Entry] = [
        Entry("setup", "打开控制台并配置权限"),
        Entry("doctor", "诊断后台服务、授权和 Skill", example: "doctor -format json"),
        Entry("password", "验证并保存本机登录密码"),
        Entry("skill", "管理智能体 Skill", "[操作] [--target <目标>]", example: "skill install --target codex",
              details: [
                flag("list", "查看安装状态和路径"),
                flag("install / add", "安装或更新选定的 Skill"),
                flag("uninstall / remove", "移除所选智能体的 Skill"),
                flag("sync", "更新可识别的旧版副本，保留本地修改"),
                flag("--target <目标>", "gemini、codex、claude 或 agents")
              ]),
        Entry("service", "管理后台服务与登录自启", "[操作]", example: "service status",
              details: [
                flag("status", "检查注册状态和服务连接"),
                flag("start / stop", "启动或停止本次登录会话的服务"),
                flag("restart", "重启服务，适用于更新系统权限后"),
                flag("install", "启用登录自启并启动服务"),
                flag("uninstall", "停用登录自启并停止服务")
              ]),
        Entry("install", "安装或修复应用与服务"),
        Entry("uninstall", "卸载应用与服务")
    ]

    private static let common = [
        flag("-format <text|json>", "默认中文，脚本可指定单行 JSON"),
        flag("--socket <路径>", "指定服务路径，默认读取 $GMS_SOCKET"),
        flag("-h, --help", "显示命令帮助"),
        flag("-v, --version", "查看版本")
    ]

    static func page(_ topic: String?) -> Page {
        if let topic, let entry = (desktop + control).first(where: { $0.name == topic }) {
            var page = Page("gms-cli " + topic, badge: Label("命令帮助", .muted))
            page.text(entry.summary)
            page.text("gms-cli " + topic + (entry.syntax.isEmpty ? "" : " " + entry.syntax), .accent)
            if !entry.details.isEmpty {
                page.section(topic == "skill" || topic == "service" ? "操作" : "参数")
                page.fields(entry.details)
            }
            if let example = entry.example {
                page.section("示例")
                page.text("gms-cli " + example, .command)
            }
            if topic == "uninstall" {
                page.text("需要在终端确认。保留钥匙串和 Skill。", .warning)
            }
            if topic == "password" {
                page.gap()
                page.text("仅在交互式终端输入。Ctrl+U 清空，Esc 取消。", .muted)
            }
            if topic == "acquire" {
                page.gap()
                page.text("完成后释放本任务", .muted)
                page.text("gms-cli release --lease-id <ID>", .command)
            }
            return page
        }
        var page = Page("Mac 共享桌面", badge: Label("v" + IPCConstants.version, .muted))
        page.text("gms-cli [全局选项] <命令> [命令选项]", .accent)
        page.text("gms-cli <命令> --help 查看参数和示例", .muted)
        page.section("桌面任务")
        page.fields(desktop.map(\.row))
        page.section("配置与管理")
        page.fields(control.map(\.row))
        page.section("全局选项")
        page.fields(common)
        return page
    }
}
