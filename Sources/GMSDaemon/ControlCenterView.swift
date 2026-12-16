import AppKit
import GMSDaemonCore
import GMSManagement
import SharedProtocol
import SwiftUI

struct ControlCenterRootView: View {
    @ObservedObject var model: ControlCenterModel
    @Namespace private var sidebarSelectionNS
    @State private var hoveredTab: ControlCenterTab?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
                .opacity(colorScheme == .dark ? 0.5 : 0.7)
            detailCanvas
        }
        .frame(minWidth: 860, idealWidth: 920, minHeight: 590, idealHeight: 640)
        .ignoresSafeArea(.all, edges: .top)
    }

    // MARK: - Native Vibrancy Sidebar

    private var sidebar: some View {
        ZStack(alignment: .topLeading) {
            SidebarVisualEffect()

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 11) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 44, height: 44)
                        .padding(-4) // Account for the system icon's transparent margins.
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("GMS")
                            .font(.system(size: 15.5, weight: .bold, design: .rounded))
                        Text("共享桌面控制中心")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 40)
                .padding(.bottom, 20)

                VStack(spacing: 4) {
                    ForEach(ControlCenterTab.allCases) { tab in
                        sidebarRow(for: tab)
                    }
                }
                .padding(.horizontal, 10)

                Spacer(minLength: 16)

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        BreathingStatusDot(color: sidebarStatusColor, size: 7)
                        Text(sidebarStatusTitle)
                            .font(.system(size: 12, weight: .medium))
                    }
                    Text("v\(IPCConstants.version) · \(model.friendlyUptime)")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.04))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.06), lineWidth: 1)
                )
                .padding(.horizontal, 12)
                .padding(.bottom, 14)
            }
        }
        .frame(width: 214)
    }

    private var sidebarStatusTitle: String {
        guard model.hasCheckedDaemon else { return "正在连接服务…" }
        guard model.isDaemonOnline else { return "后台服务未运行" }
        return model.phase == .active ? "AI 正在使用桌面" : "后台服务运行中"
    }

    private var sidebarStatusColor: Color {
        if !model.hasCheckedDaemon {
            return .secondary
        }
        if !model.isDaemonOnline {
            return .orange
        }
        if model.phase == .active || model.phase == .unlocking {
            return .blue
        }
        if model.setup != nil && !model.isSetupReady {
            return .orange
        }
        return .green
    }

    private func sidebarRow(for tab: ControlCenterTab) -> some View {
        let isSelected = model.selectedTab == tab
        let isHovered = hoveredTab == tab

        return Button {
            if reduceMotion {
                model.selectTab(tab)
            } else {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                    model.selectTab(tab)
                }
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: tab.symbolName)
                    .font(.system(size: 13.5, weight: isSelected ? .semibold : .medium))
                    .frame(width: 18)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)

                Text(tab.title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(0.84))

                Spacer(minLength: 4)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8.5)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.accentColor.opacity(colorScheme == .dark ? 0.20 : 0.14))
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(Color.accentColor.opacity(0.28), lineWidth: 1)
                        )
                        .matchedGeometryEffect(id: "sidebarActivePill", in: sidebarSelectionNS)
                } else if isHovered {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.05))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if reduceMotion {
                hoveredTab = hovering ? tab : (hoveredTab == tab ? nil : hoveredTab)
            } else {
                withAnimation(.easeOut(duration: 0.14)) {
                    hoveredTab = hovering ? tab : (hoveredTab == tab ? nil : hoveredTab)
                }
            }
        }
    }

    // MARK: - Detail Canvas

    private var ambientTint: Color {
        if model.hasCheckedDaemon && !model.isDaemonOnline {
            return Color.orange
        }
        switch model.phase {
        case .active, .unlocking:
            return Color.blue
        case .locking:
            return Color.indigo
        case .idle:
            return (model.setup != nil && !model.isSetupReady) ? Color.orange : Color.teal
        }
    }

    private var detailCanvas: some View {
        ZStack(alignment: .topTrailing) {
            Color(nsColor: .windowBackgroundColor)

            RadialGradient(
                colors: [
                    ambientTint.opacity(colorScheme == .dark ? 0.14 : 0.09),
                    ambientTint.opacity(colorScheme == .dark ? 0.04 : 0.02),
                    Color.clear
                ],
                center: .topTrailing,
                startRadius: 20,
                endRadius: 420
            )
            .allowsHitTesting(false)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.45), value: model.phase)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.45), value: model.isSetupReady)

            VStack(spacing: 0) {
                if let banner = model.banner {
                    BannerRow(banner: banner) {
                        model.banner = nil
                    }
                    .padding(.horizontal, 26)
                    .padding(.top, 18)
                }

                ScrollView(.vertical, showsIndicators: true) {
                    Group {
                        switch model.selectedTab {
                        case .overview:
                            OverviewTabView(model: model)
                        case .curtain:
                            CurtainTabView(model: model)
                        case .security:
                            SecurityTabView(model: model)
                        case .skills:
                            SkillsTabView(model: model)
                        case .service:
                            ServiceTabView(model: model)
                        }
                    }
                    .id(model.selectedTab)
                    .transition(.opacity)
                    .padding(.horizontal, 26)
                    .padding(.top, model.banner == nil ? 24 : 12)
                    .padding(.bottom, 22)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: model.selectedTab)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Tab 1: Overview

private struct OverviewTabView: View {
    @ObservedObject var model: ControlCenterModel
    @State private var confirmForceRelease = false

    private var heroTone: StatusPill.Tone {
        if !model.hasCheckedDaemon { return .muted }
        if !model.isDaemonOnline { return .warning }
        switch model.phase {
        case .active, .unlocking: return .accent
        case .locking: return .muted
        case .idle: return (model.setup != nil && !model.isSetupReady) ? .warning : .good
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            SectionHeader(
                title: "状态总览",
                subtitle: "查看这台 Mac 的共享桌面就绪度与近期 AI 使用动态"
            ) {
                Button {
                    Task {
                        await model.refresh(forceDesktopProbe: true)
                        await model.loadRecentAuditRecords()
                    }
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
                .buttonStyle(GMSButtonStyle(variant: .secondary, size: .compact))
                .disabled(model.isRefreshing || model.isLoadingAuditRecords)
            }

            // Hero Status Card
            ElevatedCard(highlightTone: heroTone) {
                HStack(alignment: .center, spacing: 14) {
                    ZStack {
                        Circle()
                            .fill(heroIconColor.opacity(0.16))
                            .frame(width: 44, height: 44)
                        Image(systemName: heroIconName)
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(heroIconColor)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(model.heroHeadline)
                                .font(.system(size: 15, weight: .semibold))
                            if model.isDaemonOnline && (model.phase != .idle || !model.isSetupReady) {
                                StatusPill(text: model.phaseBadgeText, tone: heroTone, compact: true)
                            }
                        }
                        Text(model.heroSubtitle)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 10)

                    if model.hasCheckedDaemon && !model.isDaemonOnline {
                        Button("启动后台服务") {
                            Task { await model.startService() }
                        }
                        .buttonStyle(GMSButtonStyle(variant: .primary))
                        .disabled(model.isBusyServiceAction || !model.canManageLocalService)
                    } else if !model.missingRequirements.isEmpty {
                        Button("立即配置") {
                            model.selectTab(.security)
                        }
                        .buttonStyle(GMSButtonStyle(variant: .primary))
                    }
                }
            }

            // 4-Column Desktop Telemetry Strip
            let fallbackText = (model.hasCheckedDaemon && !model.isDaemonOnline) ? "未连接" : "检测中"
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4),
                spacing: 10
            ) {
                CompactMetricCard(
                    icon: model.status?.screenLocked == true ? "lock.fill" : "lock.open.fill",
                    title: "屏幕状态",
                    value: model.status?.screenLocked.map { $0 ? "已锁屏" : "已解锁" } ?? fallbackText,
                    tone: model.status?.screenLocked == false ? .good : .muted
                )
                CompactMetricCard(
                    icon: "person.crop.circle.badge.checkmark",
                    title: "账号会话",
                    value: model.status?.sessionOnConsole.map { $0 ? "已登录当前账号" : "未在当前桌面" } ?? fallbackText,
                    tone: model.status == nil ? .muted : (model.status?.sessionOnConsole == true ? .good : .warning)
                )
                CompactMetricCard(
                    icon: "sun.max.fill",
                    title: "显示器",
                    value: model.status?.displaysAsleep.map { $0 ? "已息屏" : "亮屏中" } ?? fallbackText,
                    tone: model.status?.displaysAsleep == false ? .good : .muted
                )
                CompactMetricCard(
                    icon: "macwindow.on.rectangle",
                    title: "窗口画面",
                    value: model.status.map { model.captureDescription($0.windowCaptureState) } ?? fallbackText,
                    tone: model.status == nil ? .muted : (model.status?.windowCaptureState == .available ? .good : .warning)
                )
            }

            // Active Tasks OR Recent 1h AI Usage Activity
            ElevatedCard {
                VStack(alignment: .leading, spacing: 11) {
                    if !model.activeLeases.isEmpty || model.phase != .idle {
                        activeTasksSection
                    } else {
                        idleAndRecentActivitySection
                    }
                }
            }

            // Quick-Jump Configuration Strip
            ElevatedCard {
                HStack(spacing: 8) {
                    Text("配置速览")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.trailing, 2)

                    QuickJumpChip(label: "辅助功能", ok: model.setup?.accessibilityGranted == true) {
                        model.selectTab(.security)
                    }
                    QuickJumpChip(label: "屏幕录制", ok: model.setup?.screenRecordingGranted == true) {
                        model.selectTab(.security)
                    }
                    QuickJumpChip(label: "Mac 登录密码", ok: model.isCredentialStored) {
                        model.selectTab(.security)
                    }
                    QuickJumpChip(
                        label: "AI 指南 (\(model.installedSkillCount))",
                        ok: model.installedSkillCount > 0,
                        neutralWhenOff: true
                    ) {
                        model.selectTab(.skills)
                    }

                    Spacer(minLength: 0)

                    Button {
                        model.selectTab(.service)
                    } label: {
                        HStack(spacing: 4) {
                            Text(model.launchAgentInstalled ? "开机自启已开启" : "未开启自启")
                                .font(.system(size: 11.5))
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9.5, weight: .semibold))
                        }
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .alert("停止全部 AI 任务并锁屏？", isPresented: $confirmForceRelease) {
            Button("取消", role: .cancel) {}
            Button("全部停止并锁屏", role: .destructive) {
                Task { await model.forceReleaseAllLeases() }
            }
        } message: {
            Text("将立即结束所有正在进行的 AI 桌面任务，收起虚拟屏并锁定你的 Mac。")
        }
    }

    @ViewBuilder
    private var activeTasksSection: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text("正在进行的 AI 任务")
                        .font(.system(size: 13.5, weight: .semibold))
                    StatusPill(text: "进行中 \(model.activeLeases.count)", tone: .accent, compact: true)
                }
                if let first = model.activeLeases.first {
                    Text("共享虚拟屏 #\(first.virtualDisplayId)（\(first.bounds.width) × \(first.bounds.height)）· 与当前 Mac 账号共用文件与窗口")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button(role: .destructive) {
                confirmForceRelease = true
            } label: {
                Label("全部停止并锁屏", systemImage: "lock.slash")
            }
            .buttonStyle(GMSButtonStyle(variant: .destructive, size: .compact))
            .disabled(model.isForcingRelease)
        }

        Divider()

        VStack(spacing: 8) {
            ForEach(model.activeLeases, id: \.leaseId) { lease in
                leaseRow(lease)
            }
        }
    }

    @ViewBuilder
    private var idleAndRecentActivitySection: some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                Circle()
                    .fill(Color.primary.opacity(0.06))
                    .frame(width: 34, height: 34)
                Image(systemName: "moon.zzz")
                    .font(.system(size: 14.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("当前空闲 · 没有 AI 正在操作这台 Mac")
                    .font(.system(size: 13.5, weight: .semibold))
                Text("AI 发起任务时会先解锁本机，随后开启屏幕黑屏保护并关闭本窗口；在主屏移动鼠标或按键可唤出解锁面板，输入 Mac 登录密码后即可接管。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                QuickShortcutButton(
                    title: "黑屏文案",
                    icon: "moon.stars.fill",
                    tint: Color(red: 0.56, green: 0.52, blue: 0.98)
                ) {
                    model.selectTab(.curtain)
                }

                QuickShortcutButton(
                    title: "AI 助手接入",
                    icon: "wand.and.stars",
                    tint: Color(red: 0.24, green: 0.66, blue: 0.98)
                ) {
                    model.selectTab(.skills)
                }
            }
        }

        Divider()

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(overviewAuditHeaderTitle)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if model.isLoadingAuditRecords {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Button("查看最近记录") {
                        model.selectTab(.service)
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.accentColor)
                }
            }

            if let error = model.auditLoadError {
                Text(error)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            } else if model.recentAuditRecords.isEmpty {
                Text("近 1 小时内未查到新的桌面申请记录。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 6) {
                    ForEach(model.recentAuditRecords.prefix(3)) { record in
                        AuditRecordRow(record: record)
                    }
                }
            }
        }
    }

    private var overviewAuditHeaderTitle: String {
        if model.recentAuditTotalCount > 3 {
            return "近 1 小时申请记录（共 \(model.recentAuditTotalCount) 条，显示最近 3 条）"
        }
        if model.recentAuditTotalCount > 0 {
            return "近 1 小时申请记录（共 \(model.recentAuditTotalCount) 条）"
        }
        return "近 1 小时申请记录"
    }

    private var heroIconName: String {
        if !model.hasCheckedDaemon { return "ellipsis.circle" }
        if !model.isDaemonOnline { return "pause.circle.fill" }
        switch model.phase {
        case .active: return "sparkles.tv"
        case .unlocking: return "lock.open.display"
        case .locking: return "lock.display"
        case .idle:
            return !model.missingRequirements.isEmpty ? "exclamationmark.shield" : "checkmark.shield.fill"
        }
    }

    private var heroIconColor: Color {
        switch heroTone {
        case .good: .green
        case .warning: .orange
        case .error: .red
        case .accent: .blue
        case .muted: .secondary
        }
    }

    private func leaseRow(_ lease: ActiveLeaseDTO) -> some View {
        let remaining = model.remainingText(for: lease.expiresAt)
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    AgentBadge(name: ControlCenterModel.formatDisplayAgentName(lease.agentId))
                    Text(ControlCenterModel.formatDisplayTaskName(lease.taskName))
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    StatusPill(text: remaining.text, tone: remaining.urgent ? .warning : .good, compact: true)
                }
                HStack(spacing: 12) {
                    if let pid = lease.watchPid {
                        Label("进程 \(String(pid))", systemImage: "terminal")
                    }
                    Button {
                        model.copyToPasteboard(lease.leaseId, label: "任务编号")
                    } label: {
                        Label("复制编号", systemImage: "doc.on.doc")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
                }
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            }

            Spacer()

            Button("停止此任务") {
                Task { await model.releaseLease(lease.leaseId) }
            }
            .buttonStyle(GMSButtonStyle(variant: .secondary, size: .compact))
            .disabled(model.releasingLeaseID == lease.leaseId || model.isForcingRelease)
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
    }
}

