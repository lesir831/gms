// Sources/GMSDaemonCore/UnixSocketServer.swift
import Darwin
import Foundation
import SharedProtocol

/// POSIX `AF_UNIX`/`SOCK_STREAM` server enforcing `0600` socket permissions,
/// `LOCAL_PEERCRED` same-UID verification, non-blocking kqueue (`DispatchSource`) client I/O,
/// bounded concurrency, and single-line `\n`-delimited UTF-8 JSON framing.
public final class UnixSocketServer: @unchecked Sendable {
    private static let ioQueueKey = DispatchSpecificKey<UInt8>()
    private static let listenBacklog: Int32 = 128
    private static let maxActiveConnections: Int = 64
    private static let socketReadTimeoutSeconds: Int = 10
    private static let socketWriteTimeoutSeconds: Int = 10
    private static let initialReadBufferCapacity: Int = 256
    private static let stackReadChunkCapacity: Int = 4096
    private static let maxTooLargeDrainBytes: Int = 65_536

    private enum LifecycleState {
        case stopped
        case starting
        case running
        case stopping
    }

    public let socketPath: String
    private let handler: any IPCRequestHandling

    private let lifecycleCondition = NSCondition()
    private var lifecycleState: LifecycleState = .stopped
    private var acceptSource: DispatchSourceRead?
    private var listenFD: Int32 = -1
    private var boundSocketIdentity: stat?
    private var cancelCompletionSemaphore: DispatchSemaphore?

    /// Single serial reactor queue driving both `accept()` and non-blocking client I/O.
    private let ioQueue: DispatchQueue

    // Accessed strictly on `ioQueue`:
    private var activeConnections: [Int32: ClientConnection] = [:]
    private var isAcceptSuspended: Bool = false

    public init(
        socketPath: String = IPCConstants.defaultSocketPath(),
        handler: any IPCRequestHandling
    ) {
        self.socketPath = socketPath
        self.handler = handler
        let queue = DispatchQueue(label: "net.lesir.gms.unix-socket.io", qos: .userInitiated)
        queue.setSpecific(key: Self.ioQueueKey, value: 1)
        self.ioQueue = queue
    }

    deinit {
        stop()
    }

    public var isRunning: Bool {
        lifecycleCondition.lock()
        defer { lifecycleCondition.unlock() }
        return lifecycleState == .running
    }

