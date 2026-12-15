import Foundation

/// Shared low-glare slate palette tuned for pure-black (#000000) OLED displays with WCAG AA+ contrast.
public enum PrivacyCurtainPalette {
    /// #94A3B8 — contrast ~8.38:1 on #000000 (WCAG AAA)
    public static let primaryRGB: (red: Double, green: Double, blue: Double) = (148.0 / 255.0, 163.0 / 255.0, 184.0 / 255.0)
    /// #8292A7 — contrast ~6.74:1 on #000000 (WCAG AA+)
    public static let subtitleRGB: (red: Double, green: Double, blue: Double) = (130.0 / 255.0, 146.0 / 255.0, 167.0 / 255.0)
    /// #8090A6 — contrast ~6.58:1 on #000000 (WCAG AA+, gentler than primary title)
    public static let secondaryRGB: (red: Double, green: Double, blue: Double) = (128.0 / 255.0, 144.0 / 255.0, 166.0 / 255.0)
}

/// Customizable text displayed on physical monitors while the privacy curtain is active.
public struct PrivacyCurtainCopy: Equatable, Sendable, Codable {
    public static let defaultPrimaryTitle = "远程 AI 助手正在后台工作"
    public static let defaultPrimarySubtitle = "移动鼠标或点击屏幕可唤出解锁面板，输入 Mac 登录密码按回车即可接管"
    public static let defaultSecondaryMessage = "远程 AI 助手正在后台工作 · 请在主屏幕唤出解锁面板输入密码接管"

    /// Immutable safety disclosures always shown independently of customizable copy.
    /// Scoped accurately to local desktop control and neutral for discreet presets.
    public static let fixedTakeoverNotice = "验证接管后，所有远程任务将立即停止操作这台 Mac 的桌面"
    public static let fixedSecondaryTakeoverNotice = "验证接管后，所有远程任务将停止操作这台 Mac 的桌面"

    public static let maxPrimaryTitleLength = 60
    public static let maxPrimarySubtitleLength = 140
    public static let maxSecondaryMessageLength = 100

    public static let `default` = PrivacyCurtainCopy(
        primaryTitle: defaultPrimaryTitle,
        primarySubtitle: defaultPrimarySubtitle,
        secondaryMessage: defaultSecondaryMessage
    )

    public struct Preset: Identifiable, Equatable, Sendable {
        public let id: String
        public let name: String
        public let description: String
        public let copy: PrivacyCurtainCopy

        public init(id: String, name: String, description: String, copy: PrivacyCurtainCopy) {
            self.id = id
            self.name = name
            self.description = description
            self.copy = copy
        }
    }

    public static let presets: [Preset] = [
        Preset(
            id: "default",
            name: "默认说明",
            description: "清晰告知后台状态与唤出解锁的方式",
            copy: .default
        ),
        Preset(
            id: "minimal",
            name: "极简防窥",
            description: "低调留白，不透露具体任务类型",
            copy: PrivacyCurtainCopy(
                primaryTitle: "设备保护中",
                primarySubtitle: "移动鼠标或按键唤出解锁面板，输入 Mac 登录密码恢复桌面",
                secondaryMessage: "设备保护中 · 请在主屏幕输入密码恢复桌面"
            )
        ),
        Preset(
            id: "office",
            name: "办公勿动",
            description: "提醒周围同事当前正在自动执行任务",
            copy: PrivacyCurtainCopy(
                primaryTitle: "AI 正在自动处理任务，请勿操作",
                primarySubtitle: "机主可移动鼠标或按键唤出解锁面板，输入 Mac 登录密码按回车接管",
                secondaryMessage: "AI 正在自动处理任务 · 请在主屏幕输入密码接管"
            )
        )
    ]

    public var primaryTitle: String
    public var primarySubtitle: String
    public var secondaryMessage: String

