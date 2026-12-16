import Foundation
import GMSConsole
import SharedProtocol

enum ChineseOutput {
    static func page(_ response: IPCResponse) -> Page {
        switch response {
        case .status(let value): return desktop(value)
        case .error(let error): return failure(error)
        case .acquire(let task):
            var page = Page("已取得共享桌面", badge: Label("● 租约生效", .good))
            var fields = [Field]()
            if let name = task.taskName { fields.append(Field("任务", name, .strong)) }
            if let agent = task.agentId { fields.append(Field("智能体", agent)) }
            fields.append(Field("虚拟屏", "#\(task.virtualDisplayId)  ·  \(task.bounds.width) × \(task.bounds.height) 点"))
            fields.append(Field("租约 ID", task.leaseId, .accent))
            fields.append(expiration(task.expiresAt))
            page.fields(fields)
            return page
        case .heartbeat(let task):
            var page = Page("任务租约", badge: Label("✓ 租约已续期", .good))
            page.fields([Field("租约 ID", task.leaseId, .command), expiration(task.expiresAt)])
            return page
        case .moveWindow(let result):
            var page = Page("窗口已移动", badge: Label("✓ 完成", .good))
            page.fields([Field("移动窗口", "\(result.movedWindows) 个", .strong),
                         Field("目标屏幕", "虚拟屏 #\(result.displayId)")], paired: true)
            return page
        case .screenshot(let shot):
            var page = Page("截图已保存", badge: Label("\(shot.width) × \(shot.height) px", .good))
            page.text(shot.path, .command)
            return page
        case .release(let result):
            var page = Page(result.released ? "任务租约已释放" : "任务租约尚未释放",
                            badge: locked(result.screenLocked))
            if let remaining = result.remainingLeases, remaining > 0 {
                page.text("还有 \(remaining) 项任务，其他智能体可继续使用桌面。")
            } else if result.released && result.screenLocked {
                page.text("共享桌面已收起。", .muted)
            }
            return page
        }
    }

    private static func desktop(_ status: StatusPayload) -> Page {
        var page = Page("Mac 桌面状态", badge: locked(status.screenLocked))
        let capture = status.windowCaptureState
        page.fields([
            Field("Mac 休眠", status.systemAsleep.map { $0 ? "休眠中" : "已唤醒" } ?? "未知"),
            Field("显示器", status.displaysAsleep.map { $0 ? "已休眠" : "已唤醒" } ?? "未知"),
            Field("本机会话", status.sessionOnConsole.map { $0 ? "位于控制台" : "未在控制台" } ?? "未知",
                  status.sessionOnConsole == false ? .warning : .normal),
            Field("GUI 窗口", captureDescription(capture), capture == .available ? .good : .warning)
        ], paired: true)

        if let missing = status.setup?.missing, !missing.isEmpty {
            page.section("待配置", tone: .warning)
            page.text(missing.joined(separator: "、"))
            page.text("› gms-cli setup", .command)
        }
        let leases = status.activeLeases
        guard let first = leases.first else {
            page.gap()
            page.text("○  活动任务　无", .muted)
            return page
        }
        let display = "虚拟屏 #\(first.virtualDisplayId)  ·  \(first.bounds.width) × \(first.bounds.height) 点"
        page.section("活动任务　\(leases.count) 项", Label(display, .muted))
        let now = Date()
        for (index, task) in leases.enumerated() {
            if index > 0 { page.gap() }
            let expiration = expiration(task.expiresAt, now: now).value
            page.item(task.taskName ?? "未提供任务描述", detail: expiration, index: index + 1)
            let displayAgent = AgentIdentity.canonicalDisplayName(for: task.agentId) ?? "未知来源"
            var fields = [Field("智能体", displayAgent)]
            if let pid = task.watchPid { fields.append(Field("监控 PID", String(pid))) }
            page.fields(fields, paired: true, indent: 4)
            page.fields([Field("租约 ID", task.leaseId, .command)], indent: 4)
        }
        return page
    }

    private static func locked(_ state: Bool?) -> Label {
        guard let state else { return Label("○ 锁屏状态未知", .muted) }
        return state ? Label("● 已锁屏", .warning) : Label("● 已解锁", .good)
    }