// MARK: - Tab 2: Customizable Black-Screen Copy

private struct CurtainTabView: View {
    @ObservedObject var model: ControlCenterModel
    @FocusState private var focusedField: CurtainEditableField?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let primarySlate = Color(
        red: PrivacyCurtainPalette.primaryRGB.red,
        green: PrivacyCurtainPalette.primaryRGB.green,
        blue: PrivacyCurtainPalette.primaryRGB.blue
    )
    private static let subtitleSlate = Color(
        red: PrivacyCurtainPalette.subtitleRGB.red,
        green: PrivacyCurtainPalette.subtitleRGB.green,
        blue: PrivacyCurtainPalette.subtitleRGB.blue
    )
    private static let secondarySlate = Color(
        red: PrivacyCurtainPalette.secondaryRGB.red,
        green: PrivacyCurtainPalette.secondaryRGB.green,
        blue: PrivacyCurtainPalette.secondaryRGB.blue
    )

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeader(
                title: "黑屏文案",
                subtitle: "自定义 AI 工作时物理显示器黑屏上显示的文字，保存后下次黑屏生效",
                badge: model.hasUnsavedCurtainChanges ? ("未保存", .warning) : nil
            ) {
                Button("恢复默认") {
                    model.fillDefaultCurtainDraft()
                }
                .buttonStyle(GMSButtonStyle(variant: .secondary))
                .disabled(model.isDraftEqualToDefault)
                .help("将默认文案填入下方草稿，点击「保存文案」后生效")

                Button("保存文案") {
                    model.saveCurtainCopy()
                }
                .buttonStyle(GMSButtonStyle(variant: .primary))
                .keyboardShortcut("s", modifiers: .command)
                .disabled(!model.hasUnsavedCurtainChanges)
            }

