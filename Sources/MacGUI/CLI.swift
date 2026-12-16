// Sources/MacGUI/CLI.swift
import Darwin
import Foundation
import SharedProtocol
import GMSConsole
import GMSManagement

// MARK: - Exit Codes & Errors

enum CLIExitCode: Int32, Sendable {
    case success = 0
    case runtimeError = 1
    case usageError = 2
}

struct CLIError: LocalizedError, Sendable {
    var errorDescription: String? { message }
    let code: IPCErrorCode
    let message: String
    let exitCode: CLIExitCode
    struct Connection: Sendable {
        let path: String
        let reason: String
    }
    var connection: Connection? = nil
}

// MARK: - Parsed Invocation

private enum CLIInvocation: Sendable {
    case help(String? = nil)
    case version
    case manage(socketPath: String, command: String, args: [String])
    case request(socketPath: String, request: IPCRequest)
}

// MARK: - Argument Parser

private enum CLIArgumentParser {
    static let availableSubcommands = "status, acquire, heartbeat, move-window, screenshot, release"

    private struct RawOption {
        let name: String
        let inlineValue: String?
    }

    enum OutputFormat: String {
        case text, json
    }

    // Select the renderer even when an earlier argument or the connection is invalid.
    static func readFormat(arguments: [String], format: inout OutputFormat) throws(CLIError) {
        var i = 1
        while i < arguments.count {
            guard let option = splitOption(arguments[i]), option.name == "-format" || option.name == "--format" else {
                i += 1
                continue
            }
            let value = try consumeOptionValue(option: option, args: arguments, index: &i)
            guard let selected = OutputFormat(rawValue: value) else {
                throw usageError("输出格式应为 text 或 json。")
            }
            format = selected
        }
    }

