import AppKit
import Darwin
import Foundation
import GMSDaemonCore
import GMSManagement
import SharedProtocol

enum ControlCenterTab: String, CaseIterable, Identifiable {
    case overview
    case curtain
    case security
    case skills
    case service

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: "状态总览"
        case .curtain: "黑屏文案"
        case .security: "权限与密码"
        case .skills: "AI 助手接入"
        case .service: "后台服务"
        }
    }

    var symbolName: String {
        switch self {
        case .overview: "rectangle.on.rectangle"
        case .curtain: "moon.stars"
        case .security: "lock.shield"
        case .skills: "wand.and.stars"
        case .service: "slider.horizontal.3"
        }
    }
}

enum CurtainPreviewMode: String, CaseIterable, Identifiable {
    case primary
    case unlock
    case secondary

    var id: String { rawValue }

    var title: String {
        switch self {
        case .primary: "主屏幕"
        case .unlock: "解锁界面"
        case .secondary: "外接副屏"
        }
    }
}

enum CurtainEditableField: Hashable {
    case primaryTitle
    case primarySubtitle
    case secondaryMessage

    var label: String {
        switch self {
        case .primaryTitle: "主屏幕主标题"
        case .primarySubtitle: "主屏幕副标题"
        case .secondaryMessage: "外接副屏幕提示"
        }
    }

    var limit: Int {
        switch self {
        case .primaryTitle: PrivacyCurtainCopy.maxPrimaryTitleLength
        case .primarySubtitle: PrivacyCurtainCopy.maxPrimarySubtitleLength
        case .secondaryMessage: PrivacyCurtainCopy.maxSecondaryMessageLength
        }
    }
}

struct CurtainDraft: Equatable {
    var primaryTitle: String
    var primarySubtitle: String
    var secondaryMessage: String

    init(copy: PrivacyCurtainCopy) {
        self.primaryTitle = copy.primaryTitle
        self.primarySubtitle = copy.primarySubtitle
        self.secondaryMessage = copy.secondaryMessage
    }

    init(primaryTitle: String, primarySubtitle: String, secondaryMessage: String) {
        self.primaryTitle = primaryTitle
        self.primarySubtitle = primarySubtitle
        self.secondaryMessage = secondaryMessage
    }
}

struct LeaseAuditRecord: Identifiable, Equatable, Sendable {
    enum Outcome: Equatable, Sendable {
        case granted
        case failed(String)
        case requested
    }

    let id: String
    let timestamp: Date
    let timeText: String
    let taskName: String
    let agentId: String
    let rawTooltip: String
    let outcome: Outcome
}

struct AuditQueryPayload: Sendable {
    let records: [LeaseAuditRecord]
    let totalCount: Int
}

struct FeedbackBanner: Equatable {
    enum Tone: Equatable {
        case success, warning, error, info
    }

    let tone: Tone
    let message: String
}

@MainActor
final class ControlCenterModel: ObservableObject {
    static let recentAuditDisplayLimit = 10

    @Published var selectedTab: ControlCenterTab = .overview
    @Published var status: StatusPayload?
    @Published var isDaemonOnline: Bool = false
    @Published var hasCheckedDaemon: Bool = false
    @Published var daemonPID: Int32?
    @Published var daemonStartedAt: Date?
    @Published var localCredentialStored: Bool = false
    @Published var phase: LeasePhase = .idle
    @Published var skills: [SkillInfo] = []
    @Published var launchAgentInstalled: Bool = false
    @Published var launchAgentLoaded: Bool = false
    @Published var now: Date = Date()
    @Published var isRefreshing: Bool = false

    // Password form
    @Published var passwordInput: String = ""
    @Published var isSavingPassword: Bool = false
    @Published var isDeletingPassword: Bool = false
    @Published var passwordFeedback: FeedbackBanner?

    // Privacy curtain copy editor
    @Published var savedCurtainCopy: PrivacyCurtainCopy
    @Published var draftPrimaryTitle: String
    @Published var draftPrimarySubtitle: String
    @Published var draftSecondaryMessage: String
    @Published var curtainPreviewMode: CurtainPreviewMode = .primary
    @Published var curtainFeedback: FeedbackBanner?
    @Published private(set) var curtainUndoStack: [CurtainDraft] = []

    // Recent 1h AI usage audit records (from OSLog)
    @Published var recentAuditRecords: [LeaseAuditRecord] = []
    @Published var recentAuditTotalCount: Int = 0
    @Published var isLoadingAuditRecords: Bool = false
    @Published var auditLoadError: String?

    // Global banners & busy flags
    @Published var banner: FeedbackBanner?
    @Published var busySkillTarget: SkillTarget?
    @Published var isSyncingSkills: Bool = false
    @Published var releasingLeaseID: String?
    @Published var isForcingRelease: Bool = false
    @Published var isBusyServiceAction: Bool = false

    let socketPath: String
    let daemonPath: String
    let cliPath: String
    let plistPath: String
    let accountName: String

    private let ipcClient: DaemonIPCClient
    private let credentialStore: CredentialStore
    private let curtainCopyStore: PrivacyCurtainCopyStore
    private let onCurtainCopyUpdated: () -> Void
    private let homeURL: URL
    private let daemonBinaryURL: URL
    private let resourcesURL: URL
    private let serviceManager: ServiceManager
    private let skillStore: SkillStore
    private let isBundledApp: Bool
    private var refreshTimer: Timer?
    private var lastDesktopRefresh: Date = .distantPast
    private var lastAuditRefresh: Date = .distantPast
    private var lastEditedCurtainField: CurtainEditableField?
    private var lastCurtainEditDate: Date = .distantPast
    private var isProgrammaticCurtainUpdate = false