    /// Creates the parent directory (`0o700`), removes any stale socket file, binds the Unix domain
    /// socket, immediately sets `chmod(..., 0o600)`, and begins accepting non-blocking connections.
    public func start() throws {
        lifecycleCondition.lock()
        while lifecycleState == .stopping {
            lifecycleCondition.wait()
        }
        if lifecycleState == .running || lifecycleState == .starting {
            lifecycleCondition.unlock()
            return
        }
        lifecycleState = .starting
        lifecycleCondition.unlock()

        var boundFD: Int32 = -1
        var boundIdentity: stat?

        do {
            try ensureParentDirectory()
            var address = try makeSockAddrUn(path: socketPath)

            var existing = stat()
            if Darwin.lstat(socketPath, &existing) == 0 {
                guard existing.st_mode & S_IFMT == S_IFSOCK, existing.st_uid == getuid() else {
                    throw DaemonError.internalError("Socket path is occupied by another file: \(socketPath)")
                }
                guard Darwin.unlink(socketPath) == 0 else {
                    throw DaemonError.internalError("Cannot remove stale socket: \(posixErrorDescription(errno))")
                }
            } else if errno != ENOENT {
                throw DaemonError.internalError("Cannot inspect socket path: \(posixErrorDescription(errno))")
            }

            let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else {
                throw DaemonError.internalError("socket(AF_UNIX) failed: \(posixErrorDescription(errno))")
            }
            boundFD = fd

            var noSigPipe: Int32 = 1
            _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

            let bindResult: Int32 = withUnsafePointer(to: &address) { addrPtr in
                addrPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                    Darwin.bind(fd, saPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            guard bindResult == 0 else {
                throw DaemonError.internalError(
                    "bind(\(socketPath)) failed: \(posixErrorDescription(errno))"
                )
            }
            var bound = stat()
            guard Darwin.lstat(socketPath, &bound) == 0, bound.st_mode & S_IFMT == S_IFSOCK,
                  bound.st_uid == getuid() else {
                throw DaemonError.internalError("Cannot identify the newly bound socket")
            }
            boundIdentity = bound

            // Enforce 0600 permissions immediately after bind and BEFORE listen.
            guard Darwin.chmod(socketPath, mode_t(0o600)) == 0 else {
                throw DaemonError.internalError(
                    "chmod(\(socketPath), 0600) failed: \(posixErrorDescription(errno))"
                )
            }

            guard Darwin.listen(fd, Self.listenBacklog) == 0 else {
                throw DaemonError.internalError(
                    "listen(\(socketPath)) failed: \(posixErrorDescription(errno))"
                )
            }

            let currentFlags = Darwin.fcntl(fd, F_GETFL, 0)
            if currentFlags >= 0 {
                _ = Darwin.fcntl(fd, F_SETFL, currentFlags | O_NONBLOCK)
            }

            let cancelSemaphore = DispatchSemaphore(value: 0)
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: ioQueue)
            source.setEventHandler { [weak self] in
                autoreleasepool {
                    self?.acceptPendingConnections(listenFD: fd)
                }
            }
            source.setCancelHandler {
                autoreleasepool {
                    Darwin.close(fd)
                    cancelSemaphore.signal()
                }
            }

            // Publish and resume `source` while still in `.starting` so `stop()` can never
            // cancel an unresumed DispatchSource (which would trap libdispatch).
            lifecycleCondition.lock()
            self.boundSocketIdentity = boundIdentity
            self.listenFD = fd
            self.acceptSource = source
            self.cancelCompletionSemaphore = cancelSemaphore
            source.resume()
            self.lifecycleState = .running
            lifecycleCondition.broadcast()
            lifecycleCondition.unlock()
        } catch {
            if boundFD >= 0 {
                Darwin.close(boundFD)
            }
            removeBoundSocket(matching: boundIdentity)
            lifecycleCondition.lock()
            lifecycleState = .stopped
            lifecycleCondition.broadcast()
            lifecycleCondition.unlock()
            throw error
        }
    }

    /// Stops accepting new connections, closes active client sockets and the listening descriptor,
    /// and removes the socket file.
    public func stop() {
        let onIOQueue = DispatchQueue.getSpecific(key: Self.ioQueueKey) != nil

        lifecycleCondition.lock()
        while lifecycleState == .starting && !onIOQueue {
            lifecycleCondition.wait()
        }
        guard lifecycleState == .running else {
            lifecycleCondition.unlock()
            return
        }
        lifecycleState = .stopping
        let sourceToCancel = acceptSource
        let semaphoreToWait = cancelCompletionSemaphore
        let boundIdentity = boundSocketIdentity
        boundSocketIdentity = nil
        acceptSource = nil
        listenFD = -1
        cancelCompletionSemaphore = nil
        lifecycleCondition.unlock()

        let teardownReactor: () -> Void = {
            autoreleasepool {
                if self.isAcceptSuspended {
                    self.isAcceptSuspended = false
                    sourceToCancel?.resume()
                }
                sourceToCancel?.cancel()

                let connections = Array(self.activeConnections.values)
                for connection in connections {
                    connection.forceClose()
                }
            }
        }

        if onIOQueue {
            teardownReactor()
        } else {
            ioQueue.sync(execute: teardownReactor)
            if let semaphoreToWait {
                _ = semaphoreToWait.wait(timeout: .now() + .seconds(2))
            }
        }

        removeBoundSocket(matching: boundIdentity)

        lifecycleCondition.lock()
        lifecycleState = .stopped
        lifecycleCondition.broadcast()
        lifecycleCondition.unlock()
    }

    // MARK: - Connection Acceptance & Backpressure (ioQueue-only)

    private func acceptPendingConnections(listenFD: Int32) {
        let expectedUID = Darwin.getuid()

        while true {
            if activeConnections.count >= Self.maxActiveConnections {
                if !isAcceptSuspended, let source = currentAcceptSource() {
                    isAcceptSuspended = true
                    source.suspend()
                }
                break
            }

            var clientAddr = sockaddr_storage()
            var clientAddrLen = socklen_t(MemoryLayout<sockaddr_storage>.size)

            let clientFD: Int32 = withUnsafeMutablePointer(to: &clientAddr) { addrPtr in
                addrPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                    Darwin.accept(listenFD, saPtr, &clientAddrLen)
                }
            }

            if clientFD < 0 {
                if errno == EINTR {
                    continue
                }
                if errno == EAGAIN || errno == EWOULDBLOCK {
                    break
                }
                break
            }

            var noSigPipe: Int32 = 1
            _ = Darwin.setsockopt(
                clientFD,
                SOL_SOCKET,
                SO_NOSIGPIPE,
                &noSigPipe,
                socklen_t(MemoryLayout<Int32>.size)
            )

            // Reject any peer whose UID does not match the daemon UID immediately.
            guard Self.verifyPeerCredentials(clientFD: clientFD, expectedUID: expectedUID) else {
                Darwin.close(clientFD)
                continue
            }

            // Ensure non-blocking mode for event-driven DispatchSource I/O.
            let clientFlags = Darwin.fcntl(clientFD, F_GETFL, 0)
            guard clientFlags >= 0,
                  Darwin.fcntl(clientFD, F_SETFL, clientFlags | O_NONBLOCK) == 0 else {
                Darwin.close(clientFD)
                continue
            }

            let connection = ClientConnection(
                fd: clientFD,
                server: self,
                ioQueue: ioQueue,
                handler: handler
            )
            activeConnections[clientFD] = connection
            connection.startReading()
        }
    }