            // Live Display Preview (faithful to PrivacyCurtainOverlayView — zero ellipsis truncation)
            ElevatedCard {
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        HStack(spacing: 6) {
                            Image(systemName: "eye.fill")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                            Text("实时黑屏效果预览")
                                .font(.system(size: 12.5, weight: .semibold))
                        }

                        Spacer()

                        Picker("预览模式", selection: $model.curtainPreviewMode) {
                            ForEach(CurtainPreviewMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 224)
                        .controlSize(.small)
                    }

                    let previewHeight: CGFloat = model.curtainPreviewMode == .unlock ? 228 : 162
                    ScrollView(.vertical, showsIndicators: true) {
                        previewScreenContent
                            .padding(.horizontal, 22)
                            .padding(.vertical, 12)
                            .frame(maxWidth: .infinity, minHeight: previewHeight)
                    }
                    .frame(height: previewHeight)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.black)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.22), Color.white.opacity(0.07)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 2
                            )
                    )
                    .shadow(color: Color.black.opacity(0.35), radius: 12, y: 4)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: model.curtainPreviewMode)

                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.shield")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        Text("接管后果提醒固定展示；示意图供校对文案与配色，实际黑屏按屏幕尺寸自适应折行。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        Text("低眩光护眼配色")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                    }
                }
            }

            // Style Presets + Multi-line Form Editor
            ElevatedCard {
                VStack(alignment: .leading, spacing: 11) {
                    HStack(spacing: 8) {
                        Text("快捷风格")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)

                        ForEach(PrivacyCurtainCopy.presets) { preset in
                            let selected = model.matchingCurtainPresetID == preset.id
                            Button {
                                model.applyCurtainPreset(preset)
                            } label: {
                                HStack(spacing: 5) {
                                    if selected {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 9.5, weight: .bold))
                                    }
                                    Text(preset.name)
                                        .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4.5)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(selected ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.06))
                                )
                                .overlay(
                                    Capsule(style: .continuous)
                                        .strokeBorder(
                                            selected ? Color.accentColor.opacity(0.45) : Color.clear,
                                            lineWidth: 1
                                        )
                                )
                                .foregroundStyle(selected ? Color.accentColor : Color.primary)
                            }
                            .buttonStyle(.plain)
                            .help(preset.description)
                        }

                        Spacer()

                        if model.canUndoCurtainStep {
                            Button("撤销上一步") {
                                model.undoCurtainStep()
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .help("撤销上一步文案修改（⌘Z）")
                        }

                        if model.hasUnsavedCurtainChanges {
                            Button("还原已保存") {
                                model.discardUnsavedCurtainChanges()
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.accentColor)
                        }
                    }

                    Divider()

                    curtainField(
                        field: .primaryTitle,
                        placeholder: PrivacyCurtainCopy.defaultPrimaryTitle,
                        text: $model.draftPrimaryTitle,
                        lineRange: 1...3
                    )

                    curtainField(
                        field: .primarySubtitle,
                        placeholder: PrivacyCurtainCopy.defaultPrimarySubtitle,
                        text: $model.draftPrimarySubtitle,
                        lineRange: 1...4
                    )

                    curtainField(
                        field: .secondaryMessage,
                        placeholder: PrivacyCurtainCopy.defaultSecondaryMessage,
                        text: $model.draftSecondaryMessage,
                        lineRange: 1...3
                    )

                    Text("输入内容为单段自动折行（不支持手动换行）；输入框留空时自动显示默认文案。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)

                    if let feedback = model.curtainFeedback {
                        BannerRow(banner: feedback) {
                            model.curtainFeedback = nil
                        }
                    }
                }
            }
        }
        .onChange(of: focusedField) { _, newField in
            guard let newField else { return }
            switch newField {
            case .secondaryMessage:
                if model.curtainPreviewMode != .secondary {
                    model.curtainPreviewMode = .secondary
                }
            case .primaryTitle, .primarySubtitle:
                if model.curtainPreviewMode == .secondary {
                    model.curtainPreviewMode = .primary
                }
            }
        }
    }

    @ViewBuilder
    private var previewScreenContent: some View {
        let preview = model.previewCurtainCopy
        switch model.curtainPreviewMode {
        case .primary:
            VStack(spacing: 7) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(Self.primarySlate)

                Text(preview.effectivePrimaryTitle)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Self.primarySlate)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                Text(preview.effectivePrimarySubtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(Self.subtitleSlate)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                fixedTakeoverPreviewPill
                    .padding(.top, 2)
            }
            .frame(maxWidth: 520)

        case .unlock:
            VStack(spacing: 8) {
                VStack(spacing: 4) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Self.primarySlate)

                    Text(preview.effectivePrimaryTitle)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Self.primarySlate)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)

                    Text(preview.effectivePrimarySubtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Self.subtitleSlate)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)

                    fixedTakeoverPreviewPill
                        .padding(.top, 1)
                }
                .frame(maxWidth: 520)

                VStack(spacing: 6) {
                    HStack {
                        Text("输入 Mac 登录密码后按回车确认")
                            .font(.system(size: 10))
                            .foregroundStyle(Self.subtitleSlate)
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .frame(width: 280, height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.white.opacity(0.09))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(Color.white.opacity(0.35), lineWidth: 1)
                    )

                    Text("输入密码后按回车确认 · Delete 删字 · Esc 清空 · 连续输错 3 次将立即锁定屏幕")
                        .font(.system(size: 9.5))
                        .foregroundStyle(Self.subtitleSlate.opacity(0.9))
                        .multilineTextAlignment(.center)
                }
                .padding(9)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.white.opacity(0.04))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Self.primarySlate.opacity(0.28), lineWidth: 1)
                )
            }

        case .secondary:
            VStack(spacing: 7) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(Self.secondarySlate)

                Text(preview.effectiveSecondaryMessage)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Self.secondarySlate)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                Text(PrivacyCurtainCopy.fixedSecondaryTakeoverNotice)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Self.secondarySlate.opacity(0.92))
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: 480)
        }
    }

    private var fixedTakeoverPreviewPill: some View {
        HStack(spacing: 5) {
            Image(systemName: "exclamationmark.shield")
                .font(.system(size: 9.5, weight: .medium))
            Text(PrivacyCurtainCopy.fixedTakeoverNotice)
                .font(.system(size: 10, weight: .medium))
        }
        .foregroundStyle(Self.subtitleSlate)
        .padding(.horizontal, 9)
        .padding(.vertical, 3)
        .background(
            Capsule(style: .continuous)
                .fill(Color.white.opacity(0.06))
        )
        .overlay(
            Capsule(style: .continuous)
                .stroke(Self.subtitleSlate.opacity(0.28), lineWidth: 1)
        )
    }

    private func curtainField(
        field: CurtainEditableField,
        placeholder: String,
        text: Binding<String>,
        lineRange: ClosedRange<Int>
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(field.label)
                    .font(.system(size: 12, weight: .medium))
                if text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("已留空 · 将显示默认文案")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                }
                Spacer()
                Text("\(text.wrappedValue.count) / \(field.limit)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(text.wrappedValue.count >= field.limit ? Color.orange : Color.secondary)
            }

            let isFocused = focusedField == field
            TextField(placeholder, text: text, axis: .vertical)
                .lineLimit(lineRange)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .focused($focusedField, equals: field)
                .accessibilityLabel(field.label)
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color(nsColor: .textBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(
                            isFocused ? Color.accentColor.opacity(0.85) : Color.primary.opacity(0.16),
                            lineWidth: isFocused ? 1.5 : 1
                        )
                )
                .contentShape(Rectangle())
                .onTapGesture {
                    focusedField = field
                }
                .onChange(of: text.wrappedValue) { oldValue, newValue in
                    model.handleUserCurtainTextChange(field: field, oldValue: oldValue, newValue: newValue)
                }
        }
    }
}