    private static func expiration(_ date: Date, now: Date = Date()) -> Field {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = Calendar.current.isDate(date, inSameDayAs: now) ? "HH:mm:ss" : "MM/dd HH:mm:ss"
        let seconds = Int(ceil(date.timeIntervalSince(now)))
        let remaining: String
        if seconds <= 0 { remaining = "已到期" }
        else if seconds < 60 { remaining = "剩余 \(seconds) 秒" }
        else { remaining = "剩余 \(seconds / 60) 分 \(seconds % 60) 秒" }
        return Field("有效期", formatter.string(from: date) + " 到期  ·  " + remaining, seconds <= 60 ? .warning : .normal)
    }

    static func failure(_ error: ErrorPayload, connection: CLIError.Connection? = nil) -> Page {
        var page = Page(errorTitle(error.errorCode), badge: Label("× " + error.errorCode.rawValue, .failure))
        if let connection {
            let path = (connection.path as NSString).abbreviatingWithTildeInPath
            page.fields([Field("原因", connection.reason), Field("路径", path)])
            if connection.path == IPCConstants.defaultSocketPath(environment: [:]) {
                page.text("› gms-cli doctor", .command)
            } else {
                page.text("请检查 --socket 或 $GMS_SOCKET 指定的路径。", .warning)
            }
            return page
        }
        let detail = localizedDiagnostic(error) ?? error.message
        for line in detail.components(separatedBy: .newlines) where !line.isEmpty {
            page.text(line)
        }
        let hint: String? = switch error.errorCode {
        case .invalidTTL: "示例  --ttl \(IPCConstants.defaultTTLSeconds)"
        case .invalidRequest where !detail.contains("gms-cli"): "gms-cli --help"
        case .leaseMismatch: "gms-cli status"
        case .permissionDenied where !detail.contains("gms-cli"): "gms-cli setup"
        default: nil
        }
        if let hint { page.text("› " + hint, .command) }
        return page
    }

    static func message(_ response: IPCResponse) -> String {
        if case .error(let error) = response { return localizedDiagnostic(error) ?? error.message }
        return "服务返回了意外的响应。"
    }

    private static func captureDescription(_ state: WindowCaptureState) -> String {
        switch state {
        case .available: "可捕捉"
        case .screenLocked: "锁屏中，无法捕捉"
        case .offConsole: "会话未在控制台"
        case .permissionRequired: "缺少屏幕录制权限"
        case .noWindows: "没有可见窗口"
        case .unavailable: "当前无法捕捉"
        case .unknown: "未知"
        }
    }