    static func parse(
        arguments: [String],
        parentPID: Int32 = Darwin.getppid(),
        currentDirectory: String = FileManager.default.currentDirectoryPath,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws(CLIError) -> CLIInvocation {
        if arguments.count == 1 {
            return Console.isInteractive
                ? .manage(socketPath: IPCConstants.defaultSocketPath(environment: environment), command: "setup", args: [])
                : .help()
        }
        var management: String?
        var params: [String] = []
        var command: IPCCommand?
        var socketOverride: String?
        var ttl = IPCConstants.defaultTTLSeconds
        var watchPID = parentPID
        var makeVirtualMain = false
        var task: String?
        var agent: String?
        var leaseID: String?
        var app: String?
        var outPath: String?
        var force = false
        var i = 1

        while i < arguments.count {
            let token = arguments[i]
            if token == "-h" || token == "--help" { return .help(command?.rawValue ?? management) }
            if command == nil, management == nil, ["--version", "-v"].contains(token) { return .version }
            if management != nil, !["--socket", "--format", "-format"].contains(splitOption(token)?.name ?? "") {
                params.append(token)
                i += 1
                continue
            }
            guard let option = splitOption(token) else {
                if command == nil, token == "help" {
                    return .help(i + 1 < arguments.count ? arguments[i + 1] : nil)
                }
                if command == nil, ["setup", "doctor", "password", "skill", "service", "install", "uninstall"].contains(token) {
                    management = token
                    i += 1
                    continue
                }
                guard command == nil, let subcommand = IPCCommand(rawValue: token),
                      subcommand != .requestAccessibility, subcommand != .requestScreenRecording,
                      subcommand != .prepareStop else {
                    throw usageError("无法识别参数「\(token)」。运行 gms-cli --help 查看用法。")
                }
                command = subcommand
                i += 1
                continue
            }
            switch (command, option.name) {
            case (_, "-format"), (_, "--format"):
                _ = try consumeOptionValue(option: option, args: arguments, index: &i)
            case (_, "--socket"):
                socketOverride = try consumeNonEmptyOptionValue(option: option, args: arguments, index: &i)
            case (.acquire, "--ttl"), (.heartbeat, "--ttl"):
                let value = try consumeOptionValue(option: option, args: arguments, index: &i)
                ttl = try parseAndValidateTTL(value)
            case (.acquire, "--watch-pid"):
                let value = try consumeOptionValue(option: option, args: arguments, index: &i)
                guard let pid = Int32(value), pid > 0 else {
                    throw usageError("--watch-pid 需要一个正整数进程号。")
                }
                watchPID = pid
            case (.acquire, "--make-virtual-main"):
                try rejectInlineValue(option: option)
                makeVirtualMain = true
                i += 1
            case (.acquire, "--task"):
                task = try consumeNonEmptyOptionValue(option: option, args: arguments, index: &i)
            case (.acquire, "--agent"):
                agent = try consumeNonEmptyOptionValue(option: option, args: arguments, index: &i)
            case (.heartbeat, "--lease-id"), (.release, "--lease-id"), (.moveWindow, "--lease-id"), (.screenshot, "--lease-id"):
                leaseID = try consumeNonEmptyOptionValue(option: option, args: arguments, index: &i)
            case (.moveWindow, "--app"):
                app = try consumeNonEmptyOptionValue(option: option, args: arguments, index: &i)
            case (.screenshot, "--out"):
                outPath = try consumeNonEmptyOptionValue(option: option, args: arguments, index: &i)
            case (.release, "--force"):
                try rejectInlineValue(option: option)
                force = true
                i += 1
            default:
                throw usageError("不支持选项「\(option.name)」。运行 gms-cli --help 查看用法。")
            }
        }
        if let management {
            let path = try resolveSocketPath(socketOverride, environment: environment)
            return .manage(socketPath: path, command: management, args: params)
        }
        guard let command else {
            throw usageError("缺少命令。可用命令有 \(availableSubcommands)。")
        }
        let request: IPCRequest
        switch command {
        case .requestAccessibility, .requestScreenRecording, .prepareStop:
            throw usageError("请运行 gms-cli setup 管理本机配置。")
        case .status:
            request = .status()
        case .acquire:
            if let explicitAgent = agent {
                guard IPCConstants.isValidTaskLabel(explicitAgent),
                      AgentIdentity.canonicalDisplayName(for: explicitAgent) != nil else {
                    throw usageError("智能体名称须为 1 至 256 字节的单行文本，且不能包含换行、控制字符或占位符。")
                }
            }
            let rawTask = [task, environment["GMS_TASK"], environment["MAC_GUI_TASK"]]
                .compactMap { $0 }
                .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            guard let rawTask else {
                throw usageError("必须提供 --task <简短任务描述>（或设置 GMS_TASK / MAC_GUI_TASK）：用一句话说明本次要做什么，将直接展示给机主查看，例如 --task \"检查 Safari 登录状态\"。")
            }
            guard let taskName = AgentIdentity.normalizeTaskDescription(rawTask) else {
                throw usageError("任务描述须为 1 至 \(AgentIdentity.maxTaskCharacters) 字（256 字节以内）的单行文本，且不能包含换行、控制字符或占位符。")
            }
            let agentId = AgentIdentity.resolveAgent(
                explicit: agent,
                environment: environment,
                parentPID: parentPID
            )
            guard IPCConstants.isValidTaskLabel(agentId) else {
                throw usageError("智能体名称须为 1 至 256 字节的单行文本，且不能包含换行或控制字符。")
            }
            request = .acquire(ttlSeconds: ttl, watchPid: watchPID, makeVirtualMain: makeVirtualMain,
                               taskName: taskName, agentId: agentId)
        case .heartbeat:
            guard let leaseID else { throw usageError("续期需要 --lease-id <ID>。") }
            request = .heartbeat(leaseId: leaseID, ttlSeconds: ttl)
        case .moveWindow:
            guard let app else { throw usageError("移动窗口需要 --app <应用名或 Bundle ID>。") }
            request = .moveWindow(app: app, leaseId: leaseID ?? environment["MAC_GUI_LEASE_ID"])
        case .screenshot:
            guard let outPath, let path = resolveOutputPath(outPath, currentDirectory: currentDirectory) else {
                throw usageError("截图需要 --out <PNG 文件路径>，例如 --out ./screen.png。")
            }
            request = .screenshot(outPath: path, leaseId: leaseID ?? environment["MAC_GUI_LEASE_ID"])
        case .release:
            request = .release(leaseId: leaseID, force: force)
        }
        let socketPath = try resolveSocketPath(socketOverride, environment: environment)
        return .request(socketPath: socketPath, request: request)
    }

    private static func usageError(_ message: String) -> CLIError {
        CLIError(code: .invalidRequest, message: message, exitCode: .usageError)
    }

    private static func splitOption(_ token: String) -> RawOption? {
        guard token.hasPrefix("--") || token == "-format" || token.hasPrefix("-format=") else {
            return nil
        }
        if let equalsIndex = token.firstIndex(of: "=") {
            let name = String(token[..<equalsIndex])
            let value = String(token[token.index(after: equalsIndex)...])
            return RawOption(name: name, inlineValue: value)
        }
        return RawOption(name: token, inlineValue: nil)
    }

    private static func consumeOptionValue(
        option: RawOption,
        args: [String],
        index: inout Int
    ) throws(CLIError) -> String {
        if let inline = option.inlineValue {
            index += 1
            return inline
        }
        let nextIndex = index + 1
        guard nextIndex < args.count, splitOption(args[nextIndex]) == nil, args[nextIndex] != "-h" else {
            throw CLIError(
                code: .invalidRequest,
                message: "选项 '\(option.name)' 缺少参数值。运行 'gms-cli --help' 查看用法。",
                exitCode: .usageError
            )
        }
        let value = args[nextIndex]
        index += 2
        return value
    }

    private static func consumeNonEmptyOptionValue(
        option: RawOption,
        args: [String],
        index: inout Int
    ) throws(CLIError) -> String {
        let value = try consumeOptionValue(option: option, args: args, index: &index)
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CLIError(
                code: .invalidRequest,
                message: "选项 '\(option.name)' 不能为空。运行 'gms-cli --help' 查看用法。",
                exitCode: .usageError
            )
        }
        return value
    }