// MARK: - Tab 3: Permissions & Password

private struct SecurityTabView: View {
    @ObservedObject var model: ControlCenterModel
    @State private var confirmDeletePassword = false
    @State private var confirmRestartFromSecurity = false
    @FocusState private var isPasswordFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            SectionHeader(
                title: "权限与密码",
                subtitle: "完成这三项本机授权后，GMS 即可按需自动解锁并保护你的屏幕"
            ) {
                StatusPill(
                    text: model.isSetupReady ? "3 / 3 已就绪" : "已完成 \(model.completedSetupCount) / 3",
                    tone: model.isSetupReady ? .good : .warning
                )
            }

            // System Privacy Permissions
            ElevatedCard {
                VStack(alignment: .leading, spacing: 13) {
                    HStack {
                        Text("macOS 系统授权")
                            .font(.system(size: 13.5, weight: .semibold))
                        Spacer()
                        Button {
                            Task { await model.refresh(forceDesktopProbe: true) }
                        } label: {
                            Label("重新检查", systemImage: "arrow.clockwise")
                                .font(.system(size: 12))
                        }
                        .buttonStyle(.borderless)
                    }

                    Divider()

                    permissionRow(
                        icon: "hand.raised.fill",
                        title: "辅助功能",
                        detail: "用于远程任务自动解锁屏幕、移动应用窗口，并在屏幕黑屏保护期间拦截本地误触。",
                        granted: model.setup?.accessibilityGranted == true,
                        command: .requestAccessibility,
                        settingsPane: "Privacy_Accessibility"
                    )

                    Divider()

                    permissionRow(
                        icon: "rectangle.dashed.badge.record",
                        title: "屏幕录制",
                        detail: "控制中心打开时会定期做 16×16 微型采样检查窗口能否读取，检查用小图不会保留或上传（不持续录屏）；AI 任务可按需将共享虚拟屏截图保存至本机。",
                        granted: model.setup?.screenRecordingGranted == true,
                        command: .requestScreenRecording,
                        settingsPane: "Privacy_ScreenCapture"
                    )

                    if model.hasCheckedDaemon && !model.isDaemonOnline {
                        HStack(spacing: 10) {
                            Image(systemName: "pause.circle.fill")
                                .foregroundStyle(.orange)
                            Text("后台服务当前未运行，暂无法实时检测系统授权状态。启动后台服务后即可自动核验。")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("启动后台服务") {
                                Task { await model.startService() }
                            }
                            .buttonStyle(GMSButtonStyle(variant: .primary, size: .compact))
                            .disabled(model.isBusyServiceAction || !model.canManageLocalService)
                        }
                        .padding(10)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.orange.opacity(0.09))
                        )
                    } else if model.setup?.accessibilityGranted == false || model.setup?.screenRecordingGranted == false {
                        HStack(spacing: 10) {
                            Image(systemName: "info.circle.fill")
                                .foregroundStyle(.orange)
                            if model.launchAgentInstalled {
                                Text("在系统设置中打开 GMS 开关后，若状态未立即变更，点右侧「重启后台服务」即可生效。")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button("重启后台服务") {
                                    confirmRestartFromSecurity = true
                                }
                                .buttonStyle(GMSButtonStyle(variant: .secondary, size: .compact))
                                .disabled(model.isBusyServiceAction || !model.canManageLocalService || !model.activeLeases.isEmpty)
                            } else {
                                Text("在系统设置中打开 GMS 开关后，若状态未立即变更，请前往「后台服务」开启开机自启或重启后台服务。")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button("前往后台服务") {
                                    model.selectTab(.service)
                                }
                                .buttonStyle(GMSButtonStyle(variant: .secondary, size: .compact))
                            }
                        }
                        .padding(10)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.orange.opacity(0.09))
                        )
                    }
                }
            }

            // Local Mac Login Password
            ElevatedCard {
                VStack(alignment: .leading, spacing: 13) {
                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Mac 登录密码")
                                .font(.system(size: 13.5, weight: .semibold))
                            Text("当前 Mac 账号：\(model.accountName) · 仅保存密码副本供自动解锁，不修改系统密码")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        StatusPill(
                            text: model.isCredentialStored ? "已加密保存" : "尚未设置",
                            tone: model.isCredentialStored ? .good : .warning
                        )
                    }

                    Divider()

                    Text("锁屏状态下，GMS 会先用你的 Mac 登录密码（不是 Apple ID 密码）唤醒并解锁本机，随后立即覆盖黑屏保护并开启共享虚拟屏。密码验证后仅加密存于系统「钥匙串」中，绝不上传网络。")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 10) {
                        SecureField(
                            model.isCredentialStored ? "输入当前 Mac 登录密码以更新 GMS 副本" : "输入这台 Mac 的登录密码",
                            text: $model.passwordInput
                        )
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .focused($isPasswordFocused)
                        .onSubmit {
                            Task { await model.savePassword() }
                        }
                        .disabled(model.isSavingPassword || model.isDeletingPassword)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color(nsColor: .textBackgroundColor))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(
                                    isPasswordFocused ? Color.accentColor.opacity(0.85) : Color.primary.opacity(0.16),
                                    lineWidth: isPasswordFocused ? 1.5 : 1
                                )
                        )
                        .contentShape(Rectangle())
                        .onTapGesture {
                            isPasswordFocused = true
                        }

                        Button {
                            Task { await model.savePassword() }
                        } label: {
                            if model.isSavingPassword {
                                ProgressView()
                                    .controlSize(.small)
                                    .frame(width: 84)
                            } else {
                                Text(model.isCredentialStored ? "验证并更新副本" : "验证并保存")
                            }
                        }
                        .buttonStyle(GMSButtonStyle(variant: .primary))
                        .disabled(model.passwordInput.isEmpty || model.isSavingPassword || model.isDeletingPassword)
                    }

                    if let feedback = model.passwordFeedback {
                        BannerRow(banner: feedback) {
                            model.passwordFeedback = nil
                        }
                    }

                    HStack {
                        Label("提交后立即离线校验并清空输入框，不记录任何明文日志。", systemImage: "lock.shield")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if model.isCredentialStored {
                            Button("移除已存副本", role: .destructive) {
                                confirmDeletePassword = true
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.red.opacity(0.85))
                            .disabled(model.isSavingPassword || model.isDeletingPassword)
                        }
                    }
                }
            }
        }
        .alert("移除 GMS 保存的 Mac 登录密码副本？", isPresented: $confirmDeletePassword) {
            Button("取消", role: .cancel) {}
            Button("确认移除", role: .destructive) {
                Task { await model.deletePassword() }
            }
        } message: {
            Text("不会修改你的 Mac 系统登录密码。但移除副本后，即使当前屏幕已解锁，GMS 也会拒绝空闲状态下新的 AI 桌面申请，直到重新录入。")
        }
        .alert("重启后台服务？", isPresented: $confirmRestartFromSecurity) {
            Button("取消", role: .cancel) {}
            Button("重启后台服务") {
                Task { await model.restartService() }
            }
        } message: {
            Text(model.restartServiceConfirmationMessage)
        }
    }

    private func permissionRow(
        icon: String,
        title: String,
        detail: String,
        granted: Bool,
        command: IPCCommand,
        settingsPane: String
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill((granted ? Color.green : Color.orange).opacity(0.13))
                    .frame(width: 34, height: 34)
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(granted ? Color.green : Color.orange)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                    StatusPill(text: granted ? "已开启" : "待开启", tone: granted ? .good : .warning, compact: true)
                }
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 10)

            if granted {
                Button("系统设置") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + settingsPane) {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(.borderless)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .help("在系统设置中查看此项授权")
            } else {
                Button("前往开启") {
                    Task { await model.requestPermission(command) }
                }
                .buttonStyle(GMSButtonStyle(variant: .primary, size: .compact))
            }
        }
    }
}

