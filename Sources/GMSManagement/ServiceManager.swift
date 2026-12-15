import Darwin
import Foundation
import SharedProtocol

public struct ServiceManager {
    public typealias Runner = ([String]) throws -> Int32

    public let daemon: URL
    public let plist: URL
    public let template: URL
    private let run: Runner
    private var domain: String { "gui/\(getuid())" }
    private var job: String { domain + "/" + IPCConstants.launchAgentLabel }

    public init(home: URL, daemon: URL, resources: URL, runner: Runner? = nil) {
        self.daemon = daemon
        plist = home.appendingPathComponent("Library/LaunchAgents/" + IPCConstants.launchAgentPlistFileName)
        template = resources.appendingPathComponent(IPCConstants.launchAgentPlistFileName)
        run = runner ?? { args in
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            task.arguments = args
            task.standardInput = FileHandle.nullDevice
            task.standardOutput = FileHandle.nullDevice
            task.standardError = FileHandle.nullDevice
            try task.run()
            task.waitUntilExit()
            return task.terminationStatus
        }
    }

    public var isLoaded: Bool { (try? run(["print", job])) == 0 }

    private func read(_ url: URL) throws -> [String: Any] {
        guard let dict = try PropertyListSerialization.propertyList(
            from: Data(contentsOf: url), format: nil
        ) as? [String: Any],
        dict["Label"] as? String == IPCConstants.launchAgentLabel,
        dict["LimitLoadToSessionType"] as? String == "Aqua",
        let path = (dict["ProgramArguments"] as? [String])?.first,
        URL(fileURLWithPath: path).lastPathComponent == "GMSDaemon" else {
            throw ManagementError("请检查自启动配置 " + url.path)
        }
        return dict
    }

    public var installedDaemon: String? {
        (try? read(plist)["ProgramArguments"] as? [String])?.first
    }

    public func register() throws {
        if FileManager.default.fileExists(atPath: plist.path) {
            guard installedDaemon == daemon.path else {
                throw ManagementError("已存在其他服务配置，请先检查 " + plist.path)
            }
            return
        }
        guard FileManager.default.isExecutableFile(atPath: daemon.path) else {
            throw ManagementError("找不到桌面服务程序，请重新安装。")
        }
        var dict = try read(template)
        dict["ProgramArguments"] = [daemon.path]
        let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
        try FileManager.default.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: plist, options: .atomic)
    }

    public func start() throws {
        guard let path = installedDaemon, FileManager.default.isExecutableFile(atPath: path) else {
            throw ManagementError("尚未安装有效的自启动服务，请运行 gms-cli install。")
        }
        if isLoaded {
            guard try run(["kickstart", job]) == 0 else { throw ManagementError("唤起服务失败，请检查登录项。") }
            return
        }
        var status = try run(["bootstrap", domain, plist.path])
        for delay in [200_000, 500_000, 900_000] where status == 5 || status == 37 {
            usleep(useconds_t(delay))
            status = try run(["bootstrap", domain, plist.path])
        }
        guard status == 0 || isLoaded else {
            throw ManagementError("启动失败（launchctl \(status)）。请检查当前 Mac 登录会话和系统设置中的后台运行权限。")
        }
    }

    public func stop(prepare: () throws -> Void) throws {
        guard isLoaded else { return }
        guard installedDaemon != nil else { throw ManagementError("已加载服务的配置异常，请检查 " + plist.path) }
        try prepare()
        guard try run(["bootout", job]) == 0 else { throw ManagementError("无法停止桌面服务。") }
    }

    public func unregister(prepare: () throws -> Void) throws {
        if FileManager.default.fileExists(atPath: plist.path) {
            _ = try read(plist)
        }
        try stop(prepare: prepare)
        if installedDaemon != nil { try FileManager.default.removeItem(at: plist) }
    }

    /// Safe restart when invoked from inside the running LaunchAgent daemon itself.
    /// Uses `launchctl kickstart -k` so launchd atomically terminates and respawns the service.
    public func restartSelf(prepare: () throws -> Void) throws {
        guard let path = installedDaemon, FileManager.default.isExecutableFile(atPath: path) else {
            throw ManagementError("尚未安装有效的自启动服务，请先启用登录自启。")
        }
        try prepare()
        if isLoaded {
            guard try run(["kickstart", "-k", job]) == 0 else {
                throw ManagementError("重启后台服务失败，请检查系统登录项设置。")
            }
            return
        }
        try start()
    }

    /// Safe unregister when invoked from inside the running LaunchAgent daemon itself.
    /// Removes the plist before `bootout` so termination of the current process never leaves a stale plist.
    public func unregisterSelf(prepare: () throws -> Void) throws {
        let hasPlist = FileManager.default.fileExists(atPath: plist.path)
        if hasPlist {
            _ = try read(plist)
        }
        let loaded = isLoaded
        if loaded {
            try prepare()
        }
        if hasPlist {
            try FileManager.default.removeItem(at: plist)
        }
        if loaded {
            guard try run(["bootout", job]) == 0 else {
                throw ManagementError("已移除登录自启配置，但未能立即停止当前服务。")
            }
        }
    }
}