    private func currentAcceptSource() -> DispatchSourceRead? {
        lifecycleCondition.lock()
        defer { lifecycleCondition.unlock() }
        return acceptSource
    }

    private func connectionDidClose(fd: Int32) {
        activeConnections.removeValue(forKey: fd)
        if isAcceptSuspended && activeConnections.count < Self.maxActiveConnections {
            if let source = currentAcceptSource() {
                isAcceptSuspended = false
                source.resume()
            }
        }
    }

    private static func verifyPeerCredentials(clientFD: Int32, expectedUID: uid_t) -> Bool {
        var cred = xucred()
        var credLen = socklen_t(MemoryLayout<xucred>.size)
        let result = Darwin.getsockopt(clientFD, SOL_LOCAL, LOCAL_PEERCRED, &cred, &credLen)
        guard result == 0,
              credLen == socklen_t(MemoryLayout<xucred>.size),
              cred.cr_version == UInt32(XUCRED_VERSION),
              cred.cr_uid == expectedUID else {
            return false
        }
        return true
    }

    // MARK: - Non-Blocking Client Connection State Machine (ioQueue-only)

    private final class ClientConnection: @unchecked Sendable {
        private let fd: Int32
        private weak var server: UnixSocketServer?
        private let ioQueue: DispatchQueue
        private let handler: any IPCRequestHandling

        private var readSource: DispatchSourceRead?
        private var writeSource: DispatchSourceWrite?
        private var deadlineTimer: DispatchSourceTimer?
        private var activeFDSourceCount: Int = 0

        private var readBuffer: Data
        private var writeBuffer: Data = Data()
        private var writeOffset: Int = 0
        private var shutdownWriteOnCompletion: Bool = false
        private var drainUnreadOnClose: Bool = false
        private var readingFinished: Bool = false
        private var closed: Bool = false
        private var fdClosed: Bool = false