// MARK: - Tab 4: AI Assistant Integration

private struct SkillsTabView: View {
    @ObservedObject var model: ControlCenterModel
    @State private var targetToRemove: SkillInfo?
    @State private var showAdvancedDetails = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeader(
                title: "AI 助手接入",
                subtitle: "为你常用的 AI 工具安装桌面使用指南，安装后该 AI 就知道如何安全调用这台 Mac"
            ) {
                if model.hasOutdatedSkills {
                    Button {
                        model.syncOutdatedSkills()
                    } label: {
                        Label("全部更新", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .buttonStyle(GMSButtonStyle(variant: .primary, size: .compact))
                    .disabled(model.isSyncingSkills)
                }

                Button {
                    model.refreshLocalInventory()
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
                .buttonStyle(GMSButtonStyle(variant: .secondary, size: .compact))
            }

            // 4 Assistant Targets (clean human descriptions; raw paths tucked into Advanced)
            ElevatedCard {
                VStack(spacing: 0) {
                    ForEach(Array(model.skills.enumerated()), id: \.element.target.rawValue) { index, info in
                        if index > 0 {
                            Divider()
                                .padding(.vertical, 10)
                        }
                        skillRow(info)
                    }
                }
            }

            // Clear 3-Step Next Actions & Verification Guide
            ElevatedCard {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        Image(systemName: "lightbulb.fill")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.orange)
                        Text("安装后如何使用与验证")
                            .font(.system(size: 13, weight: .semibold))
                    }

                    HStack(alignment: .top, spacing: 10) {
                        GuideStepPill(
                            step: "1",
                            title: "选你常用的 AI",
                            detail: "点「安装指南」将写入说明、辅助脚本与校验文件，不会自动启动 AI。"
                        )
                        GuideStepPill(
                            step: "2",
                            title: "重启或新建对话",
                            detail: "显示「已安装指南」表示文件已就位；请新建或重启对话以加载新指南。"
                        )
                        GuideStepPill(
                            step: "3",
                            title: "一句话验证生效",
                            detail: "对 AI 说「帮我检查这台 Mac 的共享桌面状态」，看它能否查出结果。"
                        )
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }

            // Advanced Paths & Terminal Tools (collapsed by default)
            ElevatedCard {
                DisclosureGroup("高级设置：安装目录与命令行工具", isExpanded: $showAdvancedDetails) {
                    VStack(alignment: .leading, spacing: 9) {
                        Divider()
                            .padding(.top, 6)

                        ForEach(model.skills, id: \.target.rawValue) { info in
                            HStack(spacing: 8) {
                                Text(info.target.name)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .frame(width: 126, alignment: .leading)
                                Text(model.abbreviate(info.path))
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                if info.linked {
                                    StatusPill(text: "软链接", tone: .muted, compact: true)
                                }
                                Spacer(minLength: 6)
                                Button("复制") {
                                    model.copyToPasteboard(info.path, label: "\(info.target.name) 指南路径")
                                }
                                .buttonStyle(.borderless)
                                .font(.system(size: 11))
                                .foregroundStyle(Color.accentColor)

                                if info.state != .absent {
                                    Button("打开") {
                                        model.revealInFinder(info.path)
                                    }
                                    .buttonStyle(.borderless)
                                    .font(.system(size: 11))
                                    .foregroundStyle(Color.accentColor)
                                }
                            }
                        }

                        Divider()

                        HStack(spacing: 10) {
                            Text("本地自定义改动不会被自动覆盖；断开软链接时只会移除链接，保留你的原目录。")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                model.copyToPasteboard("gms-cli status", label: "终端自检命令")
                            } label: {
                                Label("复制终端自检命令", systemImage: "doc.on.doc")
                            }
                            .buttonStyle(GMSButtonStyle(variant: .secondary, size: .compact))
                        }
                    }
                }
                .font(.system(size: 12.5, weight: .medium))
            }
        }
        .alert(
            targetToRemove?.linked == true ? "取消接入此助手？" : "移除此助手的使用指南？",
            isPresented: Binding(
                get: { targetToRemove != nil },
                set: { if !$0 { targetToRemove = nil } }
            )
        ) {
            Button("取消", role: .cancel) { targetToRemove = nil }
            Button(targetToRemove?.linked == true ? "取消接入" : "确认移除", role: .destructive) {
                if let info = targetToRemove {
                    model.uninstallSkill(info.target)
                }
                targetToRemove = nil
            }
        } message: {
            if let info = targetToRemove {
                Text(
                    info.linked
                        ? "仅解除 \(info.target.name) 的目录引用，不会删除你的原始共享文件夹。"
                        : "将移除 \(info.target.name) 目录下由 GMS 安装的指南文件，其他自定义文件会保留。"
                )
            }
        }
    }

    private func skillRow(_ info: SkillInfo) -> some View {
        let isBusy = model.busySkillTarget == info.target || model.isSyncingSkills
        let meta = agentMeta(for: info.target)

        return HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(meta.color.opacity(0.14))
                    .frame(width: 34, height: 34)
                Image(systemName: meta.icon)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(meta.color)
            }

            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 7) {
                    Text(meta.displayName)
                        .font(.system(size: 13.5, weight: .semibold))
                    StatusPill(text: friendlySkillLabel(info.state), tone: tone(for: info.state), compact: true)
                }

                Text(info.state == .modified ? "检测到该目录存在自定义改动或链接异常，已自动保留，请展开下方高级信息查看。" : meta.description)
                    .font(.system(size: 11.5))
                    .foregroundStyle(info.state == .modified ? Color.orange : Color.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            switch info.state {
            case .absent:
                Button("安装指南") {
                    model.installOrUpdateSkill(info.target)
                }
                .buttonStyle(GMSButtonStyle(variant: .primary, size: .compact))
                .disabled(isBusy)
            case .outdated:
                HStack(spacing: 6) {
                    Button("更新") {
                        model.installOrUpdateSkill(info.target)
                    }
                    .buttonStyle(GMSButtonStyle(variant: .primary, size: .compact))
                    .disabled(isBusy)
                    Button("移除") {
                        targetToRemove = info
                    }
                    .buttonStyle(GMSButtonStyle(variant: .secondary, size: .compact))
                    .disabled(isBusy)
                }
            case .installed:
                Button("移除") {
                    targetToRemove = info
                }
                .buttonStyle(GMSButtonStyle(variant: .secondary, size: .compact))
                .disabled(isBusy)
            case .modified:
                Button("在访达查看") {
                    model.revealInFinder(info.path)
                }
                .buttonStyle(GMSButtonStyle(variant: .secondary, size: .compact))
                .disabled(isBusy)
            }
        }
    }

    private func friendlySkillLabel(_ state: SkillState) -> String {
        switch state {
        case .installed: "已安装指南"
        case .absent: "未安装"
        case .outdated: "可更新"
        case .modified: "发现本地修改"
        }
    }

    private func tone(for state: SkillState) -> StatusPill.Tone {
        switch state {
        case .installed: .good
        case .absent: .muted
        case .outdated, .modified: .warning
        }
    }

    private func agentMeta(for target: SkillTarget) -> (displayName: String, description: String, icon: String, color: Color) {
        switch target {
        case .gemini:
            ("Gemini / Antigravity", "适用于 Google Gemini CLI 与 Antigravity 桌面助手", "sparkles", Color.blue)
        case .codex:
            ("Codex", "适用于 OpenAI Codex 客户端与命令行助手", "terminal.fill", Color.teal)
        case .claude:
            ("Claude Code", "适用于 Anthropic Claude Code 编程与自动化助手", "bubble.left.and.text.bubble.right.fill", Color.orange)
        case .agents:
            ("其他通用 AI 助手", "适用于支持通用技能目录规范的其他 AI 工具", "square.grid.2x2.fill", Color.purple)
        }
    }
}