    private static func rejectInlineValue(option: RawOption) throws(CLIError) {
        if option.inlineValue != nil {
            throw CLIError(
                code: .invalidRequest,
                message: "开关选项 '\(option.name)' 不接受参数值，请直接写 '\(option.name)'。",
                exitCode: .usageError
            )
        }
    }

    private static func parseAndValidateTTL(_ rawValue: String) throws(CLIError) -> Int {
        guard let ttl = Int(rawValue), IPCConstants.isValidTTL(ttl) else {
            throw CLIError(
                code: .invalidTTL,
                message: "无效的 '--ttl' 参数 '\(rawValue)'：租约有效期必须是 \(IPCConstants.minTTLSeconds) 到 \(IPCConstants.maxTTLSeconds) 之间的整数（单位：秒）。",
                exitCode: .usageError
            )
        }
        return ttl
    }

    private static func resolveSocketPath(
        _ overridePath: String?,
        environment: [String: String]
    ) throws(CLIError) -> String {
        guard let overridePath else {
            return IPCConstants.defaultSocketPath(environment: environment)
        }
        let trimmed = overridePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw CLIError(
                code: .invalidRequest,
                message: "选项 '--socket' 不能为空，请提供有效的服务通信路径。",
                exitCode: .usageError
            )
        }
        return (trimmed as NSString).expandingTildeInPath
    }

    private static func resolveOutputPath(_ rawPath: String, currentDirectory: String) -> String? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasSuffix("/") else {
            return nil
        }
        let expanded = (trimmed as NSString).expandingTildeInPath
        let lastComponent = (expanded as NSString).lastPathComponent
        guard !lastComponent.isEmpty, lastComponent != ".", lastComponent != ".." else {
            return nil
        }

        let url: URL
        if expanded.hasPrefix("/") {
            url = URL(fileURLWithPath: expanded, isDirectory: false)
        } else {
            let baseURL = URL(fileURLWithPath: currentDirectory, isDirectory: true)
            url = URL(fileURLWithPath: expanded, isDirectory: false, relativeTo: baseURL)
        }
        let standardized = url.standardized.path
        guard !standardized.isEmpty, standardized != "/" else {
            return nil
        }
        return standardized
    }
}

