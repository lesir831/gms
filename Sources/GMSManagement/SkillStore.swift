import CryptoKit
import Foundation

public struct ManagementError: LocalizedError {
    public let errorDescription: String?
    public init(_ message: String) { errorDescription = message }
}

public enum SkillTarget: String, CaseIterable, Codable {
    case gemini, codex, claude, agents

    public var name: String {
        switch self {
        case .gemini: "Gemini / Antigravity"
        case .codex: "Codex"
        case .claude: "Claude Code"
        case .agents: "Agents"
        }
    }

    public var directory: String {
        switch self {
        case .gemini: ".gemini/config/skills"
        case .codex: ".codex/skills"
        case .claude: ".claude/skills"
        case .agents: ".agents/skills"
        }
    }
}

public enum SkillState: String, Codable {
    case absent, installed, outdated, modified

    public var label: String {
        switch self {
        case .absent: "未安装"
        case .installed: "已安装"
        case .outdated: "可更新"
        case .modified: "需检查"
        }
    }
}

public struct SkillInfo: Encodable {
    public let target: SkillTarget
    public let path: String
    public let state: SkillState
    public let linked: Bool
}

/// Preserve the public Skill identifier and wrapper path across the CLI rename.
/// Never replace a directory managed by another agent or follow links within it.
public struct SkillStore {
    public static let identifier = "remote-mac-gui"
    private static let files = ["SKILL.md", "scripts/with-mac-gui.sh"]
    private static let receipt = ".gms-checksums.json"
    // The v0.1 bundle predates receipts. Only upgrade our two unmodified originals.
    private static let legacy = [
        "SKILL.md": "929c328f2e23f2869703ac849cc05667ed1ab8340372fa51eef38d2de347f139",
        "scripts/with-mac-gui.sh": "623ee770e640aa7d6d6028ed583fa945a42482219a7643fcb384dc6948fd4104"
    ]
    private let home: URL
    private let source: URL
    private let fm = FileManager.default

    public init(home: URL, source: URL) {
        self.home = home
        self.source = source
    }

    public func location(_ target: SkillTarget) -> URL {
        home.appendingPathComponent(target.directory).appendingPathComponent(Self.identifier)
    }

    private func isLink(_ url: URL) -> Bool {
        (try? fm.destinationOfSymbolicLink(atPath: url.path)) != nil
    }

    private func hashes(_ root: URL) throws -> [String: String] {
        try Dictionary(uniqueKeysWithValues: Self.files.map { name in
            let file = root.appendingPathComponent(name)
            guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw ManagementError("缺少 Skill 文件 " + name)
            }
            let digest = SHA256.hash(data: try Data(contentsOf: file))
            return (name, digest.map { String(format: "%02x", $0) }.joined())
        })
    }

    public func info(_ target: SkillTarget) -> SkillInfo {
        let dir = location(target)
        let linked = isLink(dir)
        func result(_ state: SkillState) -> SkillInfo {
            SkillInfo(target: target, path: dir.path, state: state, linked: linked)
        }
        guard fm.fileExists(atPath: dir.path) else { return result(linked ? .modified : .absent) }
        let paths = Self.files + ["scripts", Self.receipt]
        guard !paths.contains(where: { isLink(dir.appendingPathComponent($0)) }),
              let existing = try? hashes(dir), let shipped = try? hashes(source) else {
            return result(.modified)
        }
        if existing == shipped {
            return result(fm.isExecutableFile(atPath: dir.appendingPathComponent(Self.files[1]).path) ? .installed : .outdated)
        }
        let receipt = try? Data(contentsOf: dir.appendingPathComponent(Self.receipt))
        let managed = receipt.flatMap { try? JSONDecoder().decode([String: String].self, from: $0) }
        return result(existing == Self.legacy || existing == managed ? .outdated : .modified)
    }

    @discardableResult
    public func install(_ target: SkillTarget) throws -> SkillInfo {
        let before = info(target)
        guard before.state != .modified else {
            throw ManagementError("此目录有自定义内容或链接异常，未覆盖。请先检查 " + before.path)
        }
        let expected = try hashes(source)
        if before.state == .installed { return before }
        let dir = location(target).resolvingSymlinksInPath()
        guard dir != source.resolvingSymlinksInPath() else { throw ManagementError("目标指向内置 Skill。") }
        let receipt = dir.appendingPathComponent(Self.receipt)
        let files = Self.files.map { dir.appendingPathComponent($0) }
        let original = (files + [receipt]).map { try? Data(contentsOf: $0) }
        let previousMode = try? fm.attributesOfItem(atPath: files[1].path)[.posixPermissions]
        try fm.createDirectory(at: dir.appendingPathComponent("scripts"), withIntermediateDirectories: true)
        do {
            for (name, file) in zip(Self.files, files) {
                try Data(contentsOf: source.appendingPathComponent(name)).write(to: file, options: .atomic)
            }
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: files[1].path)
            try JSONEncoder().encode(expected).write(to: receipt, options: .atomic)
            let after = info(target)
            guard after.state == .installed else { throw ManagementError("未能验证 Skill 文件。") }
            return after
        } catch {
            for (file, old) in zip(files + [receipt], original) {
                if let old { try? old.write(to: file, options: .atomic) }
                else { try? fm.removeItem(at: file) }
            }
            if let previousMode { try? fm.setAttributes([.posixPermissions: previousMode], ofItemAtPath: files[1].path) }
            if before.state == .absent { removeEmptyDirectories(dir) }
            throw error
        }
    }

    public func uninstall(_ target: SkillTarget) throws {
        let current = info(target)
        guard current.state != .absent else { return }
        guard current.state != .modified else { throw ManagementError("发现自定义或不完整的 Skill 文件，已保留原目录。") }
        let dir = location(target)
        if current.linked {
            // Removing a linked installation detaches this agent only.
            try fm.removeItem(at: dir)
            return
        }
        for name in Self.files + [Self.receipt] {
            let file = dir.appendingPathComponent(name)
            if fm.fileExists(atPath: file.path) { try fm.removeItem(at: file) }
        }
        removeEmptyDirectories(dir)
    }

    private func removeEmptyDirectories(_ root: URL) {
        // rmdir refuses non-empty directories, preserving any custom assets.
        _ = rmdir(root.appendingPathComponent("scripts").path)
        _ = rmdir(root.path)
    }
}