private struct GuideStepPill: View {
    let step: String
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(step)
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 18, height: 18)
                    .background(Circle().fill(Color.accentColor.opacity(0.15)))
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
            }
            Text(detail)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.primary.opacity(0.035))
        )
    }
}

// MARK: - Tab 5: Background Service & Usage Records

private struct ServiceTabView: View {
    @ObservedObject var model: ControlCenterModel
    @State private var confirmStopService = false
    @State private var confirmDisableAutostart = false
    @State private var confirmRestartService = false
    @State private var showTechDetails = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeader(
                title: "后台服务",
                subtitle: "管理静默常驻的 GMS 后台服务、开机自启与近期共享桌面申请记录"
            ) {
                StatusPill(
                    text: model.launchAgentInstalled ? "开机自启已开启" : "未开启自启",
                    tone: model.launchAgentInstalled ? .good : .warning
                )
            }

            // Compact 2-Column Service Overview Strip
            HStack(spacing: 10) {
                CompactMetricCard(
                    icon: model.isDaemonOnline ? "bolt.shield.fill" : "pause.circle.fill",
                    title: "运行状态",
                    value: model.isDaemonOnline ? "运行中 · \(model.friendlyUptime)" : (model.hasCheckedDaemon ? "未运行" : "连接中…"),
                    tone: model.isDaemonOnline ? .good : .warning
                )
                CompactMetricCard(
                    icon: model.launchAgentInstalled ? "checkmark.circle.fill" : "power.circle",
                    title: "登录自启",
                    value: model.launchAgentInstalled ? "已开启 · 下次登录自动运行" : "未开启 · 需手动启动服务",
                    tone: model.launchAgentInstalled ? .good : .warning
                )
            }

            // Service Controls
            ElevatedCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("服务控制")
                        .font(.system(size: 13.5, weight: .semibold))

                    HStack(spacing: 10) {
                        if !model.isDaemonOnline && model.hasCheckedDaemon {
                            Button {
                                Task { await model.startService() }
                            } label: {
                                Label("启动后台服务", systemImage: "play.circle.fill")
                            }
                            .buttonStyle(GMSButtonStyle(variant: .primary))
                            .disabled(model.isBusyServiceAction || !model.canManageLocalService)
                        } else {
                            Button {
                                confirmRestartService = true
                            } label: {
                                Label("重启后台服务", systemImage: "arrow.clockwise.circle.fill")
                            }
                            .buttonStyle(GMSButtonStyle(variant: .primary))
                            .disabled(model.isBusyServiceAction || !model.canManageLocalService || !model.launchAgentInstalled || !model.activeLeases.isEmpty)
                        }

                        if model.launchAgentInstalled {
                            Button {
                                confirmDisableAutostart = true
                            } label: {
                                Label("停用开机自启", systemImage: "power.circle")
                            }
                            .buttonStyle(GMSButtonStyle(variant: .secondary))
                            .disabled(model.isBusyServiceAction || !model.canManageLocalService || !model.activeLeases.isEmpty)
                        } else {
                            Button {
                                Task { await model.enableAutostart() }
                            } label: {
                                Label("开启开机自启", systemImage: "checkmark.circle")
                            }
                            .buttonStyle(GMSButtonStyle(variant: .secondary))
                            .disabled(model.isBusyServiceAction || !model.canManageLocalService)
                        }

                        Spacer()

                        if model.isDaemonOnline || model.launchAgentLoaded {
                            Button(role: .destructive) {
                                confirmStopService = true
                            } label: {
                                Label("暂时停止服务", systemImage: "stop.circle")
                            }
                            .buttonStyle(GMSButtonStyle(variant: .destructive))
                            .disabled(model.isBusyServiceAction || !model.canManageLocalService || !model.activeLeases.isEmpty)
                        }
                    }

                    Text(serviceControlHint)
                        .font(.system(size: 11.5))
                        .foregroundStyle(model.activeLeases.isEmpty ? Color.secondary : Color.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            // Direct In-App Recent 1h AI Usage Records
            ElevatedCard {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("近 1 小时桌面申请记录")
                                .font(.system(size: 13.5, weight: .semibold))
                            Text(serviceAuditSubtitle)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            Task { await model.loadRecentAuditRecords() }
                        } label: {
                            Label("刷新记录", systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(GMSButtonStyle(variant: .secondary, size: .compact))
                        .disabled(model.isLoadingAuditRecords)
                    }

                    Divider()

                    if model.isLoadingAuditRecords && model.recentAuditRecords.isEmpty {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("正在读取近 1 小时申请记录…")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    } else if let error = model.auditLoadError {
                        Text(error)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    } else if model.recentAuditRecords.isEmpty {
                        Text("近 1 小时内未查到新的桌面申请记录。")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 4)
                    } else {
                        VStack(spacing: 6) {
                            ForEach(model.recentAuditRecords) { record in
                                AuditRecordRow(record: record)
                            }
                        }
                    }
                }
            }

            // Collapsible Technical Details & Local Logs
            ElevatedCard {
                DisclosureGroup("高级技术详情与本地日志", isExpanded: $showTechDetails) {
                    VStack(alignment: .leading, spacing: 10) {
                        Divider()
                            .padding(.top, 6)

                        TechDetailRow(label: "应用版本", value: "v\(IPCConstants.version)  (\(IPCConstants.bundleIdentifier))")
                        TechDetailRow(
                            label: "进程状态",
                            value: model.isDaemonOnline
                                ? "运行中 · PID \(model.pidText) · 已运行 \(model.detailedUptime)"
                                : "未运行"
                        )
                        TechDetailRow(
                            label: "开机自启",
                            value: (model.launchAgentInstalled ? "已注册" : "未注册") + (model.launchAgentLoaded ? " · 运行中" : " · 未加载"),
                            actionTitle: model.launchAgentInstalled ? "查看配置文件" : nil
                        ) {
                            model.revealInFinder(model.plistPath)
                        }
                        TechDetailRow(
                            label: "通信地址",
                            value: model.abbreviate(model.socketPath),
                            monospaced: true,
                            actionTitle: "复制"
                        ) {
                            model.copyToPasteboard(model.socketPath, label: "通信路径")
                        }
                        TechDetailRow(
                            label: "命令行工具",
                            value: model.abbreviate(model.cliPath),
                            monospaced: true,
                            actionTitle: "复制"
                        ) {
                            model.copyToPasteboard(model.cliPath, label: "命令行路径")
                        }

                        Divider()

                        HStack(spacing: 8) {
                            Button {
                                model.openLogFile("/tmp/net.lesir.gms.out.log", label: "运行日志")
                            } label: {
                                Label("在访达中显示运行日志", systemImage: "doc.text")
                            }
                            .buttonStyle(GMSButtonStyle(variant: .secondary, size: .compact))

                            Button {
                                model.openLogFile("/tmp/net.lesir.gms.err.log", label: "错误日志")
                            } label: {
                                Label("在访达中显示错误日志", systemImage: "exclamationmark.bubble")
                            }
                            .buttonStyle(GMSButtonStyle(variant: .secondary, size: .compact))

                            Spacer()

                            Button {
                                model.copyToPasteboard(model.auditLogCommand, label: "终端日志查询命令")
                            } label: {
                                Label("复制终端查询命令", systemImage: "doc.on.doc")
                            }
                            .buttonStyle(GMSButtonStyle(variant: .secondary, size: .compact))
                        }
                    }
                }
                .font(.system(size: 12.5, weight: .medium))
            }
        }
        .alert("重启后台服务？", isPresented: $confirmRestartService) {
            Button("取消", role: .cancel) {}
            Button("重启后台服务") {
                Task { await model.restartService() }
            }
        } message: {
            Text(model.restartServiceConfirmationMessage)
        }
        .alert("停用开机自启并停止服务？", isPresented: $confirmDisableAutostart) {
            Button("取消", role: .cancel) {}
            Button("停用并停止", role: .destructive) {
                Task { await model.disableAutostart() }
            }
        } message: {
            Text(model.disableAutostartConfirmationMessage)
        }
        .alert("暂时停止 GMS 后台服务？", isPresented: $confirmStopService) {
            Button("取消", role: .cancel) {}
            Button("暂时停止服务", role: .destructive) {
                Task { await model.stopService() }
            }
        } message: {
            Text(model.stopServiceConfirmationMessage)
        }
    }

    private var serviceControlHint: String {
        if !model.activeLeases.isEmpty {
            return "当前有 \(model.activeLeases.count) 项 AI 任务正在使用桌面，为防止意外中断，重启与停服已暂时禁用。"
        }
        if !model.isDaemonOnline && model.hasCheckedDaemon {
            return "后台服务已停止；点击「启动后台服务」会在后台静默常驻，关闭本控制中心窗口不会影响后台服务运行。"
        }
        if !model.launchAgentInstalled {
            return "当前未开启开机自启；点击「开启开机自启」后下次登录 Mac 将自动在后台启动服务。"
        }
        return "后台服务在静默常驻运行，控制中心仅在打开时连接它（关闭窗口即退出界面进程）。调整系统权限后点「重启后台服务」即可生效。"
    }

    private var serviceAuditSubtitle: String {
        if model.recentAuditTotalCount > ControlCenterModel.recentAuditDisplayLimit {
            return "近 1 小时共 \(model.recentAuditTotalCount) 条记录，以下展示最近 \(ControlCenterModel.recentAuditDisplayLimit) 条（含批准、未通过与申请中）"
        }
        return "展示最近 1 小时内最多 \(ControlCenterModel.recentAuditDisplayLimit) 条共享桌面申请记录（含批准、未通过与申请中）"
    }
}