// MARK: - Unix Domain Socket Client

struct UnixSocketClient: Sendable {
    let socketPath: String
    let timeoutSeconds: Int

    init(socketPath: String, timeoutSeconds: Int = 20) {
        self.socketPath = socketPath
        self.timeoutSeconds = timeoutSeconds
    }

    func send(_ request: IPCRequest) throws(CLIError) -> IPCResponse {
        let requestData: Data
        do {
            requestData = try IPCJSON.encodeLine(request)
        } catch {
            throw CLIError(
                code: .internalError,
                message: "无法组装发送给后台服务的请求数据，请重试（详情：\(error.localizedDescription)）。",
                exitCode: .runtimeError
            )
        }

        guard requestData.count <= IPCConstants.maxMessageBytes else {
            throw CLIError(
                code: .invalidRequest,
                message: "请求内容超过单条消息大小上限（\(IPCConstants.maxMessageBytes) 字节），请精简参数后重试。",
                exitCode: .usageError
            )
        }

        var addr = sockaddr_un()
        let maxSunPathBytes = MemoryLayout.size(ofValue: addr.sun_path)
        let pathUTF8 = Array(socketPath.utf8)
        guard !pathUTF8.isEmpty, pathUTF8.count < maxSunPathBytes else {
            let maxAllowed = maxSunPathBytes - 1
            throw CLIError(
                code: .invalidRequest,
                message: "服务通信路径过长（最多支持 \(maxAllowed) 字节，当前为 \(pathUTF8.count) 字节）：'\(socketPath)'。请改用更短的路径。",
                exitCode: .usageError
            )
        }

        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { dest in
            dest.initializeMemory(as: UInt8.self, repeating: 0)
            pathUTF8.withUnsafeBytes { src in
                dest.copyMemory(from: src)
            }
        }

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            let err = errno
            throw CLIError(
                code: .daemonUnavailable,
                message: "无法初始化与 GMS 后台服务的本地连接，请重试（原因：\(posixErrorString(err))）。",
                exitCode: .runtimeError
            )
        }
        defer {
            Darwin.close(fd)
        }

        var noSigPipe: Int32 = 1
        _ = Darwin.setsockopt(
            fd,
            SOL_SOCKET,
            SO_NOSIGPIPE,
            &noSigPipe,
            socklen_t(MemoryLayout<Int32>.size)
        )

        var timeout = timeval(tv_sec: timeoutSeconds, tv_usec: 0)
        _ = Darwin.setsockopt(
            fd,
            SOL_SOCKET,
            SO_RCVTIMEO,
            &timeout,
            socklen_t(MemoryLayout<timeval>.size)
        )
        _ = Darwin.setsockopt(
            fd,
            SOL_SOCKET,
            SO_SNDTIMEO,
            &timeout,
            socklen_t(MemoryLayout<timeval>.size)
        )

        let connectResult: Int32 = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPtr in
                Darwin.connect(fd, sockaddrPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connectResult == 0 else {
            let err = errno
            throw connectError(for: err)
        }

        try writeAll(requestData, to: fd)
        let responseData = try readLine(from: fd)

        guard !responseData.isEmpty else {
            throw CLIError(
                code: .daemonUnavailable,
                message: "GMS 后台服务意外中断连接且未返回结果，请运行 gms-cli doctor 检查服务。",
                exitCode: .runtimeError
            )
        }

        do {
            return try IPCJSON.decodeLine(IPCResponse.self, from: responseData)
        } catch {
            throw CLIError(
                code: .internalError,
                message: "无法解析后台服务返回的数据，请确认 gms-cli 与 GMS 应用版本一致（详情：\(error.localizedDescription)）。",
                exitCode: .runtimeError
            )
        }
    }