    init(
        socketPath: String,
        credentialStore: CredentialStore,
        curtainCopyStore: PrivacyCurtainCopyStore,
        onCurtainCopyUpdated: @escaping () -> Void = {}
    ) {
        self.socketPath = socketPath
        self.ipcClient = DaemonIPCClient(socketPath: socketPath)
        self.credentialStore = credentialStore
        self.curtainCopyStore = curtainCopyStore
        self.onCurtainCopyUpdated = onCurtainCopyUpdated
        self.accountName = credentialStore.account

        let loadedCopy = curtainCopyStore.load()
        self.savedCurtainCopy = loadedCopy
        self.draftPrimaryTitle = loadedCopy.primaryTitle
        self.draftPrimarySubtitle = loadedCopy.primarySubtitle
        self.draftSecondaryMessage = loadedCopy.secondaryMessage

        let home = FileManager.default.homeDirectoryForCurrentUser
        let binary = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]))
            .resolvingSymlinksInPath().standardizedFileURL
        self.daemonPath = binary.path
        self.cliPath = home.appendingPathComponent(".local/bin/gms-cli").path

        let binDir = binary.deletingLastPathComponent()
        let contentsDir = binDir.deletingLastPathComponent()
        let resourcesURL: URL
        let skillSourceURL: URL
        if contentsDir.lastPathComponent == "Contents" {
            self.isBundledApp = true
            resourcesURL = contentsDir.appendingPathComponent("Resources", isDirectory: true)
            skillSourceURL = resourcesURL.appendingPathComponent("SkillBundle/" + SkillStore.identifier, isDirectory: true)
        } else {
            self.isBundledApp = false
            let repoRoot = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
            resourcesURL = repoRoot.appendingPathComponent("Resources", isDirectory: true)
            skillSourceURL = repoRoot.appendingPathComponent("SkillBundle/" + SkillStore.identifier, isDirectory: true)
        }

        self.homeURL = home
        self.daemonBinaryURL = binary
        self.resourcesURL = resourcesURL
        let service = ServiceManager(home: home, daemon: binary, resources: resourcesURL)
        self.serviceManager = service
        self.plistPath = service.plist.path
        self.skillStore = SkillStore(home: home, source: skillSourceURL)

        refreshLocalInventory()
    }

    // MARK: - Navigation

    func selectTab(_ tab: ControlCenterTab) {
        let previous = selectedTab
        guard previous != tab else { return }
        selectedTab = tab
        banner = nil
        if previous == .curtain {
            curtainFeedback = nil
        } else if previous == .security {
            passwordFeedback = nil
        }
        if tab == .overview || tab == .service {
            pruneExpiredAuditRecords()
            Task { await refreshAuditRecordsIfStale() }
        }
    }

    // MARK: - Computed Status Properties

    var setup: SetupStatus? { status?.setup }

    var isCredentialStored: Bool {
        setup?.credentialStored ?? localCredentialStored
    }

    var missingRequirements: [String] {
        guard let setup else { return [] }
        var items: [String] = []
        if !setup.accessibilityGranted { items.append("辅助功能") }
        if !setup.screenRecordingGranted { items.append("屏幕录制") }
        if !setup.credentialStored { items.append("Mac 登录密码") }
        return items
    }

    var completedSetupCount: Int {
        guard let setup else { return isCredentialStored ? 1 : 0 }
        return [setup.accessibilityGranted, setup.screenRecordingGranted, setup.credentialStored]
            .filter { $0 }.count
    }

    var isSetupReady: Bool {
        isDaemonOnline && setup?.missing.isEmpty == true
    }

    var activeLeases: [ActiveLeaseDTO] {
        status?.activeLeases ?? []
    }

    var installedSkillCount: Int {
        skills.filter { $0.state == .installed }.count
    }

    var hasOutdatedSkills: Bool {
        skills.contains { $0.state == .outdated }
    }

    var hasModifiedSkills: Bool {
        skills.contains { $0.state == .modified }
    }

    var canManageLocalService: Bool {
        socketPath == IPCConstants.defaultSocketPath(environment: [:])
    }

    var pidText: String {
        daemonPID.map(String.init) ?? "未运行"
    }

    var auditLogCommand: String {
        "/usr/bin/log show --last 1h --style compact --predicate 'subsystem == \"net.lesir.gms\" AND category == \"leases\"'"
    }

    var friendlyUptime: String {
        guard isDaemonOnline else {
            return hasCheckedDaemon ? "未运行" : "连接中…"
        }
        guard let startedAt = daemonStartedAt else { return "运行中" }
        let elapsed = max(0, Int(now.timeIntervalSince(startedAt)))
        let days = elapsed / 86_400
        let hours = (elapsed % 86_400) / 3600
        let minutes = (elapsed % 3600) / 60
        if days > 0 { return "已运行 \(days) 天 \(hours) 小时" }
        if hours > 0 { return "已运行 \(hours) 小时 \(minutes) 分钟" }
        if minutes > 0 { return "已运行 \(minutes) 分钟" }
        return "刚刚启动"
    }

    var detailedUptime: String {
        guard isDaemonOnline, let startedAt = daemonStartedAt else { return "未运行" }
        let elapsed = max(0, Int(now.timeIntervalSince(startedAt)))
        let days = elapsed / 86_400
        let hours = (elapsed % 86_400) / 3600
        let minutes = (elapsed % 3600) / 60
        let seconds = elapsed % 60
        if days > 0 { return "\(days) 天 \(hours) 小时 \(minutes) 分" }
        if hours > 0 { return "\(hours) 小时 \(minutes) 分" }
        if minutes > 0 { return "\(minutes) 分 \(seconds) 秒" }
        return "\(seconds) 秒"
    }

    var phaseBadgeText: String {
        guard hasCheckedDaemon else { return "连接中" }
        guard isDaemonOnline else { return "服务未运行" }
        switch phase {
        case .idle:
            return isSetupReady ? "已就绪" : "待配置"
        case .unlocking:
            return "正在准备虚拟屏"
        case .active:
            let count = activeLeases.count
            return count > 0 ? "\(count) 项任务进行中" : "桌面使用中"
        case .locking:
            return "正在收起并锁屏"
        }
    }

    var heroHeadline: String {
        guard hasCheckedDaemon else {
            return "正在连接 GMS 后台服务…"
        }
        guard isDaemonOnline else {
            return "GMS 后台服务未运行"
        }
        switch phase {
        case .active:
            let count = max(1, activeLeases.count)
            return "AI 助手正在使用共享虚拟屏（\(count) 项任务）"
        case .unlocking:
            return "正在为你准备共享虚拟屏…"
        case .locking:
            return "正在收起虚拟屏并锁定屏幕…"
        case .idle:
            if !missingRequirements.isEmpty {
                return "还差 \(missingRequirements.count) 项本机配置即可启用"
            }
            return "本机已就绪，可随时响应 AI 远程桌面请求"
        }
    }

    var heroSubtitle: String {
        guard hasCheckedDaemon else {
            return "正在读取后台服务与本机桌面状态…"
        }
        guard isDaemonOnline else {
            return "后台服务当前已停止，AI 助手暂时无法申请这台 Mac 的共享桌面。点击右侧「启动后台服务」即可在后台静默运行。"
        }
        switch phase {
        case .active, .unlocking:
            return "物理显示器已开启黑屏保护。在主屏移动鼠标或按键可唤出解锁面板，输入 Mac 登录密码后会立即停止所有远程任务对本机桌面的操作。"
        case .locking:
            return "全部任务已结束，桌面即将恢复锁屏保护。"
        case .idle:
            if !missingRequirements.isEmpty {
                return "待完成：\(missingRequirements.joined(separator: "、"))。完成后 AI 即可自动解锁并进入共享虚拟屏。"
            }
            return "AI 发起任务时会先解锁本机，随后开启屏幕黑屏保护并在独立虚拟屏中工作。"
        }
    }

    var stopServiceConfirmationMessage: String {
        if launchAgentInstalled {
            return "后台服务将停止响应 AI 桌面申请；开机自启配置会保留，下次登录 Mac 时自动启动，你也可以随时在此重新启动。"
        }
        return "后台服务将停止响应 AI 桌面申请；当前未开启开机自启，如需使用请在此手动启动或运行 gms-cli service start。"
    }

    var restartServiceConfirmationMessage: String {
        "将重新启动静默常驻的 GMS 后台服务以重新加载系统权限，本控制中心窗口会保持打开，不会丢失正在编辑的内容。"
    }

    var disableAutostartConfirmationMessage: String {
        "将关闭开机自动启动并停止当前后台服务。应用本体、Mac 登录密码副本、自定义黑屏文案和已安装的指南文件都会保留。"
    }

    // MARK: - Curtain Copy Computed Properties

    var currentCurtainDraft: CurtainDraft {
        CurtainDraft(
            primaryTitle: draftPrimaryTitle,
            primarySubtitle: draftPrimarySubtitle,
            secondaryMessage: draftSecondaryMessage
        )
    }

    var previewCurtainCopy: PrivacyCurtainCopy {
        let candidate = PrivacyCurtainCopy(
            primaryTitle: draftPrimaryTitle,
            primarySubtitle: draftPrimarySubtitle,
            secondaryMessage: draftSecondaryMessage
        )
        return PrivacyCurtainCopy(
            primaryTitle: candidate.effectivePrimaryTitle,
            primarySubtitle: candidate.effectivePrimarySubtitle,
            secondaryMessage: candidate.effectiveSecondaryMessage
        )
    }

    var hasUnsavedCurtainChanges: Bool {
        previewCurtainCopy != savedCurtainCopy
    }

    var isCustomCurtainActive: Bool {
        !savedCurtainCopy.isDefault
    }

    var isDraftEqualToDefault: Bool {
        previewCurtainCopy == .default
    }

    var canUndoCurtainStep: Bool {
        !curtainUndoStack.isEmpty
    }

    var matchingCurtainPresetID: String? {
        PrivacyCurtainCopy.presets.first(where: { $0.copy == previewCurtainCopy })?.id
    }

    // MARK: - Polling & Lifecycle

    func startLiveUpdates() {
        now = Date()
        syncCurtainDraftFromStoreIfClean()
        Task {
            await refresh(forceDesktopProbe: true)
            await loadRecentAuditRecords()
        }

        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.now = Date()
                self.pruneExpiredAuditRecords()
                let interval: TimeInterval = (self.isDaemonOnline && self.activeLeases.isEmpty && self.isSetupReady) ? 5.0 : 2.0
                if self.now.timeIntervalSince(self.lastDesktopRefresh) >= interval {
                    await self.refresh(forceDesktopProbe: false)
                }
                if (self.selectedTab == .overview || self.selectedTab == .service),
                   self.now.timeIntervalSince(self.lastAuditRefresh) >= 30.0 {
                    await self.loadRecentAuditRecords()
                }
            }
        }
    }

    func stopLiveUpdates() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        banner = nil
        curtainFeedback = nil
        passwordFeedback = nil
        clearSensitiveState()
    }

    func clearSensitiveState() {
        passwordInput = ""
    }

    func refresh(forceDesktopProbe: Bool = true) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        refreshLocalInventory()

        let client = ipcClient
        let store = credentialStore
        let outcome: Result<DaemonIPCResult, Error> = await Task.detached(priority: .userInitiated) {
            do {
                return .success(try client.send(.status()))
            } catch {
                return .failure(error)
            }
        }.value

        hasCheckedDaemon = true
        lastDesktopRefresh = Date()
        now = lastDesktopRefresh

        switch outcome {
        case let .success(result):
            if case let .status(payload) = result.response {
                let leaseChanged = activeLeases.count != payload.activeLeases.count
                isDaemonOnline = true
                status = payload
                daemonPID = result.peerPID
                daemonStartedAt = result.peerStartedAt
                phase = payload.activeLeases.isEmpty ? .idle : .active
                if let stored = payload.setup?.credentialStored {
                    localCredentialStored = stored
                }
                if leaseChanged {
                    Task { await loadRecentAuditRecords() }
                }
            }
        case .failure:
            isDaemonOnline = false
            status = nil
            daemonPID = nil
            daemonStartedAt = nil
            phase = .idle
            let stored = await Task.detached(priority: .utility) {
                store.hasStoredPassword()
            }.value
            localCredentialStored = stored
        }

        if forceDesktopProbe {
            refreshLocalInventory()
        }
    }

    func refreshLocalInventory() {
        skills = SkillTarget.allCases.map(skillStore.info)
        launchAgentInstalled = serviceManager.installedDaemon != nil
        launchAgentLoaded = serviceManager.isLoaded
    }

    // MARK: - Recent 1h AI Usage Audit Loader

    func pruneExpiredAuditRecords() {
        let cutoff = now.addingTimeInterval(-3600)
        let beforeCount = recentAuditRecords.count
        recentAuditRecords.removeAll { $0.timestamp < cutoff }
        if recentAuditRecords.count != beforeCount {
            recentAuditTotalCount = max(recentAuditRecords.count, recentAuditTotalCount - (beforeCount - recentAuditRecords.count))
        }
    }

    func refreshAuditRecordsIfStale() async {
        pruneExpiredAuditRecords()
        if now.timeIntervalSince(lastAuditRefresh) >= 15.0 {
            await loadRecentAuditRecords()
        }
    }

    func loadRecentAuditRecords() async {
        guard !isLoadingAuditRecords else { return }
        isLoadingAuditRecords = true
        auditLoadError = nil
        defer { isLoadingAuditRecords = false }

        let limit = Self.recentAuditDisplayLimit
        let result: Result<AuditQueryPayload, Error> = await Task.detached(priority: .utility) {
            Self.queryRecentAuditRecords(limit: limit)
        }.value

        lastAuditRefresh = Date()
        switch result {
        case let .success(payload):
            recentAuditRecords = payload.records
            recentAuditTotalCount = payload.totalCount
            pruneExpiredAuditRecords()
        case let .failure(error):
            auditLoadError = "暂无法读取近期使用记录：\(friendlyErrorMessage(error))"
        }
    }

    private nonisolated static func queryRecentAuditRecords(limit: Int) -> Result<AuditQueryPayload, Error> {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        proc.arguments = [
            "show", "--last", "1h", "--style", "ndjson",
            "--predicate", #"subsystem == "net.lesir.gms" AND category == "leases" AND process == "GMSDaemon""#
        ]
        proc.standardInput = FileHandle.nullDevice
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        do {
            try proc.run()
        } catch {
            return .failure(error)
        }

        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            let errText = String(decoding: errPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(ManagementError(errText.isEmpty ? "系统日志查询返回状态 \(proc.terminationStatus)" : errText))
        }

        let text = String(decoding: data, as: UTF8.self)
        let now = Date()
        let cutoff = now.addingTimeInterval(-3600)
        var parsed: [LeaseAuditRecord] = []
        var lineIndex = 0

        for line in text.split(separator: "\n") {
            lineIndex += 1
            guard let jsonData = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
                  let message = obj["eventMessage"] as? String,
                  let timestampString = obj["timestamp"] as? String else {
                continue
            }

            let eventDate = parseLogTimestamp(timestampString) ?? now
            guard eventDate >= cutoff else { continue }
            let shortTime = extractShortTime(from: timestampString)

            if message.hasPrefix("acquire requested ") {
                let (rawTask, rawAgent) = parseRawTaskAndAgent(from: message, tailMarker: " watchPid=")
                parsed.append(makeAuditRecord(
                    id: "\(timestampString)-\(lineIndex)",
                    timestamp: eventDate,
                    timeText: shortTime,
                    rawTask: rawTask,
                    rawAgent: rawAgent,
                    outcome: .requested
                ))
            } else if message.hasPrefix("acquire granted ") {
                let (rawTask, rawAgent) = parseRawTaskAndAgent(from: message, tailMarker: " lease=")
                let record = makeAuditRecord(
                    id: "\(timestampString)-\(lineIndex)",
                    timestamp: eventDate,
                    timeText: shortTime,
                    rawTask: rawTask,
                    rawAgent: rawAgent,
                    outcome: .granted
                )
                replaceMatchingPendingRequest(in: &parsed, with: record)
            } else if message.hasPrefix("acquire failed ") {
                let (rawTask, rawAgent) = parseRawTaskAndAgent(from: message, tailMarker: " code=")
                let code = extractSuffix(from: message, marker: " code=") ?? "未知原因"
                let record = makeAuditRecord(
                    id: "\(timestampString)-\(lineIndex)",
                    timestamp: eventDate,
                    timeText: shortTime,
                    rawTask: rawTask,
                    rawAgent: rawAgent,
                    outcome: .failed(friendlyErrorCode(code))
                )
                replaceMatchingPendingRequest(in: &parsed, with: record)
            }
        }

        let total = parsed.count
        let recent = Array(parsed.reversed().prefix(limit))
        return .success(AuditQueryPayload(records: recent, totalCount: total))
    }

    private nonisolated static func replaceMatchingPendingRequest(
        in list: inout [LeaseAuditRecord],
        with resolved: LeaseAuditRecord
    ) {
        if let idx = list.lastIndex(where: {
            $0.outcome == .requested
                && $0.rawTooltip == resolved.rawTooltip
                && abs(resolved.timestamp.timeIntervalSince($0.timestamp)) <= 30
        }) {
            list[idx] = resolved
        } else {
            list.append(resolved)
        }
    }

    private nonisolated static func makeAuditRecord(
        id: String,
        timestamp: Date,
        timeText: String,
        rawTask: String,
        rawAgent: String,
        outcome: LeaseAuditRecord.Outcome
    ) -> LeaseAuditRecord {
        let displayTask = formatDisplayTaskName(rawTask)
        let displayAgent = formatDisplayAgentName(rawAgent)
        let tooltip = "任务：\(rawTask == "-" ? "未命名" : rawTask) · 来源：\(rawAgent == "-" ? "未提供" : rawAgent)"
        return LeaseAuditRecord(
            id: id,
            timestamp: timestamp,
            timeText: timeText,
            taskName: displayTask,
            agentId: displayAgent,
            rawTooltip: tooltip,
            outcome: outcome
        )
    }

    nonisolated static func formatDisplayTaskName(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty, raw != "-" else { return "未命名桌面任务" }
        if raw.hasPrefix("桌面任务（PID ") && raw.hasSuffix("）") {
            return "未命名桌面任务"
        }
        return raw
    }

    nonisolated static func formatDisplayAgentName(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty, raw != "-" else { return "未提供助手名称" }
        if raw.contains("（PID ") && raw.hasSuffix("）") {
            return "未提供助手名称"
        }
        return raw
    }

    private nonisolated static func parseLogTimestamp(_ timestamp: String) -> Date? {
        let fractional = DateFormatter()
        fractional.locale = Locale(identifier: "en_US_POSIX")
        fractional.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSSSSZ"
        if let date = fractional.date(from: timestamp) {
            return date
        }
        let whole = DateFormatter()
        whole.locale = Locale(identifier: "en_US_POSIX")
        whole.dateFormat = "yyyy-MM-dd HH:mm:ssZ"
        return whole.date(from: timestamp)
    }

    private nonisolated static func extractShortTime(from timestamp: String) -> String {
        let parts = timestamp.split(separator: " ")
        guard parts.count >= 2 else { return timestamp }
        return String(parts[1].prefix(5))
    }

    private nonisolated static func parseRawTaskAndAgent(from message: String, tailMarker: String) -> (String, String) {
        guard let taskRange = message.range(of: "task="),
              let agentRange = message.range(of: " agent=", range: taskRange.upperBound..<message.endIndex) else {
            return ("-", "-")
        }
        let task = String(message[taskRange.upperBound..<agentRange.lowerBound])
        let endBound = message.range(of: tailMarker, range: agentRange.upperBound..<message.endIndex)?.lowerBound
            ?? message.endIndex
        let agent = String(message[agentRange.upperBound..<endBound])
        return (task, agent)
    }

    private nonisolated static func extractSuffix(from message: String, marker: String) -> String? {
        guard let range = message.range(of: marker) else { return nil }
        return String(message[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private nonisolated static func friendlyErrorCode(_ code: String) -> String {
        switch code {
        case "ERR_PERMISSION_DENIED": "缺少权限或密码"
        case "ERR_NOT_ON_CONSOLE": "当前账号未在桌面"
        case "REVOKED_BY_LOCAL_USER": "本机已接管"
        case "ERR_UNLOCK_FAILED": "自动解锁失败"
        case "ERR_INVALID_REQUEST": "请求无效或达上限"
        default: code
        }
    }

    // MARK: - Privacy Curtain Copy Actions (Unified Save Semantics + Multi-Step Undo)

    private func pushCurtainUndoSnapshot(_ snapshot: CurtainDraft) {
        guard curtainUndoStack.last != snapshot else { return }
        curtainUndoStack.append(snapshot)
        if curtainUndoStack.count > 40 {
            curtainUndoStack.removeFirst(curtainUndoStack.count - 40)
        }
    }

    private func setCurtainDraftProgrammatically(_ draft: CurtainDraft) {
        isProgrammaticCurtainUpdate = true
        draftPrimaryTitle = draft.primaryTitle
        draftPrimarySubtitle = draft.primarySubtitle
        draftSecondaryMessage = draft.secondaryMessage
        lastEditedCurtainField = nil
        lastCurtainEditDate = .distantPast
        Task { @MainActor [weak self] in
            self?.isProgrammaticCurtainUpdate = false
        }
    }

    private static func isSingleCharacterTypingStep(from old: String, to new: String) -> Bool {
        let oldChars = Array(old)
        let newChars = Array(new)
        guard abs(oldChars.count - newChars.count) == 1 else { return false }
        let shorter = oldChars.count < newChars.count ? oldChars : newChars
        let longer = oldChars.count < newChars.count ? newChars : oldChars
        var prefix = 0
        while prefix < shorter.count && shorter[prefix] == longer[prefix] {
            prefix += 1
        }
        var suffix = 0
        while suffix < (shorter.count - prefix)
            && shorter[shorter.count - 1 - suffix] == longer[longer.count - 1 - suffix] {
            suffix += 1
        }
        return prefix + suffix >= shorter.count
    }

    func syncCurtainDraftFromStoreIfClean() {
        let latest = curtainCopyStore.load()
        if !hasUnsavedCurtainChanges {
            savedCurtainCopy = latest
            setCurtainDraftProgrammatically(CurtainDraft(copy: latest))
        } else {
            savedCurtainCopy = latest
        }
    }

    func handleUserCurtainTextChange(field: CurtainEditableField, oldValue: String, newValue: String) {
        guard !isProgrammaticCurtainUpdate else { return }

        let editNow = Date()
        let isSingleStep = Self.isSingleCharacterTypingStep(from: oldValue, to: newValue)
        let shouldRecordUndo = lastEditedCurtainField != field
            || !isSingleStep
            || editNow.timeIntervalSince(lastCurtainEditDate) >= 1.5
        if shouldRecordUndo {
            var prior = currentCurtainDraft
            switch field {
            case .primaryTitle: prior.primaryTitle = oldValue
            case .primarySubtitle: prior.primarySubtitle = oldValue
            case .secondaryMessage: prior.secondaryMessage = oldValue
            }
            pushCurtainUndoSnapshot(prior)
        }
        lastEditedCurtainField = field
        lastCurtainEditDate = editNow

        let hadLineBreak = newValue.contains("\n") || newValue.contains("\r")
        let sanitized: String
        if hadLineBreak {
            if newValue.count == oldValue.count + 1,
               (newValue.filter { $0 == "\n" || $0 == "\r" }.count == 1) {
                sanitized = newValue.replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: "\r", with: "")
            } else {
                sanitized = newValue
                    .replacingOccurrences(of: "\r\n", with: " ")
                    .replacingOccurrences(of: "\n", with: " ")
                    .replacingOccurrences(of: "\r", with: " ")
            }
        } else {
            sanitized = newValue
        }

        if sanitized.count > field.limit {
            let clamped = String(sanitized.prefix(field.limit))
            isProgrammaticCurtainUpdate = true
            switch field {
            case .primaryTitle: draftPrimaryTitle = clamped
            case .primarySubtitle: draftPrimarySubtitle = clamped
            case .secondaryMessage: draftSecondaryMessage = clamped
            }
            curtainFeedback = FeedbackBanner(
                tone: .warning,
                message: "「\(field.label)」最多支持 \(field.limit) 字，超出部分已自动截断。"
            )
            Task { @MainActor [weak self] in
                self?.isProgrammaticCurtainUpdate = false
            }
        } else if sanitized != newValue {
            isProgrammaticCurtainUpdate = true
            switch field {
            case .primaryTitle: draftPrimaryTitle = sanitized
            case .primarySubtitle: draftPrimarySubtitle = sanitized
            case .secondaryMessage: draftSecondaryMessage = sanitized
            }
            if hadLineBreak && sanitized != oldValue {
                curtainFeedback = FeedbackBanner(
                    tone: .info,
                    message: "黑屏文案为单段自动折行，已将换行转为空格。"
                )
            }
            Task { @MainActor [weak self] in
                self?.isProgrammaticCurtainUpdate = false
            }
        } else if curtainFeedback != nil {
            curtainFeedback = nil
        }
    }

    func applyCurtainPreset(_ preset: PrivacyCurtainCopy.Preset) {
        let target = CurtainDraft(copy: preset.copy)
        if target != currentCurtainDraft {
            pushCurtainUndoSnapshot(currentCurtainDraft)
            setCurtainDraftProgrammatically(target)
        }
        if hasUnsavedCurtainChanges {
            curtainFeedback = FeedbackBanner(
                tone: .info,
                message: "已载入「\(preset.name)」草稿，点击「保存文案」（⌘S）后生效。"
            )
        } else {
            curtainFeedback = FeedbackBanner(
                tone: .info,
                message: "当前内容与已保存的「\(preset.name)」一致。"
            )
        }
    }

    func fillDefaultCurtainDraft() {
        let target = CurtainDraft(copy: .default)
        if target != currentCurtainDraft {
            pushCurtainUndoSnapshot(currentCurtainDraft)
            setCurtainDraftProgrammatically(target)
        }
        if hasUnsavedCurtainChanges {
            curtainFeedback = FeedbackBanner(
                tone: .info,
                message: "已填入默认文案草稿，点击「保存文案」（⌘S）后写入生效，或点「撤销上一步」取消。"
            )
        } else {
            curtainFeedback = FeedbackBanner(
                tone: .info,
                message: "已恢复为系统默认黑屏文案。"
            )
        }
    }

    func undoCurtainStep() {
        guard let previous = curtainUndoStack.popLast() else { return }
        setCurtainDraftProgrammatically(previous)
        curtainFeedback = FeedbackBanner(tone: .info, message: "已撤销上一步修改。")
    }

    func discardUnsavedCurtainChanges(clearHistory: Bool = false) {
        let target = CurtainDraft(copy: savedCurtainCopy)
        if clearHistory {
            curtainUndoStack.removeAll()
            curtainFeedback = nil
            setCurtainDraftProgrammatically(target)
            return
        }
        guard target != currentCurtainDraft else { return }
        pushCurtainUndoSnapshot(currentCurtainDraft)
        setCurtainDraftProgrammatically(target)
        curtainFeedback = FeedbackBanner(tone: .info, message: "已还原为上次保存的黑屏文案。")
    }

    func saveCurtainCopy() {
        let candidate = previewCurtainCopy
        let saved: PrivacyCurtainCopy
        if candidate.isDefault {
            saved = curtainCopyStore.reset()
        } else {
            saved = curtainCopyStore.save(candidate)
        }
        savedCurtainCopy = saved
        setCurtainDraftProgrammatically(CurtainDraft(copy: saved))
        onCurtainCopyUpdated()
        curtainFeedback = FeedbackBanner(
            tone: .success,
            message: saved.isDefault
                ? "已保存为默认黑屏文案，下次 AI 开启共享桌面时生效。"
                : "自定义黑屏文案已保存，下次 AI 开启共享桌面时生效。"
        )
    }

    // MARK: - Permissions & Password

    func requestPermission(_ command: IPCCommand) async {
        let name = command == .requestAccessibility ? "辅助功能" : "屏幕录制"
        let settingsPane = command == .requestAccessibility ? "Privacy_Accessibility" : "Privacy_ScreenCapture"

        guard isDaemonOnline else {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + settingsPane) {
                NSWorkspace.shared.open(url)
            }
            banner = FeedbackBanner(
                tone: .info,
                message: "已打开系统设置「\(name)」。后台服务当前未运行，请前往「后台服务」启动后验证授权状态。"
            )
            return
        }

        let client = ipcClient
        let outcome: Result<DaemonIPCResult, Error> = await Task.detached(priority: .userInitiated) {
            do {
                return .success(try client.send(IPCRequest(command: command)))
            } catch {
                return .failure(error)
            }
        }.value

        switch outcome {
        case let .success(result):
            switch result.response {
            case let .status(payload):
                status = payload
                let granted = command == .requestAccessibility
                    ? payload.setup?.accessibilityGranted == true
                    : payload.setup?.screenRecordingGranted == true
                if granted {
                    banner = FeedbackBanner(tone: .success, message: "「\(name)」权限已开启。")
                } else if launchAgentInstalled {
                    banner = FeedbackBanner(
                        tone: .info,
                        message: "已在系统设置中打开「\(name)」。打开 GMS 开关后若状态未刷新，点击「重启后台服务」即可生效。"
                    )
                } else {
                    banner = FeedbackBanner(
                        tone: .info,
                        message: "已在系统设置中打开「\(name)」。打开 GMS 开关后若状态未刷新，请前往「后台服务」重启服务。"
                    )
                }
            case let .error(error):
                banner = FeedbackBanner(tone: .warning, message: friendlyErrorMessage(error.message))
            default:
                break
            }
        case let .failure(error):
            banner = FeedbackBanner(tone: .warning, message: friendlyErrorMessage(error))
        }
    }

    func savePassword() async {
        let candidate = passwordInput
        guard !candidate.isEmpty else {
            passwordFeedback = FeedbackBanner(tone: .warning, message: "请输入这台 Mac 的登录密码。")
            return
        }
        guard candidate.utf8.count <= 1024 else {
            passwordFeedback = FeedbackBanner(tone: .warning, message: "输入内容过长，请检查后重新输入。")
            return
        }

        passwordInput = ""
        isSavingPassword = true
        passwordFeedback = nil
        defer { isSavingPassword = false }

        let store = credentialStore
        let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
            do {
                try store.saveVerifiedPassword(candidate)
                return .success(())
            } catch {
                return .failure(error)
            }
        }.value

        switch result {
        case .success:
            localCredentialStored = true
            passwordFeedback = FeedbackBanner(
                tone: .success,
                message: "验证通过，已更新 GMS 保存在本机系统钥匙串中的登录密码副本。"
            )
            await refresh(forceDesktopProbe: true)
        case let .failure(error):
            passwordFeedback = FeedbackBanner(tone: .error, message: friendlyErrorMessage(error))
        }
    }

    func deletePassword() async {
        isDeletingPassword = true
        passwordFeedback = nil
        defer { isDeletingPassword = false }

        let store = credentialStore
        let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
            do {
                try store.deletePassword()
                return .success(())
            } catch {
                return .failure(error)
            }
        }.value

        switch result {
        case .success:
            localCredentialStored = false
            passwordFeedback = FeedbackBanner(tone: .info, message: "已移除 GMS 保存的 Mac 登录密码副本。")
            await refresh(forceDesktopProbe: true)
        case let .failure(error):
            passwordFeedback = FeedbackBanner(tone: .error, message: friendlyErrorMessage(error))
        }
    }

    // MARK: - Skill Management

    func installOrUpdateSkill(_ target: SkillTarget) {
        busySkillTarget = target
        defer { busySkillTarget = nil }

        do {
            let before = skillStore.info(target)
            _ = try skillStore.install(target)
            refreshLocalInventory()
            let verb = before.state == .outdated ? "更新" : "安装"
            banner = FeedbackBanner(
                tone: .success,
                message: "已为 \(target.name) \(verb)桌面使用指南。请新建或重启该 AI 对话使其生效。"
            )
        } catch {
            banner = FeedbackBanner(tone: .error, message: friendlyErrorMessage(error))
        }
    }

    func uninstallSkill(_ target: SkillTarget) {
        busySkillTarget = target
        defer { busySkillTarget = nil }

        do {
            let before = skillStore.info(target)
            try skillStore.uninstall(target)
            refreshLocalInventory()
            let detail = before.linked
                ? "已取消接入 \(target.name)（你的原始共享文件夹已保留）。"
                : "已移除 \(target.name) 的桌面使用指南文件。"
            banner = FeedbackBanner(tone: .info, message: detail)
        } catch {
            banner = FeedbackBanner(tone: .error, message: friendlyErrorMessage(error))
        }
    }

    func syncOutdatedSkills() {
        isSyncingSkills = true
        defer { isSyncingSkills = false }

        var updatedCount = 0
        var failedMessages: [String] = []
        for target in SkillTarget.allCases where skillStore.info(target).state == .outdated {
            do {
                _ = try skillStore.install(target)
                updatedCount += 1
            } catch {
                failedMessages.append("\(target.name)：\(friendlyErrorMessage(error))")
            }
        }
        refreshLocalInventory()

        let modified = skills.filter { $0.state == .modified }.map(\.target.name)
        if !failedMessages.isEmpty {
            banner = FeedbackBanner(tone: .error, message: failedMessages.joined(separator: "；"))
        } else if !modified.isEmpty {
            banner = FeedbackBanner(
                tone: .warning,
                message: "已更新 \(updatedCount) 项旧版指南；保留了存在自定义改动的目录：\(modified.joined(separator: "、"))。"
            )
        } else if updatedCount == 0 {
            banner = FeedbackBanner(tone: .info, message: "所有已安装的 AI 助手指南均为最新版本。")
        } else {
            banner = FeedbackBanner(tone: .success, message: "已同步更新 \(updatedCount) 项 AI 助手指南。")
        }
    }

    // MARK: - Lease Controls

    func releaseLease(_ leaseId: String) async {
        releasingLeaseID = leaseId
        defer { releasingLeaseID = nil }

        let client = ipcClient
        let outcome: Result<DaemonIPCResult, Error> = await Task.detached(priority: .userInitiated) {
            do {
                return .success(try client.send(.release(leaseId: leaseId, force: false)))
            } catch {
                return .failure(error)
            }
        }.value

        switch outcome {
        case let .success(result):
            switch result.response {
            case let .release(releaseResult):
                if let remaining = releaseResult.remainingLeases, remaining > 0 {
                    banner = FeedbackBanner(tone: .info, message: "已结束该任务，还有 \(remaining) 项任务正在使用桌面。")
                } else {
                    banner = FeedbackBanner(tone: .success, message: "任务已全部结束，虚拟屏已收起。")
                }
            case let .error(error):
                banner = FeedbackBanner(tone: .error, message: friendlyErrorMessage(error.message))
            default:
                break
            }
        case let .failure(error):
            banner = FeedbackBanner(tone: .error, message: friendlyErrorMessage(error))
        }
        await refresh(forceDesktopProbe: true)
    }

    func forceReleaseAllLeases() async {
        isForcingRelease = true
        defer { isForcingRelease = false }

        let client = ipcClient
        let outcome: Result<DaemonIPCResult, Error> = await Task.detached(priority: .userInitiated) {
            do {
                return .success(try client.send(.release(leaseId: nil, force: true)))
            } catch {
                return .failure(error)
            }
        }.value

        switch outcome {
        case let .success(result):
            switch result.response {
            case .release:
                banner = FeedbackBanner(tone: .success, message: "已停止全部 AI 任务并锁定屏幕。")
            case let .error(error):
                banner = FeedbackBanner(tone: .error, message: friendlyErrorMessage(error.message))
            default:
                break
            }
        case let .failure(error):
            banner = FeedbackBanner(tone: .error, message: friendlyErrorMessage(error))
        }
        await refresh(forceDesktopProbe: true)
    }

    // MARK: - Headless Daemon & LaunchAgent Controls (Never Closes GUI Window)

    func startService() async {
        guard canManageLocalService else {
            banner = FeedbackBanner(tone: .warning, message: "当前使用自定义通信地址，请手动启动后台服务。")
            return
        }
        guard isBundledApp else {
            banner = FeedbackBanner(tone: .warning, message: "请先安装正式版 gms.app 到「应用程序」目录。")
            return
        }

        isBusyServiceAction = true
        defer { isBusyServiceAction = false }

        let home = homeURL
        let daemon = daemonBinaryURL
        let resources = resourcesURL
        let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
            let manager = ServiceManager(home: home, daemon: daemon, resources: resources)
            do {
                if manager.installedDaemon == nil {
                    try manager.register()
                }
                try manager.start()
                return .success(())
            } catch {
                return .failure(error)
            }
        }.value

        switch result {
        case .success:
            await waitForDaemon(online: true, previousPID: nil)
            refreshLocalInventory()
            if isDaemonOnline {
                banner = FeedbackBanner(tone: .success, message: "GMS 后台服务已启动，将在后台静默运行。")
            } else {
                banner = FeedbackBanner(tone: .info, message: "已发送启动指令，请稍候片刻或点击刷新查看状态。")
            }
        case let .failure(error):
            banner = FeedbackBanner(tone: .error, message: friendlyErrorMessage(error))
        }
    }

    func enableAutostart() async {
        guard canManageLocalService else {
            banner = FeedbackBanner(tone: .warning, message: "当前使用自定义通信地址，暂不支持切换本机开机自启。")
            return
        }
        guard isBundledApp else {
            banner = FeedbackBanner(tone: .warning, message: "请先安装正式版 gms.app 到「应用程序」目录。")
            return
        }

        isBusyServiceAction = true
        defer { isBusyServiceAction = false }

        let home = homeURL
        let daemon = daemonBinaryURL
        let resources = resourcesURL
        let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
            let manager = ServiceManager(home: home, daemon: daemon, resources: resources)
            do {
                try manager.register()
                if !manager.isLoaded {
                    try manager.start()
                }
                return .success(())
            } catch {
                return .failure(error)
            }
        }.value

        switch result {
        case .success:
            await waitForDaemon(online: true, previousPID: nil)
            refreshLocalInventory()
            banner = FeedbackBanner(tone: .success, message: "已开启开机自启，后台服务已就绪并在下次登录 Mac 时自动运行。")
        case let .failure(error):
            banner = FeedbackBanner(tone: .error, message: friendlyErrorMessage(error))
        }
    }

    func disableAutostart() async {
        guard canManageLocalService else {
            banner = FeedbackBanner(tone: .warning, message: "当前使用自定义通信地址，暂不支持切换本机开机自启。")
            return
        }

        isBusyServiceAction = true
        defer { isBusyServiceAction = false }

        if let rejection = await prepareDaemonForMaintenanceIfOnline() {
            banner = FeedbackBanner(tone: .warning, message: rejection)
            return
        }

        let home = homeURL
        let daemon = daemonBinaryURL
        let resources = resourcesURL
        let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
            let manager = ServiceManager(home: home, daemon: daemon, resources: resources)
            do {
                try manager.unregisterSelf(prepare: {})
                return .success(())
            } catch {
                return .failure(error)
            }
        }.value

        switch result {
        case .success:
            await waitForDaemon(online: false, previousPID: daemonPID)
            refreshLocalInventory()
            banner = FeedbackBanner(tone: .info, message: "已停用开机自启并停止后台服务。")
        case let .failure(error):
            banner = FeedbackBanner(tone: .error, message: friendlyErrorMessage(error))
        }
    }

    func restartService() async {
        guard canManageLocalService else {
            banner = FeedbackBanner(tone: .warning, message: "当前使用自定义通信地址，请手动重启进程。")
            return
        }

        isBusyServiceAction = true
        defer { isBusyServiceAction = false }

        if let rejection = await prepareDaemonForMaintenanceIfOnline() {
            banner = FeedbackBanner(tone: .warning, message: rejection)
            return
        }

        let oldPID = daemonPID
        let home = homeURL
        let daemon = daemonBinaryURL
        let resources = resourcesURL
        let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
            let manager = ServiceManager(home: home, daemon: daemon, resources: resources)
            do {
                try manager.restartSelf(prepare: {})
                return .success(())
            } catch {
                return .failure(error)
            }
        }.value

        switch result {
        case .success:
            await waitForDaemon(online: true, previousPID: oldPID)
            refreshLocalInventory()
            if isDaemonOnline {
                banner = FeedbackBanner(tone: .success, message: "后台服务已重启，权限与状态已重新加载。")
            } else {
                banner = FeedbackBanner(tone: .info, message: "正在重新启动后台服务，请稍后刷新查看。")
            }
        case let .failure(error):
            banner = FeedbackBanner(tone: .error, message: friendlyErrorMessage(error))
        }
    }

    func stopService() async {
        guard canManageLocalService else {
            banner = FeedbackBanner(tone: .warning, message: "当前使用自定义通信地址，暂不支持通过此按钮停止。")
            return
        }

        isBusyServiceAction = true
        defer { isBusyServiceAction = false }

        if let rejection = await prepareDaemonForMaintenanceIfOnline() {
            banner = FeedbackBanner(tone: .warning, message: rejection)
            return
        }

        let home = homeURL
        let daemon = daemonBinaryURL
        let resources = resourcesURL
        let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
            let manager = ServiceManager(home: home, daemon: daemon, resources: resources)
            do {
                if manager.isLoaded {
                    try manager.stop(prepare: {})
                }
                return .success(())
            } catch {
                return .failure(error)
            }
        }.value

        switch result {
        case .success:
            await waitForDaemon(online: false, previousPID: daemonPID)
            refreshLocalInventory()
            banner = FeedbackBanner(tone: .info, message: "后台服务已暂时停止；需要时可随时在此重新启动。")
        case let .failure(error):
            banner = FeedbackBanner(tone: .error, message: friendlyErrorMessage(error))
        }
    }

    private func prepareDaemonForMaintenanceIfOnline() async -> String? {
        guard isDaemonOnline else { return nil }
        let client = ipcClient
        let outcome: Result<DaemonIPCResult, Error> = await Task.detached(priority: .userInitiated) {
            do {
                return .success(try client.send(IPCRequest(command: .prepareStop)))
            } catch {
                return .failure(error)
            }
        }.value

        switch outcome {
        case let .success(result):
            if !result.response.isOK {
                return friendlyErrorMessage(result.response.errorMessage ?? "当前仍有任务在使用桌面，请稍后再试。")
            }
            return nil
        case let .failure(error):
            if let ipcErr = error as? DaemonIPCError, ipcErr.isOffline {
                return nil
            }
            return friendlyErrorMessage(error)
        }
    }

    private func waitForDaemon(online expectedOnline: Bool, previousPID: Int32?) async {
        for _ in 0..<15 {
            try? await Task.sleep(for: .milliseconds(200))
            await refresh(forceDesktopProbe: false)
            if expectedOnline {
                if isDaemonOnline && (previousPID == nil || daemonPID != previousPID) {
                    break
                }
            } else if !isDaemonOnline {
                break
            }
        }
    }

    // MARK: - Error Sanitization (Never Leak CLI Commands into GUI)

    func friendlyErrorMessage(_ error: Error) -> String {
        friendlyErrorMessage(error.localizedDescription)
    }

    func friendlyErrorMessage(_ raw: String) -> String {
        if raw.contains("gms-cli install") {
            return "尚未开启本机开机自启服务，请前往「后台服务」点击「开启开机自启」。"
        }
        if raw.contains("gms-cli password") {
            if raw.contains("取消了系统钥匙串授权") {
                return "你取消了系统钥匙串授权，密码尚未保存。请重新点击保存并在系统弹窗中允许。"
            }
            if raw.contains("已损坏") {
                return "钥匙串中保存的 Mac 登录密码副本已损坏，请在此重新输入并保存。"
            }
            if raw.contains("尚未保存") {
                return "尚未保存本机 Mac 登录密码副本，请在此输入并保存。"
            }
            return "请在此页面重新输入并保存你的 Mac 登录密码副本。"
        }
        if raw.contains("gms-cli setup") {
            return "还有必需的本机配置未完成，请前往「权限与密码」逐项完成。"
        }
        return raw
    }

    // MARK: - Formatting & Utilities

    func remainingText(for date: Date) -> (text: String, urgent: Bool) {
        let seconds = Int(ceil(date.timeIntervalSince(now)))
        if seconds <= 0 { return ("即将结束", true) }
        if seconds < 60 { return ("剩余 \(seconds) 秒", true) }
        return ("剩余 \(seconds / 60) 分 \(seconds % 60) 秒", false)
    }

    func captureDescription(_ state: WindowCaptureState) -> String {
        switch state {
        case .available: "正常可读"
        case .screenLocked: "锁屏中"
        case .offConsole: "未在桌面"
        case .permissionRequired: "需录屏权限"
        case .noWindows: "暂无窗口"
        case .unavailable: "暂不可读"
        case .unknown: "检测中"
        }
    }

    func abbreviate(_ path: String) -> String {
        (path as NSString).abbreviatingWithTildeInPath
    }

    func copyToPasteboard(_ text: String, label: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        banner = FeedbackBanner(tone: .info, message: "已复制\(label)。")
    }

    func revealInFinder(_ path: String, emptyHint: String? = nil) {
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: url.path) else {
            banner = FeedbackBanner(
                tone: .info,
                message: emptyHint ?? "目录尚不存在：\(abbreviate(path))"
            )
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// Distinguishes missing file, unreadable attributes, and 0-byte empty file honestly without inferring health or readability.
    func openLogFile(_ path: String, label: String) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: path) else {
            banner = FeedbackBanner(tone: .info, message: "尚未生成\(label)文件（暂无写入）。")
            return
        }
        guard let attrs = try? fm.attributesOfItem(atPath: path),
              let size = attrs[.size] as? NSNumber else {
            banner = FeedbackBanner(tone: .warning, message: "无法读取\(label)文件信息，请检查访问权限。")
            return
        }
        guard size.int64Value > 0 else {
            banner = FeedbackBanner(tone: .info, message: "\(label)当前为空文件（0 字节，暂无记录）。")
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        let sizeText = ByteCountFormatter.string(fromByteCount: size.int64Value, countStyle: .file)
        banner = FeedbackBanner(tone: .info, message: "已在访达中选中\(label)文件（\(sizeText)）。")
    }
}