// MARK: - Reusable Polished Components

private struct AgentBadge: View {
    let name: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(dotColor)
                .frame(width: 5.5, height: 5.5)
            Text(name)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(textColor)
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 7.5)
        .padding(.vertical, 2.5)
        .background(
            RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                .fill(backgroundColor)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                .strokeBorder(borderColor, lineWidth: 0.75)
        )
    }

    private var isNeutral: Bool {
        name == "本地终端" || name == "SSH 终端" || name == "未知来源"
    }

    private var baseTint: Color {
        switch name {
        case "Claude Code", "Claude":
            Color(red: 0.90, green: 0.48, blue: 0.28)
        case "Codex":
            Color(red: 0.14, green: 0.72, blue: 0.56)
        case "agy":
            Color(red: 0.56, green: 0.45, blue: 0.98)
        case "Gemini CLI":
            Color(red: 0.26, green: 0.56, blue: 0.98)
        case "Cursor":
            Color(red: 0.20, green: 0.70, blue: 0.92)
        case "Windsurf":
            Color(red: 0.14, green: 0.72, blue: 0.74)
        case "GitHub Copilot":
            Color(red: 0.48, green: 0.56, blue: 0.94)
        default:
            Color.accentColor
        }
    }

    private var dotColor: Color {
        isNeutral ? Color.secondary.opacity(0.75) : textColor
    }

    private var textColor: Color {
        guard !isNeutral else { return .secondary }
        if colorScheme == .dark {
            switch name {
            case "Claude Code", "Claude": return Color(red: 1.0, green: 0.65, blue: 0.46)
            case "Codex": return Color(red: 0.34, green: 0.88, blue: 0.72)
            case "agy": return Color(red: 0.75, green: 0.68, blue: 1.0)
            case "Gemini CLI": return Color(red: 0.48, green: 0.75, blue: 1.0)
            case "Cursor": return Color(red: 0.42, green: 0.85, blue: 0.98)
            case "Windsurf": return Color(red: 0.36, green: 0.88, blue: 0.88)
            default: return Color(red: 0.55, green: 0.78, blue: 1.0)
            }
        } else {
            switch name {
            case "Claude Code", "Claude": return Color(red: 0.74, green: 0.32, blue: 0.12)
            case "Codex": return Color(red: 0.06, green: 0.48, blue: 0.36)
            case "agy": return Color(red: 0.36, green: 0.26, blue: 0.78)
            case "Gemini CLI": return Color(red: 0.12, green: 0.38, blue: 0.82)
            case "Cursor": return Color(red: 0.08, green: 0.46, blue: 0.68)
            case "Windsurf": return Color(red: 0.06, green: 0.48, blue: 0.50)
            default: return Color.accentColor
            }
        }
    }

    private var backgroundColor: Color {
        if isNeutral {
            return Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.055)
        }
        return baseTint.opacity(colorScheme == .dark ? 0.16 : 0.11)
    }

    private var borderColor: Color {
        if isNeutral {
            return Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10)
        }
        return baseTint.opacity(colorScheme == .dark ? 0.32 : 0.24)
    }
}

private struct AuditRecordRow: View {
    let record: LeaseAuditRecord

    var body: some View {
        HStack(spacing: 8) {
            Text(record.timeText)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 38, alignment: .leading)

            AgentBadge(name: record.agentId)

            Text(record.taskName)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 6)

            switch record.outcome {
            case .granted:
                StatusPill(text: "已批准", tone: .good, compact: true)
            case let .failed(reason):
                StatusPill(text: "未通过 · \(reason)", tone: .warning, compact: true)
            case .requested:
                StatusPill(text: "申请中", tone: .accent, compact: true)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(0.035))
        )
        .help(record.rawTooltip)
    }
}

private struct SidebarVisualEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

private struct BreathingStatusDot: View {
    let color: Color
    let size: CGFloat
    @State private var pulsing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if !reduceMotion {
                Circle()
                    .fill(color.opacity(0.35))
                    .frame(width: size * 2.2, height: size * 2.2)
                    .scaleEffect(pulsing ? 1.15 : 0.65)
                    .opacity(pulsing ? 0.0 : 0.75)
            }

            Circle()
                .fill(color)
                .frame(width: size, height: size)
        }
        .frame(width: size * 2.2, height: size * 2.2)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeOut(duration: 1.9).repeatForever(autoreverses: false)) {
                pulsing = true
            }
        }
    }
}

private struct SectionHeader<Trailing: View>: View {
    let title: String
    let subtitle: String
    var badge: (String, StatusPill.Tone)? = nil
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(title)
                        .font(.system(size: 19, weight: .bold))
                    if let badge {
                        StatusPill(text: badge.0, tone: badge.1, compact: true)
                    }
                }
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            HStack(spacing: 8) {
                trailing()
            }
        }
    }
}

// MARK: - Bespoke Modern Button System (Replaces Default Native Grey Bezels)

private struct GMSButtonStyle: ButtonStyle {
    enum Variant {
        case primary
        case secondary
        case destructive
    }

    enum Size {
        case regular
        case compact
    }

    let variant: Variant
    var size: Size = .regular

    func makeBody(configuration: Configuration) -> some View {
        GMSStyledButtonBody(
            configuration: configuration,
            variant: variant,
            size: size
        )
    }
}