        init(
            fd: Int32,
            server: UnixSocketServer,
            ioQueue: DispatchQueue,
            handler: any IPCRequestHandling
        ) {
            self.fd = fd
            self.server = server
            self.ioQueue = ioQueue
            self.handler = handler
            self.readBuffer = Data(capacity: UnixSocketServer.initialReadBufferCapacity)
        }

        func startReading() {
            guard !closed else { return }

            scheduleDeadline(seconds: UnixSocketServer.socketReadTimeoutSeconds) { [weak self] in
                self?.handleReadTimeout()
            }

            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: ioQueue)
            activeFDSourceCount += 1
            source.setEventHandler { [weak self] in
                autoreleasepool {
                    self?.handleReadable()
                }
            }
            source.setCancelHandler {
                autoreleasepool {
                    self.onFDSourceCancelled()
                }
            }
            self.readSource = source
            source.resume()
        }

        func forceClose() {
            finishAndClose()
        }

        private func handleReadTimeout() {
            guard !closed, !readingFinished else { return }
            finishReading()
            let response = IPCResponse.error(
                .invalidRequest,
                message: "Timed out waiting for IPC request"
            )
            beginWriteResponse(response, shutdownWrite: false, drainUnread: false)
        }

        private func handleReadable() {
            guard !closed, !readingFinished else { return }

            withUnsafeTemporaryAllocation(
                of: UInt8.self,
                capacity: UnixSocketServer.stackReadChunkCapacity
            ) { tempBuffer in
                guard let baseAddress = tempBuffer.baseAddress else { return }

                while !readingFinished && !closed {
                    let bytesRead = Darwin.read(fd, baseAddress, tempBuffer.count)
                    if bytesRead < 0 {
                        let err = errno
                        if err == EINTR {
                            continue
                        }
                        if err == EAGAIN || err == EWOULDBLOCK {
                            return
                        }
                        finishReading()
                        let response = IPCResponse.error(
                            .invalidRequest,
                            message: "Failed to read IPC request: \(UnixSocketServer.posixErrorDescription(err))"
                        )
                        beginWriteResponse(response, shutdownWrite: false, drainUnread: false)
                        return
                    }

                    if bytesRead == 0 {
                        finishReading()
                        if readBuffer.isEmpty {
                            finishAndClose()
                        } else {
                            dispatchDecodedLine()
                        }
                        return
                    }

                    let slice = UnsafeBufferPointer(start: baseAddress, count: Int(bytesRead))
                    if let newlineIndex = slice.firstIndex(of: 0x0A) {
                        if readBuffer.count + newlineIndex > IPCConstants.maxMessageBytes {
                            finishReading()
                            sendTooLargeError()
                            return
                        }
                        if newlineIndex > 0 {
                            readBuffer.append(baseAddress, count: newlineIndex)
                        }
                        finishReading()
                        dispatchDecodedLine()
                        return
                    } else {
                        if readBuffer.count + slice.count > IPCConstants.maxMessageBytes {
                            finishReading()
                            sendTooLargeError()
                            return
                        }
                        readBuffer.append(baseAddress, count: slice.count)
                    }
                }
            }
        }

        private func finishReading() {
            readingFinished = true
            cancelDeadlineTimer()
            if let source = readSource {
                readSource = nil
                source.cancel()
            }
        }

        private func sendTooLargeError() {
            readBuffer.removeAll(keepingCapacity: false)
            let response = IPCResponse.error(
                .invalidRequest,
                message: "IPC request exceeds maximum allowed size of \(IPCConstants.maxMessageBytes) bytes"
            )
            beginWriteResponse(response, shutdownWrite: true, drainUnread: true)
        }

        private func dispatchDecodedLine() {
            let lineData = readBuffer
            readBuffer.removeAll(keepingCapacity: false)

            let request: IPCRequest
            do {
                request = try IPCJSON.decodeLine(IPCRequest.self, from: lineData)
            } catch {
                let response = IPCResponse.error(
                    .invalidRequest,
                    message: "Invalid JSON IPC request: \(error.localizedDescription)"
                )
                beginWriteResponse(response, shutdownWrite: false, drainUnread: false)
                return
            }

            let requestHandler = handler
            let queue = ioQueue
            Task {
                let response = await requestHandler.handle(request)
                queue.async {
                    autoreleasepool {
                        self.beginWriteResponse(response, shutdownWrite: false, drainUnread: false)
                    }
                }
            }
        }