    // Keep wire diagnostics intact for -format json and accept messages from older daemons.
    private static func localizedDiagnostic(_ error: ErrorPayload) -> String? {
        switch error.message {
        case "Too many active desktop tasks":
            return "共享桌面的活动任务已达上限。请等待已有任务释放租约，再提交本任务。"
        case "Missing taskName: provide a concise one-line task description":
            return "必须提供简短的任务描述（--task），用一句话向机主说明本次要做什么。"
        case "Invalid taskName or agentId":
            return "任务描述和智能体名称须为 1 至 256 字节的单行文本，且不能包含换行或控制字符。"
        case "Missing required parameter: leaseId":
            return "缺少租约 ID。请用 --lease-id 传入本任务申请桌面时取得的 ID。"
        case "Missing required parameter: app", "Application identifier must not be empty":
            return "请用 --app 指定应用名称或 Bundle ID。"
        case "Missing required parameter: outPath", "Screenshot output path must not be empty":
            return "请用 --out 指定截图文件的保存路径。"
        case "No active GUI lease":
            return "当前没有活动租约。运行 gms-cli status 可查看桌面和任务状态。"
        case "Provided leaseId does not match the active lease":
            return "找不到此租约。请核对本任务申请桌面时取得的租约 ID。"
        case "Lease was revoked by local user authentication",
             "Lease was revoked by local user authentication; cleanup in progress":
            return "本机用户已接管桌面，本次远程任务已终止。"
        case "Lease teardown is currently in progress; retry shortly",
             "Lease is already being released":
            return "服务正在释放共享桌面，请稍后运行 gms-cli status 查看状态。"
        case "Lease acquisition is currently in progress; pass force=true to abort":
            return "共享桌面正在准备，租约尚未就绪。"
        case "No shared desktop for active tasks":
            return "活动任务的共享桌面已不可用。请用 gms-cli status 检查任务状态。"
        case "Screen lock is unconfirmed; cleanup will retry before removing the privacy curtain":
            return "服务尚未确认锁屏，隐私遮罩仍在保护屏幕。服务会自动重试，可用 gms-cli status 查看结果。"
        case "Lease acquisition was interrupted before completion":
            return "桌面申请已中断。请用 gms-cli status 确认本机状态。"
        case "Session is not active on console (FileVault pre-login or switched user)",
             "Console session is not active (FileVault pre-login or switched user).":
            return "此用户当前未在本机控制台登录。请先完成 FileVault 登录，或切回该用户。"
        case "Stored unlock password in Keychain is empty":
            return "钥匙串中的解锁密码为空。请运行 gms-cli password 重新配置。"
        case "Timed out waiting for loginwindow unlock", "Timed out waiting for the awake loginwindow secure input field":
            return "等待系统登录窗口解锁超时。请检查 Mac 的登录和锁屏状态。"
        case "Secure login input changed during unlock":
            return "解锁期间登录窗口的输入状态发生变化，操作已停止。"
        case "Accessibility permission is required to move application windows",
             "Accessibility API is disabled; grant Accessibility permission to GMS":
            return "移动窗口需要辅助功能权限。请在系统设置的「隐私与安全性」中允许 GMS 使用辅助功能。"
        case "No active virtual display for screenshot capture", "No active virtual display to move windows to",
             "Virtual display was released during capture", "Virtual display was released before capture",
             "Virtual display was released during configuration", "Target virtual display is no longer active":
            return "此任务的虚拟屏已不可用。请用 gms-cli status 查看活动任务。"
        case "WindowServer did not bring the virtual display online", "Failed to create CGVirtualDisplay handle":
            return "系统未能启用共享虚拟屏。请检查本机桌面会话状态。"
        case "WindowServer did not activate the requested extended display arrangement", "Failed to position the virtual display":
            return "系统未能应用请求的虚拟屏排列。"
        default:
            break
        }
        if error.message.hasPrefix("Screen Recording permission is required") {
            return "截图需要屏幕录制权限。请在系统设置的「隐私与安全性」中允许 GMS 录制屏幕。"
        }
        let diagnosticPrefixes = [
            ("No running application matching ", "找不到正在运行的应用　"),
            ("No movable windows found for ", "该应用没有可移动窗口　"),
            ("Failed to write PNG screenshot to ", "无法写入 PNG 截图　"),
            ("Failed to create PNG image destination at ", "无法创建 PNG 文件　"),
            ("Failed to save screenshot ", "无法保存截图　"),
            ("Failed to create parent directory for screenshot ", "无法创建截图所在目录　"),
            ("SCScreenshotManager.captureImage failed: ", "系统截图失败　"),
            ("Failed to query SCShareableContent: ", "系统无法列出可捕捉内容　"),
            ("Failed to launch caffeinate to wake display: ", "无法唤醒显示器　")
        ]
        for (prefix, translation) in diagnosticPrefixes where error.message.hasPrefix(prefix) {
            return translation + error.message.dropFirst(prefix.count)
        }
        return nil
    }

    private static func errorTitle(_ code: IPCErrorCode) -> String {
        switch code {
        case .notOnConsole: "当前用户未在本机控制台登录"
        case .revokedByLocalUser: "本机用户已收回桌面"
        case .unlockFailed: "桌面解锁失败"
        case .permissionDenied: "操作缺少权限"
        case .noActiveLease: "当前没有活动租约"
        case .leaseMismatch: "租约 ID 不匹配"
        case .invalidRequest: "请求无效"
        case .invalidTTL: "租约有效期无效"
        case .virtualDisplayFailed: "虚拟屏操作失败"
        case .screenshotFailed: "截图失败"
        case .windowMoveFailed: "移动窗口失败"
        case .daemonUnavailable: "无法连接桌面服务"
        case .internalError: "桌面服务发生错误"
        }
    }
}