    private func connectError(for err: Int32) -> CLIError {
        let reason = posixErrorString(err)
        switch err {
        case ENOENT, ECONNREFUSED:
            return CLIError(
                code: .daemonUnavailable,
                message: "GMS 后台服务未运行，请运行 gms-cli service start 或 gms-cli doctor（路径：'\(socketPath)'，原因：\(reason)）。",
                exitCode: .runtimeError, connection: .init(path: socketPath, reason: "未找到服务套接字或服务未响应。")
            )
        case EACCES, EPERM:
            return CLIError(
                code: .daemonUnavailable,
                message: "无法访问 GMS 后台服务，请确认当前登录用户与运行 /Applications/gms.app 的用户一致（路径：'\(socketPath)'，原因：\(reason)）。",
                exitCode: .runtimeError, connection: .init(path: socketPath, reason: "当前用户无权访问此服务。")
            )
        default:
            return CLIError(
                code: .daemonUnavailable,
                message: "无法连接到 GMS 后台服务，请运行 gms-cli doctor 检查服务（路径：'\(socketPath)'，原因：\(reason)）。",
                exitCode: .runtimeError, connection: .init(path: socketPath, reason: "本机服务连接失败，错误代码 \(err)。")
            )
        }
    }

    private func writeAll(_ data: Data, to fd: Int32) throws(CLIError) {
        let writeErrno: Int32? = data.withUnsafeBytes { rawBuffer in
            guard let basePtr = rawBuffer.baseAddress else { return nil }
            var totalWritten = 0
            while totalWritten < rawBuffer.count {
                let written = Darwin.write(
                    fd,
                    basePtr.advanced(by: totalWritten),
                    rawBuffer.count - totalWritten
                )
                if written > 0 {
                    totalWritten += written
                } else if written < 0 {
                    let err = errno
                    if err == EINTR {
                        continue
                    }
                    return err
                } else {
                    return EPIPE
                }
            }
            return nil
        }

        if let err = writeErrno {
            if err == EAGAIN || err == EWOULDBLOCK {
                throw CLIError(
                    code: .daemonUnavailable,
                    message: "向 GMS 后台服务发送请求超时（\(timeoutSeconds) 秒），请运行 gms-cli doctor 检查服务。",
                    exitCode: .runtimeError
                )
            }
            throw CLIError(
                code: .daemonUnavailable,
                message: "与 GMS 后台服务通信中断，请运行 gms-cli doctor 检查服务（原因：\(posixErrorString(err))）。",
                exitCode: .runtimeError
            )
        }
    }

    private func readLine(from fd: Int32) throws(CLIError) -> Data {
        var received = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        let maxBufferedWithoutNewline = IPCConstants.maxMessageBytes + 1

        while true {
            let bytesRead: Int = buffer.withUnsafeMutableBytes { rawBuffer in
                guard let basePtr = rawBuffer.baseAddress else { return -1 }
                return Darwin.read(fd, basePtr, rawBuffer.count)
            }

            if bytesRead > 0 {
                if let newlineIndex = buffer[0..<bytesRead].firstIndex(of: 0x0A) {
                    if received.count + newlineIndex > IPCConstants.maxMessageBytes {
                        throw CLIError(
                            code: .internalError,
                            message: "后台服务返回的数据超过单条消息大小上限（\(IPCConstants.maxMessageBytes) 字节），请运行 gms-cli doctor 检查服务。",
                            exitCode: .runtimeError
                        )
                    }
                    received.append(contentsOf: buffer[0..<newlineIndex])
                    return received
                }

                received.append(contentsOf: buffer[0..<bytesRead])
                if received.count > maxBufferedWithoutNewline {
                    throw CLIError(
                        code: .internalError,
                        message: "后台服务返回的数据超过单条消息大小上限（\(IPCConstants.maxMessageBytes) 字节），请运行 gms-cli doctor 检查服务。",
                        exitCode: .runtimeError
                    )
                }
            } else if bytesRead == 0 {
                if received.count > IPCConstants.maxMessageBytes {
                    throw CLIError(
                        code: .internalError,
                        message: "后台服务返回的数据超过单条消息大小上限（\(IPCConstants.maxMessageBytes) 字节），请运行 gms-cli doctor 检查服务。",
                        exitCode: .runtimeError
                    )
                }
                return received
            } else {
                let err = errno
                if err == EINTR {
                    continue
                }
                if err == EAGAIN || err == EWOULDBLOCK {
                    throw CLIError(
                        code: .daemonUnavailable,
                        message: "GMS 后台服务在 \(timeoutSeconds) 秒内未响应，请运行 gms-cli doctor 检查服务。",
                        exitCode: .runtimeError
                    )
                }
                throw CLIError(
                    code: .daemonUnavailable,
                    message: "读取 GMS 后台服务响应失败，请运行 gms-cli doctor 检查服务（原因：\(posixErrorString(err))）。",
                    exitCode: .runtimeError
                )
            }
        }
    }