        private func beginWriteResponse(
            _ response: IPCResponse,
            shutdownWrite: Bool,
            drainUnread: Bool
        ) {
            guard !closed else { return }

            let payload: Data
            do {
                payload = try IPCJSON.encodeLine(response)
            } catch {
                let fallback = IPCResponse.error(.internalError, message: "Failed to encode IPC response")
                guard let fallbackData = try? IPCJSON.encodeLine(fallback) else {
                    finishAndClose()
                    return
                }
                payload = fallbackData
            }

            writeBuffer = payload
            writeOffset = 0
            shutdownWriteOnCompletion = shutdownWrite
            drainUnreadOnClose = drainUnread

            if tryFlushWriteBuffer() {
                completeWriteAndClose()
                return
            }

            guard !closed else { return }

            scheduleDeadline(seconds: UnixSocketServer.socketWriteTimeoutSeconds) { [weak self] in
                self?.finishAndClose()
            }

            let source = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: ioQueue)
            activeFDSourceCount += 1
            source.setEventHandler { [weak self] in
                autoreleasepool {
                    self?.handleWritable()
                }
            }
            source.setCancelHandler {
                autoreleasepool {
                    self.onFDSourceCancelled()
                }
            }
            self.writeSource = source
            source.resume()
        }

        private func handleWritable() {
            guard !closed else { return }
            if tryFlushWriteBuffer() {
                completeWriteAndClose()
            }
        }

        /// Attempts to flush `writeBuffer` from `writeOffset` using non-blocking `write`.
        /// Returns `true` when all bytes have been written; calls `finishAndClose()` on fatal errors.
        private func tryFlushWriteBuffer() -> Bool {
            let totalCount = writeBuffer.count
            guard writeOffset < totalCount else { return true }

            var shouldCloseOnError = false
            writeBuffer.withUnsafeBytes { rawBuffer in
                guard let baseAddress = rawBuffer.baseAddress else {
                    writeOffset = totalCount
                    return
                }

                while writeOffset < totalCount {
                    let ptr = baseAddress.advanced(by: writeOffset)
                    let written = Darwin.write(fd, ptr, totalCount - writeOffset)
                    if written < 0 {
                        let err = errno
                        if err == EINTR {
                            continue
                        }
                        if err == EAGAIN || err == EWOULDBLOCK {
                            return
                        }
                        shouldCloseOnError = true
                        return
                    }
                    if written == 0 {
                        shouldCloseOnError = true
                        return
                    }
                    writeOffset += written
                }
            }

            if shouldCloseOnError {
                finishAndClose()
                return false
            }

            return writeOffset >= totalCount
        }

        private func completeWriteAndClose() {
            if shutdownWriteOnCompletion {
                _ = Darwin.shutdown(fd, SHUT_WR)
            }
            if drainUnreadOnClose {
                drainBufferedUnreadBytes()
            }
            finishAndClose()
        }

        private func drainBufferedUnreadBytes() {
            var remainingBudget = UnixSocketServer.maxTooLargeDrainBytes
            withUnsafeTemporaryAllocation(
                of: UInt8.self,
                capacity: UnixSocketServer.stackReadChunkCapacity
            ) { tempBuffer in
                guard let baseAddress = tempBuffer.baseAddress else { return }
                while remainingBudget > 0 {
                    let toRead = min(tempBuffer.count, remainingBudget)
                    let bytesRead = Darwin.read(fd, baseAddress, toRead)
                    if bytesRead <= 0 {
                        break
                    }
                    remainingBudget -= Int(bytesRead)
                }
            }
        }

        private func scheduleDeadline(seconds: Int, handler: @escaping () -> Void) {
            cancelDeadlineTimer()
            let timer = DispatchSource.makeTimerSource(queue: ioQueue)
            timer.schedule(deadline: .now() + .seconds(seconds), leeway: .milliseconds(100))
            timer.setEventHandler {
                autoreleasepool {
                    handler()
                }
            }
            deadlineTimer = timer
            timer.resume()
        }

        private func cancelDeadlineTimer() {
            if let timer = deadlineTimer {
                deadlineTimer = nil
                timer.cancel()
            }
        }

        private func finishAndClose() {
            guard !closed else { return }
            closed = true
            readingFinished = true
            writeBuffer.removeAll(keepingCapacity: false)
            readBuffer.removeAll(keepingCapacity: false)

            cancelDeadlineTimer()

            if let source = readSource {
                readSource = nil
                source.cancel()
            }
            if let source = writeSource {
                writeSource = nil
                source.cancel()
            }

            if activeFDSourceCount == 0 {
                finalizeFDClose()
            }
        }

        private func onFDSourceCancelled() {
            activeFDSourceCount -= 1
            if closed && activeFDSourceCount == 0 {
                finalizeFDClose()
            }
        }

        private func finalizeFDClose() {
            guard !fdClosed else { return }
            fdClosed = true
            Darwin.close(fd)
            server?.connectionDidClose(fd: fd)
        }
    }

    // MARK: - Path & Filesystem Helpers

    private func removeBoundSocket(matching expected: stat?) {
        var current = stat()
        guard let expected, Darwin.lstat(socketPath, &current) == 0,
              current.st_mode & S_IFMT == S_IFSOCK, current.st_dev == expected.st_dev,
              current.st_ino == expected.st_ino else { return }
        _ = Darwin.unlink(socketPath)
    }

    private func ensureParentDirectory() throws {
        let socketURL = URL(fileURLWithPath: socketPath)
        let parentURL = socketURL.deletingLastPathComponent()
        let parentPath = parentURL.path

        var isDir: ObjCBool = false
        let existedBefore = FileManager.default.fileExists(atPath: parentPath, isDirectory: &isDir)

        if !existedBefore {
            try FileManager.default.createDirectory(
                at: parentURL,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            _ = Darwin.chmod(parentPath, mode_t(0o700))
        } else if !isDir.boolValue {
            throw DaemonError.internalError("Socket parent path exists and is not a directory: \(parentPath)")
        } else {
            // Restrict existing dedicated GMS directory to 0o700 without modifying shared dirs like /tmp.
            let resolvedParentPath = parentURL.resolvingSymlinksInPath().path
            var st = stat()
            if Darwin.lstat(resolvedParentPath, &st) == 0,
               st.st_uid == Darwin.getuid(),
               (st.st_mode & S_ISVTX) == 0,
               parentURL.lastPathComponent == "GMS" {
                _ = Darwin.chmod(resolvedParentPath, mode_t(0o700))
            }
        }
    }

    private func makeSockAddrUn(path: String) throws -> sockaddr_un {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        #if os(macOS)
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        #endif

        let pathBytes = Array(path.utf8)
        let maxPathLen = MemoryLayout.size(ofValue: addr.sun_path) - 1
        guard !pathBytes.isEmpty, pathBytes.count <= maxPathLen else {
            throw DaemonError.internalError(
                "Unix socket path length \(pathBytes.count) exceeds maximum \(maxPathLen) bytes: \(path)"
            )
        }

        withUnsafeMutableBytes(of: &addr.sun_path) { rawBuffer in
            rawBuffer.initializeMemory(as: UInt8.self, repeating: 0)
            for (index, byte) in pathBytes.enumerated() {
                rawBuffer[index] = byte
            }
        }

        return addr
    }

    private static func posixErrorDescription(_ code: Int32) -> String {
        if let cString = Darwin.strerror(code) {
            return "\(String(cString: cString)) (errno=\(code))"
        }
        return "errno=\(code)"
    }

    private func posixErrorDescription(_ code: Int32) -> String {
        Self.posixErrorDescription(code)
    }
}