private struct GMSStyledButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let variant: GMSButtonStyle.Variant
    let size: GMSButtonStyle.Size

    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        configuration.label
            .font(.system(size: size == .compact ? 11.5 : 12, weight: .medium))
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, size == .compact ? 10.5 : 13)
            .padding(.vertical, size == .compact ? 5.5 : 7)
            .background(backgroundView)
            .overlay(borderView)
            .shadow(color: shadowColor, radius: variant == .primary && isEnabled ? 6 : 0, y: 2)
            .scaleEffect(!reduceMotion && configuration.isPressed ? 0.975 : 1.0)
            .opacity(isEnabled ? 1.0 : 0.45)
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .onHover { hovering in
                if reduceMotion {
                    isHovered = hovering
                } else {
                    withAnimation(.easeOut(duration: 0.14)) {
                        isHovered = hovering
                    }
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: configuration.isPressed)
    }

    private var foregroundColor: Color {
        switch variant {
        case .primary:
            return .white
        case .secondary:
            return Color.primary.opacity(isHovered ? 0.96 : 0.88)
        case .destructive:
            return colorScheme == .dark
                ? Color(red: 1.0, green: 0.46, blue: 0.46)
                : Color(red: 0.82, green: 0.15, blue: 0.18)
        }
    }

    @ViewBuilder
    private var backgroundView: some View {
        switch variant {
        case .primary:
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: isHovered
                            ? [Color(red: 0.24, green: 0.56, blue: 1.0), Color(red: 0.17, green: 0.46, blue: 0.96)]
                            : [Color(red: 0.18, green: 0.50, blue: 0.98), Color(red: 0.14, green: 0.42, blue: 0.91)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
        case .secondary:
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(
                    Color.primary.opacity(
                        colorScheme == .dark
                            ? (isHovered ? 0.13 : 0.075)
                            : (isHovered ? 0.095 : 0.055)
                    )
                )
        case .destructive:
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(
                    Color.red.opacity(
                        colorScheme == .dark
                            ? (isHovered ? 0.22 : 0.13)
                            : (isHovered ? 0.15 : 0.085)
                    )
                )
        }
    }

    private var borderView: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(borderColor, lineWidth: 1)
    }

    private var borderColor: Color {
        switch variant {
        case .primary:
            return Color.white.opacity(isHovered ? 0.30 : 0.20)
        case .secondary:
            return Color.primary.opacity(
                colorScheme == .dark
                    ? (isHovered ? 0.22 : 0.13)
                    : (isHovered ? 0.16 : 0.10)
            )
        case .destructive:
            return Color.red.opacity(isHovered ? 0.48 : 0.32)
        }
    }

    private var shadowColor: Color {
        guard variant == .primary, isEnabled else { return .clear }
        return Color.accentColor.opacity(isHovered ? 0.36 : 0.24)
    }
}

private struct QuickShortcutButton: View {
    let title: String
    let icon: String
    let tint: Color
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(tint.opacity(isHovered ? 0.24 : 0.16))
                        .frame(width: 22, height: 22)
                    Image(systemName: icon)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(tint)
                }

                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.primary.opacity(isHovered ? 0.98 : 0.88))
                    .lineLimit(1)

                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(isHovered ? tint : Color.secondary.opacity(0.65))
            }
            .padding(.leading, 6)
            .padding(.trailing, 9)
            .padding(.vertical, 5.5)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(
                        isHovered
                            ? tint.opacity(colorScheme == .dark ? 0.15 : 0.10)
                            : Color.primary.opacity(colorScheme == .dark ? 0.055 : 0.04)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(
                        isHovered
                            ? tint.opacity(0.42)
                            : Color.primary.opacity(colorScheme == .dark ? 0.11 : 0.08),
                        lineWidth: 1
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if reduceMotion {
                isHovered = hovering
            } else {
                withAnimation(.easeOut(duration: 0.15)) {
                    isHovered = hovering
                }
            }
        }
    }
}

private struct ElevatedCard<Content: View>: View {
    let highlightTone: StatusPill.Tone?
    @ViewBuilder let content: () -> Content
    @Environment(\.colorScheme) private var colorScheme

    init(highlightTone: StatusPill.Tone? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.highlightTone = highlightTone
        self.content = content
    }

    var body: some View {
        content()
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(cardFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(cardBorder, lineWidth: 1)
            )
            .shadow(
                color: Color.black.opacity(colorScheme == .dark ? 0.16 : 0.05),
                radius: colorScheme == .dark ? 8 : 6,
                y: 2
            )
    }

    private var cardFill: some ShapeStyle {
        if let highlightTone {
            let tint = color(for: highlightTone)
            return AnyShapeStyle(
                LinearGradient(
                    colors: [
                        tint.opacity(colorScheme == .dark ? 0.12 : 0.08),
                        Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.65 : 0.92)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
        }
        return AnyShapeStyle(
            Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.62 : 0.92)
        )
    }

    private var cardBorder: some ShapeStyle {
        if let highlightTone {
            return AnyShapeStyle(color(for: highlightTone).opacity(0.32))
        }
        return AnyShapeStyle(
            LinearGradient(
                colors: [
                    Color.primary.opacity(colorScheme == .dark ? 0.13 : 0.08),
                    Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.05)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }

    private func color(for tone: StatusPill.Tone) -> Color {
        switch tone {
        case .good: .green
        case .warning: .orange
        case .error: .red
        case .accent: .blue
        case .muted: .secondary
        }
    }
}

private struct CompactMetricCard: View {
    let icon: String
    let title: String
    let value: String
    let tone: StatusPill.Tone
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(color)
                Text(title)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Text(value)
                .font(.system(size: 13.5, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.62 : 0.92))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08),
                            Color.primary.opacity(0.05)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1
                )
        )
    }

    private var color: Color {
        switch tone {
        case .good: .green
        case .warning: .orange
        case .error: .red
        case .accent: .blue
        case .muted: .secondary
        }
    }
}

private struct QuickJumpChip: View {
    let label: String
    let ok: Bool
    var neutralWhenOff: Bool = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: ok ? "checkmark.circle.fill" : (neutralWhenOff ? "circle" : "exclamationmark.circle.fill"))
                    .font(.system(size: 11))
                    .foregroundStyle(ok ? Color.green : (neutralWhenOff ? Color.secondary : Color.orange))
                Text(label)
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 9)
            .padding(.vertical, 4.5)
            .background(
                Capsule(style: .continuous)
                    .fill(Color.primary.opacity(hovering ? 0.09 : 0.05))
            )
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

private struct TechDetailRow: View {
    let label: String
    let value: String
    var monospaced: Bool = false
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(width: 78, alignment: .leading)

            Text(value)
                .font(.system(size: 12, design: monospaced ? .monospaced : .default))
                .textSelection(.enabled)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 6)

            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.borderless)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.accentColor)
            }
        }
    }
}

private struct StatusPill: View {
    enum Tone {
        case good, warning, error, accent, muted
    }

    let text: String
    let tone: Tone
    var compact: Bool = false

    var body: some View {
        Text(text)
            .font(.system(size: compact ? 10.5 : 11.5, weight: .medium))
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, compact ? 7 : 9)
            .padding(.vertical, compact ? 2.5 : 3.5)
            .background(
                Capsule(style: .continuous)
                    .fill(foregroundColor.opacity(0.14))
            )
    }

    private var foregroundColor: Color {
        switch tone {
        case .good: .green
        case .warning: .orange
        case .error: .red
        case .accent: .blue
        case .muted: .secondary
        }
    }
}

private struct BannerRow: View {
    let banner: FeedbackBanner
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: iconName)
                .foregroundStyle(color)
            Text(banner.message)
                .font(.system(size: 12))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(color.opacity(0.11))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(color.opacity(0.28), lineWidth: 1)
        )
    }

    private var iconName: String {
        switch banner.tone {
        case .success: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .error: "xmark.octagon.fill"
        case .info: "info.circle.fill"
        }
    }

    private var color: Color {
        switch banner.tone {
        case .success: .green
        case .warning: .orange
        case .error: .red
        case .info: .blue
        }
    }
}