    private func posixErrorString(_ err: Int32) -> String {
        String(cString: Darwin.strerror(err))
    }
}

// MARK: - CLI Entry Point

@main
struct GMSCLI {
    static func main() {
        // Prevent abrupt termination on broken pipe when daemon disconnects mid-write.
        _ = Darwin.signal(SIGPIPE, SIG_IGN)

        let exitCode = run(arguments: ProcessInfo.processInfo.arguments)
        Darwin.fflush(Darwin.stdout)
        Darwin.exit(exitCode.rawValue)
    }

    private static func run(arguments: [String]) -> CLIExitCode {
        var format: CLIArgumentParser.OutputFormat = .text
        do {
            try CLIArgumentParser.readFormat(arguments: arguments, format: &format)
            switch try CLIArgumentParser.parse(arguments: arguments) {
            case .version:
                if format == .json { print(try IPCJSON.encodeString(["version": IPCConstants.version])) }
                else { print(Page("gms-cli " + IPCConstants.version, badge: Label("Give Me Screen", .muted)).rendered()) }
                return .success
            case let .manage(path, command, args):
                return try Management(socket: path, json: format == .json).run(command, args)
            case .help(let topic):
                let page = CommandHelp.page(topic)
                if format == .json {
                    print(try IPCJSON.encodeString(["help": Layout(width: 88, colors: false).render(page)]))
                } else {
                    print(page.rendered())
                }
                return .success
            case let .request(socketPath, request):
                let response = try UnixSocketClient(socketPath: socketPath).send(request)
                emit(response, format: format)
                return response.isOK ? .success : .runtimeError
            }
        } catch ConsoleError.interrupted {
            return .success
        } catch let error as CLIError {
            emit(.error(error.code, message: error.message), format: format, connection: error.connection)
            return error.exitCode
        } catch {
            emit(.error(.internalError, message: error.localizedDescription), format: format)
            return .runtimeError
        }
    }

    private static func emit(_ response: IPCResponse, format: CLIArgumentParser.OutputFormat, connection: CLIError.Connection? = nil) {
        if format == .json {
            emitJSON(response)
        } else if case .error(let error) = response {
            let page = ChineseOutput.failure(error, connection: connection)
            FileHandle.standardError.write(Data((page.rendered(to: STDERR_FILENO) + "\n").utf8))
        } else {
            print(ChineseOutput.page(response).rendered())
        }
    }

    private static func emitJSON(_ response: IPCResponse) {
        if let line = try? IPCJSON.encodeString(response) {
            print(line)
            return
        }
        // Fallback single-line JSON if encoding ever fails unexpectedly.
        print("{\"errorCode\":\"ERR_INTERNAL\",\"message\":\"输出结果格式化失败，请重试。\",\"ok\":false}")
    }
}
