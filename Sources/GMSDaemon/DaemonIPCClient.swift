import Darwin
import Foundation
import SharedProtocol

struct DaemonIPCResult: Sendable {
    let response: IPCResponse
    let peerPID: Int32?
    let peerStartedAt: Date?
}

enum DaemonIPCError: LocalizedError, Sendable {
    case offline(String)
    case permissionDenied(String)
    case timeout
    case protocolError(String)

    var errorDescription: String? {
        switch self {
        case let .offline(detail):
            return detail
        case let .permissionDenied(detail):
            return detail
        case .timeout:
            return "后台服务响应超时，请稍后重试。"
        case let .protocolError(detail):
            return detail
        }
    }

    var isOffline: Bool {
        if case .offline = self { return true }
        return false
    }
}

/// Lightweight Unix domain socket client used by the ephemeral Control Center GUI
/// to communicate with the headless background GMSDaemon process.
struct DaemonIPCClient: Sendable {
    let socketPath: String
    let timeoutSeconds: Int

    init(socketPath: String, timeoutSeconds: Int = 3) {
        self.socketPath = socketPath
        self.timeoutSeconds = timeoutSeconds
    }

    func send(_ request: IPCRequest) throws -> DaemonIPCResult {
        let requestData: Data
        do {
            requestData = try IPCJSON.encodeLine(request)
        } catch {
            throw DaemonIPCError.protocolError("请求编码失败：\(error.localizedDescription)")
        }

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw DaemonIPCError.offline("无法创建本地连接：\(posixMessage(errno))")
        }
        defer { Darwin.close(fd) }

        var noSigPipe: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var timeout = timeval(tv_sec: timeoutSeconds, tv_usec: 0)
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8CString)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count <= maxLen else {
            throw DaemonIPCError.protocolError("服务通信路径过长。")
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, byte) in pathBytes.enumerated() {
                raw[i] = UInt8(bitPattern: byte)
            }
        }

        let connected: Int32 = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else {
            let err = errno
            switch err {
            case ENOENT, ECONNREFUSED:
                throw DaemonIPCError.offline("后台服务未运行。")
            case EACCES, EPERM:
                throw DaemonIPCError.permissionDenied("当前账号无权访问后台服务，请确认使用同一用户启动。")
            default:
                throw DaemonIPCError.offline("无法连接后台服务（\(posixMessage(err))）。")
            }
        }

        let peerPID = Self.readPeerPID(fd: fd)
        let peerStartedAt = peerPID.flatMap(Self.readProcessStartDate(pid:))

        try writeAll(requestData, to: fd)
        let responseData = try readLine(from: fd)
        guard !responseData.isEmpty else {
            throw DaemonIPCError.offline("后台服务连接意外断开。")
        }

        do {
            let response = try IPCJSON.decodeLine(IPCResponse.self, from: responseData)
            return DaemonIPCResult(response: response, peerPID: peerPID, peerStartedAt: peerStartedAt)
        } catch {
            throw DaemonIPCError.protocolError("无法解析后台服务返回的数据：\(error.localizedDescription)")
        }
    }

    private func writeAll(_ data: Data, to fd: Int32) throws {
        let writeErr: Int32? = data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return nil }
            var total = 0
            while total < raw.count {
                let written = Darwin.write(fd, base.advanced(by: total), raw.count - total)
                if written > 0 {
                    total += written
                } else if written < 0 {
                    let err = errno
                    if err == EINTR { continue }
                    return err
                } else {
                    return EPIPE
                }
            }
            return nil
        }

        if let err = writeErr {
            if err == EAGAIN || err == EWOULDBLOCK {
                throw DaemonIPCError.timeout
            }
            throw DaemonIPCError.offline("与后台服务通信中断（\(posixMessage(err))）。")
        }
    }

    private func readLine(from fd: Int32) throws -> Data {
        var received = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        let maxWithoutNewline = IPCConstants.maxMessageBytes + 1

        while true {
            let count: Int = buffer.withUnsafeMutableBytes { raw in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.read(fd, base, raw.count)
            }
            if count > 0 {
                if let nl = buffer[0..<count].firstIndex(of: 0x0A) {
                    if received.count + nl > IPCConstants.maxMessageBytes {
                        throw DaemonIPCError.protocolError("后台服务返回消息超过大小上限。")
                    }
                    received.append(contentsOf: buffer[0..<nl])
                    return received
                }
                received.append(contentsOf: buffer[0..<count])
                if received.count > maxWithoutNewline {
                    throw DaemonIPCError.protocolError("后台服务返回消息超过大小上限。")
                }
            } else if count == 0 {
                return received
            } else {
                let err = errno
                if err == EINTR { continue }
                if err == EAGAIN || err == EWOULDBLOCK {
                    throw DaemonIPCError.timeout
                }
                throw DaemonIPCError.offline("读取后台服务响应失败（\(posixMessage(err))）。")
            }
        }
    }

    private static func readPeerPID(fd: Int32) -> Int32? {
        var pid: pid_t = 0
        var length = socklen_t(MemoryLayout<pid_t>.size)
        let rc = Darwin.getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &length)
        return (rc == 0 && pid > 0) ? pid : nil
    }

    private static func readProcessStartDate(pid: Int32) -> Date? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        let written = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
        guard written == size, info.pbi_start_tvsec > 0 else { return nil }
        let seconds = Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000.0
        return Date(timeIntervalSince1970: seconds)
    }

    private func posixMessage(_ err: Int32) -> String {
        String(cString: Darwin.strerror(err))
    }
}