    public init(
        primaryTitle: String = defaultPrimaryTitle,
        primarySubtitle: String = defaultPrimarySubtitle,
        secondaryMessage: String = defaultSecondaryMessage
    ) {
        self.primaryTitle = Self.sanitize(primaryTitle, maxLength: Self.maxPrimaryTitleLength)
        self.primarySubtitle = Self.sanitize(primarySubtitle, maxLength: Self.maxPrimarySubtitleLength)
        self.secondaryMessage = Self.sanitize(secondaryMessage, maxLength: Self.maxSecondaryMessageLength)
    }

    public var effectivePrimaryTitle: String {
        primaryTitle.isEmpty ? Self.defaultPrimaryTitle : primaryTitle
    }

    public var effectivePrimarySubtitle: String {
        primarySubtitle.isEmpty ? Self.defaultPrimarySubtitle : primarySubtitle
    }

    public var effectiveSecondaryMessage: String {
        secondaryMessage.isEmpty ? Self.defaultSecondaryMessage : secondaryMessage
    }

    public var isDefault: Bool {
        effectivePrimaryTitle == Self.defaultPrimaryTitle
            && effectivePrimarySubtitle == Self.defaultPrimarySubtitle
            && effectiveSecondaryMessage == Self.defaultSecondaryMessage
    }

    public static func sanitize(_ raw: String, maxLength: Int) -> String {
        var cleaned = ""
        cleaned.reserveCapacity(min(raw.count, maxLength))
        for scalar in raw.unicodeScalars {
            if scalar == "\n" || scalar == "\r" || scalar == "\t" {
                cleaned.append(" ")
            } else if CharacterSet.controlCharacters.contains(scalar) {
                continue
            } else {
                cleaned.unicodeScalars.append(scalar)
            }
        }
        let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > maxLength else { return trimmed }
        return String(trimmed.prefix(maxLength)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Persists customizable privacy curtain copy in per-user preferences (`UserDefaults`).
public final class PrivacyCurtainCopyStore: @unchecked Sendable {
    private enum Keys {
        static let primaryTitle = "net.lesir.gms.curtain.primaryTitle"
        static let primarySubtitle = "net.lesir.gms.curtain.primarySubtitle"
        static let secondaryMessage = "net.lesir.gms.curtain.secondaryMessage"
    }

    private let lock = NSLock()
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> PrivacyCurtainCopy {
        lock.lock()
        defer { lock.unlock() }

        let title = defaults.string(forKey: Keys.primaryTitle) ?? PrivacyCurtainCopy.defaultPrimaryTitle
        let subtitle = defaults.string(forKey: Keys.primarySubtitle) ?? PrivacyCurtainCopy.defaultPrimarySubtitle
        let secondary = defaults.string(forKey: Keys.secondaryMessage) ?? PrivacyCurtainCopy.defaultSecondaryMessage
        let parsed = PrivacyCurtainCopy(
            primaryTitle: title,
            primarySubtitle: subtitle,
            secondaryMessage: secondary
        )
        return PrivacyCurtainCopy(
            primaryTitle: parsed.effectivePrimaryTitle,
            primarySubtitle: parsed.effectivePrimarySubtitle,
            secondaryMessage: parsed.effectiveSecondaryMessage
        )
    }

    @discardableResult
    public func save(_ copy: PrivacyCurtainCopy) -> PrivacyCurtainCopy {
        let normalized = PrivacyCurtainCopy(
            primaryTitle: copy.effectivePrimaryTitle,
            primarySubtitle: copy.effectivePrimarySubtitle,
            secondaryMessage: copy.effectiveSecondaryMessage
        )
        lock.lock()
        defaults.set(normalized.primaryTitle, forKey: Keys.primaryTitle)
        defaults.set(normalized.primarySubtitle, forKey: Keys.primarySubtitle)
        defaults.set(normalized.secondaryMessage, forKey: Keys.secondaryMessage)
        lock.unlock()
        return normalized
    }

    @discardableResult
    public func reset() -> PrivacyCurtainCopy {
        lock.lock()
        defaults.removeObject(forKey: Keys.primaryTitle)
        defaults.removeObject(forKey: Keys.primarySubtitle)
        defaults.removeObject(forKey: Keys.secondaryMessage)
        lock.unlock()
        return .default
    }
}
