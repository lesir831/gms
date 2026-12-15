// Tests/GMSTests/IPCProtocolTests.swift
import Darwin
import Foundation
import GMSDaemonCore
import SharedProtocol
import XCTest

final class IPCProtocolTests: XCTestCase {
    // MARK: - Codable & Spec 4.2 JSON Contract Tests

    func testAllIPCRequestVariantsRoundTrip() throws {
        let requests: [IPCRequest] = [
            .status(),
            .acquire(ttlSeconds: 300, watchPid: 12345, makeVirtualMain: true, taskName: "整理窗口", agentId: "agent-1"),
            .acquire(ttlSeconds: 15, watchPid: nil, makeVirtualMain: false),
            .heartbeat(leaseId: "lease_9f3a", ttlSeconds: 300),
            .moveWindow(app: "com.apple.Safari"),
            .screenshot(outPath: "/tmp/gui_check.png"),
            .release(leaseId: "lease_9f3a", force: false),
            .release(leaseId: nil, force: true)
        ]

        for request in requests {
            let lineData = try IPCJSON.encodeLine(request)
            XCTAssertEqual(lineData.last, 0x0A, "Line-framed IPC message must end with newline")
            let bodyWithoutNewline = lineData.dropLast()
            XCTAssertFalse(bodyWithoutNewline.contains(0x0A), "Single-line JSON must not contain embedded newlines")

            let decoded = try IPCJSON.decodeLine(IPCRequest.self, from: lineData)
            XCTAssertEqual(decoded, request)
        }
    }

    func testAllIPCResponseVariantsAndExactSpec42Keys() throws {
        let fixedDate = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-25T09:15:00Z"))
        let bounds = DisplayBounds(x: 1920, y: 0, width: 1920, height: 1080)
        let leaseDTO = ActiveLeaseDTO(
            leaseId: "lease_9f3a",
            expiresAt: fixedDate,
            virtualDisplayId: 4,
            bounds: bounds,
            watchPid: 4242,
            makeVirtualMain: true,
            taskName: "整理窗口", agentId: "agent-1", acquiredAt: fixedDate
        )

        // 1. status (activeLease: null)
        let statusNil = IPCResponse.status(screenLocked: true, sessionOnConsole: true, activeLease: nil)
        let statusNilJSON = try IPCJSON.encodeString(statusNil)
        XCTAssertEqual(
            statusNilJSON,
            #"{"activeLease":null,"activeLeases":[],"displaysAsleep":null,"ok":true,"screenLocked":true,"sessionOnConsole":true,"systemAsleep":null,"windowCaptureState":"unknown"}"#
        )
        XCTAssertEqual(try IPCJSON.decodeLine(IPCResponse.self, from: statusNilJSON), statusNil)

        // 2. status (with activeLease)
        let statusActive = IPCResponse.status(screenLocked: false, sessionOnConsole: true, activeLease: leaseDTO)
        XCTAssertEqual(try IPCJSON.decodeLine(IPCResponse.self, from: IPCJSON.encodeLine(statusActive)), statusActive)

        // 3. acquire
        let acquire = IPCResponse.acquire(
            leaseId: "lease_9f3a",
            expiresAt: fixedDate,
            virtualDisplayId: 4,
            bounds: bounds
        )
        let acquireJSON = try IPCJSON.encodeString(acquire)
        XCTAssertEqual(
            acquireJSON,
            #"{"bounds":{"height":1080,"width":1920,"x":1920,"y":0},"expiresAt":"2026-11-25T09:15:00Z","leaseId":"lease_9f3a","ok":true,"virtualDisplayId":4}"#
        )
        XCTAssertEqual(try IPCJSON.decodeLine(IPCResponse.self, from: acquireJSON), acquire)

        // 4. heartbeat
        let heartbeat = IPCResponse.heartbeat(leaseId: "lease_9f3a", expiresAt: fixedDate)
        let heartbeatJSON = try IPCJSON.encodeString(heartbeat)
        XCTAssertEqual(
            heartbeatJSON,
            #"{"expiresAt":"2026-11-25T09:15:00Z","leaseId":"lease_9f3a","ok":true}"#
        )
        XCTAssertEqual(try IPCJSON.decodeLine(IPCResponse.self, from: heartbeatJSON), heartbeat)

        // 5. move-window
        let moveWindow = IPCResponse.moveWindow(movedWindows: 2, displayId: 4)
        let moveJSON = try IPCJSON.encodeString(moveWindow)
        XCTAssertEqual(moveJSON, #"{"displayId":4,"movedWindows":2,"ok":true}"#)
        XCTAssertEqual(try IPCJSON.decodeLine(IPCResponse.self, from: moveJSON), moveWindow)

        // 6. screenshot (unescaped slashes)
        let screenshot = IPCResponse.screenshot(path: "/tmp/gui_check.png", width: 3840, height: 2160)
        let shotJSON = try IPCJSON.encodeString(screenshot)
        XCTAssertEqual(shotJSON, #"{"height":2160,"ok":true,"path":"/tmp/gui_check.png","width":3840}"#)
        XCTAssertEqual(try IPCJSON.decodeLine(IPCResponse.self, from: shotJSON), screenshot)

        // 7. release
        let release = IPCResponse.release(released: true, screenLocked: true)
        let releaseJSON = try IPCJSON.encodeString(release)
        XCTAssertEqual(releaseJSON, #"{"ok":true,"released":true,"screenLocked":true}"#)
        XCTAssertEqual(try IPCJSON.decodeLine(IPCResponse.self, from: releaseJSON), release)

        // 8. all error codes
        for code in IPCErrorCode.allCases {
            let errResp = IPCResponse.error(code, message: "Failure: \(code.rawValue)")
            let errJSON = try IPCJSON.encodeString(errResp)
            XCTAssertTrue(errJSON.contains("\"ok\":false"))
            XCTAssertTrue(errJSON.contains("\"errorCode\":\"\(code.rawValue)\""))
            XCTAssertEqual(try IPCJSON.decodeLine(IPCResponse.self, from: errJSON), errResp)
            XCTAssertFalse(errResp.isOK)
            XCTAssertEqual(errResp.errorCode, code)
        }
    }

    func testLegacyStatusDecodesSingleTaskAndUnknownObservations() throws {
        let json = #"""
        {"ok":true,"screenLocked":false,"sessionOnConsole":true,"activeLease":{"leaseId":"old","expiresAt":"2026-12-10T12:00:00Z","virtualDisplayId":4,"bounds":{"x":0,"y":0,"height":1080,"width":1920},"makeVirtualMain":false}}
        """#
        guard case let .status(status) = try IPCJSON.decodeLine(IPCResponse.self, from: json) else {
            return XCTFail("Expected status")
        }
        XCTAssertEqual(status.activeLeases.map(\.leaseId), ["old"])
        XCTAssertNil(status.activeLeases.first?.agentId)
        XCTAssertNil(status.systemAsleep)
        XCTAssertEqual(status.windowCaptureState, .unknown)
    }

    func testFractionalISO8601DateDecodingAndConstants() throws {
        let fractional = #"{"ok":true,"leaseId":"lease_abcd","expiresAt":"2026-11-25T09:15:00.250Z"}"#
        let decoded = try IPCJSON.decodeLine(IPCResponse.self, from: fractional)
        guard case let .heartbeat(hb) = decoded else {
            return XCTFail("Expected heartbeat response")
        }
        XCTAssertEqual(hb.leaseId, "lease_abcd")

        XCTAssertEqual(IPCConstants.bundleIdentifier, "net.lesir.gms")
        XCTAssertEqual(IPCConstants.keychainService, "net.lesir.gms")
        XCTAssertEqual(IPCConstants.launchAgentLabel, "net.lesir.gms")
        XCTAssertEqual(IPCConstants.launchAgentPlistFileName, "net.lesir.gms.plist")
        XCTAssertEqual(IPCConstants.eventSourceUserData, 0x4D524755)
        XCTAssertTrue(IPCConstants.isValidTTL(5))
        XCTAssertTrue(IPCConstants.isValidTTL(15))
        XCTAssertTrue(IPCConstants.isValidTTL(1800))
        XCTAssertFalse(IPCConstants.isValidTTL(4))
        XCTAssertFalse(IPCConstants.isValidTTL(1801))

        let defaultPath = IPCConstants.defaultSocketPath(
            environment: [:],
            homeDirectory: URL(fileURLWithPath: "/Users/example", isDirectory: true)
        )
        XCTAssertEqual(defaultPath, "/Users/example/Library/Application Support/GMS/daemon.sock")

        let envOverride = IPCConstants.defaultSocketPath(
            environment: [IPCConstants.socketEnvironmentVariable: "/tmp/custom.sock"]
        )
        XCTAssertEqual(envOverride, "/tmp/custom.sock")
    }

    // MARK: - Live UnixSocketServer (0600 Mode + LOCAL_PEERCRED + Framing) Tests

    func testSocketStartAndStopPreserveOtherFilesAtEndpoint() throws {
        struct UnusedHandler: IPCRequestHandling {
            func handle(_ request: IPCRequest) async -> IPCResponse {
                .error(.invalidRequest, message: "unexpected request")
            }
        }
        let dir = URL(fileURLWithPath: "/tmp/mrg-ipc-\(UUID())")
        let path = dir.appendingPathComponent("daemon.sock")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let data = Data("existing file".utf8)
        try data.write(to: path)
        let server = UnixSocketServer(socketPath: path.path, handler: UnusedHandler())
        XCTAssertThrowsError(try server.start())
        XCTAssertEqual(try Data(contentsOf: path), data)
        try FileManager.default.removeItem(at: path)
        try server.start()
        defer { server.stop() }
        try FileManager.default.removeItem(at: path)
        try data.write(to: path)
        server.stop()
        XCTAssertEqual(try Data(contentsOf: path), data)
    }

    func testUnixSocketServerEnforces0600PermissionsAndHandlesRoundTrips() throws {
        let tempDir = "/tmp/mrg-ipc-\(UUID().uuidString.prefix(8))"
        let socketPath = "\(tempDir)/daemon.sock"
        try FileManager.default.createDirectory(atPath: tempDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(atPath: tempDir)
        }

        let clock = TestClock()
        let session = MockSessionStateProvider(onConsole: true, screenLocked: true)
        let stateMachine = LeaseStateMachine(
            sessionState: session,
            unlockController: MockUnlockController(sessionState: session),
            virtualDisplayHost: MockVirtualDisplayHost(initialDisplayID: 88),
            privacyCurtain: MockPrivacyCurtain(),
            caffeinateManager: MockCaffeinateManager(),
            processWatcher: MockProcessWatcher(),
            systemLocker: MockSystemLocker(sessionState: session),
            daemonPID: 5555,
            ttlCheckInterval: 1.0,
            now: { clock.now() }
        )

        let server = UnixSocketServer(socketPath: socketPath, handler: stateMachine)
        try server.start()
        defer {
            server.stop()
        }
        XCTAssertTrue(server.isRunning)

        // Strictly verify socket file type and 0o600 permissions (srw-------)
        var st = stat()
        XCTAssertEqual(Darwin.lstat(socketPath, &st), 0, "lstat on bound socket must succeed")
        XCTAssertEqual(st.st_mode & S_IFMT, S_IFSOCK, "Bound path must be a Unix domain socket")
        XCTAssertEqual(st.st_mode & 0o777, 0o600, "Socket permissions MUST be strictly 0600 (srw-------)")
        XCTAssertEqual(st.st_uid, Darwin.getuid())

        // 1. status roundtrip (same-UID LOCAL_PEERCRED succeeds)
        let statusRaw = try sendRawLine(try IPCJSON.encodeLine(IPCRequest.status()), to: socketPath)
        let statusResp = try IPCJSON.decodeLine(IPCResponse.self, from: statusRaw)
        guard case let .status(statusPayload) = statusResp else {
            return XCTFail("Expected status response, got \(statusResp)")
        }
        XCTAssertEqual(statusPayload.screenLocked, true)
        XCTAssertEqual(statusPayload.sessionOnConsole, true)
        XCTAssertNil(statusPayload.activeLease)

        // 2. acquire roundtrip
        let acquireRaw = try sendRawLine(
            try IPCJSON.encodeLine(IPCRequest.acquire(ttlSeconds: 300, makeVirtualMain: false)),
            to: socketPath
        )
        let acquireResp = try IPCJSON.decodeLine(IPCResponse.self, from: acquireRaw)
        guard case let .acquire(acq) = acquireResp else {
            return XCTFail("Expected acquire response, got \(acquireResp)")
        }
        XCTAssertEqual(acq.virtualDisplayId, 88)

        // 3. heartbeat roundtrip
        clock.advance(by: 30)
        let hbRaw = try sendRawLine(
            try IPCJSON.encodeLine(IPCRequest.heartbeat(leaseId: acq.leaseId, ttlSeconds: 600)),
            to: socketPath
        )
        let hbResp = try IPCJSON.decodeLine(IPCResponse.self, from: hbRaw)
        guard case let .heartbeat(hb) = hbResp else {
            return XCTFail("Expected heartbeat response, got \(hbResp)")
        }
        XCTAssertEqual(hb.leaseId, acq.leaseId)

        // 4. release roundtrip
        let releaseRaw = try sendRawLine(
            try IPCJSON.encodeLine(IPCRequest.release(leaseId: acq.leaseId)),
            to: socketPath
        )
        let releaseResp = try IPCJSON.decodeLine(IPCResponse.self, from: releaseRaw)
        guard case let .release(rel) = releaseResp else {
            return XCTFail("Expected release response, got \(releaseResp)")
        }
        XCTAssertTrue(rel.released)
        XCTAssertTrue(rel.screenLocked)

        // 5. malformed JSON -> ERR_INVALID_REQUEST
        let malformedRaw = try sendRawLine(Data("{not valid json\n".utf8), to: socketPath)
        let malformedResp = try IPCJSON.decodeLine(IPCResponse.self, from: malformedRaw)
        XCTAssertEqual(malformedResp.errorCode, .invalidRequest)

        // 6. oversized frame (> 64 KiB) -> ERR_INVALID_REQUEST
        var oversized = Data(repeating: UInt8(ascii: "a"), count: IPCConstants.maxMessageBytes + 128)
        oversized.append(0x0A)
        let oversizedRaw = try sendRawLine(oversized, to: socketPath)
        let oversizedResp = try IPCJSON.decodeLine(IPCResponse.self, from: oversizedRaw)
        XCTAssertEqual(oversizedResp.errorCode, .invalidRequest)

        // Stop removes socket file cleanly
        server.stop()
        XCTAssertFalse(server.isRunning)
        XCTAssertFalse(FileManager.default.fileExists(atPath: socketPath))
    }

    func testUnixSocketServerNonBlockingSlowClientResilienceAndFDCleanup() async throws {
        let tempDir = "/tmp/mrg-slow-\(UUID().uuidString.prefix(8))"
        let socketPath = "\(tempDir)/daemon.sock"
        try FileManager.default.createDirectory(atPath: tempDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(atPath: tempDir)
        }

        let session = MockSessionStateProvider(onConsole: true, screenLocked: true)
        let stateMachine = LeaseStateMachine(
            sessionState: session,
            unlockController: MockUnlockController(sessionState: session),
            virtualDisplayHost: MockVirtualDisplayHost(initialDisplayID: 89),
            privacyCurtain: MockPrivacyCurtain(),
            caffeinateManager: MockCaffeinateManager(),
            processWatcher: MockProcessWatcher(),
            systemLocker: MockSystemLocker(sessionState: session),
            daemonPID: 5556
        )

        let server = UnixSocketServer(socketPath: socketPath, handler: stateMachine)
        try server.start()
        defer {
            server.stop()
        }

        // Record process FD baseline with server listening before opening slow clients.
        let baselineFDs = countOpenFDs()

        // Open 36 simultaneous slow partial-line clients (no trailing '\n') to verify the non-blocking
        // kqueue reactor neither stalls nor spawns blocking threads per client.
        let slowClientCount = 36
        var slowFDs: [Int32] = []
        slowFDs.reserveCapacity(slowClientCount)
        defer {
            for fd in slowFDs {
                Darwin.close(fd)
            }
        }

        let partialBytes = Array(#"{"command":"stat"#.utf8)
        for _ in 0..<slowClientCount {
            let fd = try openConnectedClientSocket(to: socketPath)
            slowFDs.append(fd)
            partialBytes.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    _ = Darwin.write(fd, base, raw.count)
                }
            }
        }

        // Allow server ioQueue to accept and register all 36 partial-line connections.
        try await Task.sleep(nanoseconds: 50_000_000)

        // While all 36 slow clients remain open, 20 concurrent fast status requests MUST succeed promptly.
        // Run blocking POSIX client I/O on a dedicated GCD queue (off Swift Concurrency's cooperative pool,
        // mirroring out-of-process CLI callers so we don't starve the in-process actor executor).
        let fastStart = Date()
        let statusLine = try IPCJSON.encodeLine(IPCRequest.status())
        let clientQueue = DispatchQueue(label: "net.lesir.gms.test-fast-clients", attributes: .concurrent)
        try await withThrowingTaskGroup(of: IPCResponse.self) { group in
            for _ in 0..<20 {
                group.addTask { [socketPath, statusLine] in
                    let raw: Data = try await withCheckedThrowingContinuation { continuation in
                        clientQueue.async {
                            do {
                                continuation.resume(returning: try Self.sendRawLineStatic(statusLine, to: socketPath))
                            } catch {
                                continuation.resume(throwing: error)
                            }
                        }
                    }
                    return try IPCJSON.decodeLine(IPCResponse.self, from: raw)
                }
            }
            var okCount = 0
            for try await resp in group {
                guard case let .status(payload) = resp else {
                    XCTFail("Expected status response under slow-client load, got \(resp)")
                    continue
                }
                XCTAssertEqual(payload.screenLocked, true)
                XCTAssertEqual(payload.sessionOnConsole, true)
                XCTAssertNil(payload.activeLease)
                okCount += 1
            }
            XCTAssertEqual(okCount, 20)
        }
        let fastElapsed = Date().timeIntervalSince(fastStart)
        XCTAssertLessThan(fastElapsed, 2.0, "20 fast status requests took \(fastElapsed)s under 36 slow clients")

        // Close all 36 slow client sockets and verify the server closes all 36 accepted FDs cleanly.
        for fd in slowFDs {
            Darwin.close(fd)
        }
        slowFDs.removeAll()

        let fdsReclaimed = await waitUntil(timeoutSeconds: 2.0, pollIntervalNanoseconds: 20_000_000) {
            Self.countOpenFDsStatic() <= baselineFDs + 2
        }
        XCTAssertTrue(
            fdsReclaimed,
            "Server did not reclaim slow-client FDs cleanly (baseline=\(baselineFDs), current=\(countOpenFDs()))"
        )

        // Post-drain sanity request still succeeds immediately.
        let postRaw = try sendRawLine(statusLine, to: socketPath)
        let postResp = try IPCJSON.decodeLine(IPCResponse.self, from: postRaw)
        XCTAssertTrue(postResp.isOK)

        server.stop()
        XCTAssertFalse(server.isRunning)
    }

    // MARK: - Minimal POSIX AF_UNIX Client Helpers

    private func openConnectedClientSocket(to socketPath: String) throws -> Int32 {
        try Self.openConnectedClientSocketStatic(to: socketPath)
    }

    private func sendRawLine(_ payload: Data, to socketPath: String) throws -> Data {
        try Self.sendRawLineStatic(payload, to: socketPath)
    }

    private func countOpenFDs() -> Int {
        Self.countOpenFDsStatic()
    }

    private static func countOpenFDsStatic() -> Int {
        (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? 0
    }

    private static func openConnectedClientSocketStatic(to socketPath: String) throws -> Int32 {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0)

        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        withUnsafeMutableBytes(of: &addr.sun_path) { dest in
            dest.initializeMemory(as: UInt8.self, repeating: 0)
            for (idx, b) in pathBytes.enumerated() {
                dest[idx] = b
            }
        }

        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.connect(fd, saPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if rc != 0 {
            let err = errno
            Darwin.close(fd)
            XCTFail("connect(\(socketPath)) failed with errno=\(err)")
            throw POSIXError(POSIXErrorCode(rawValue: err) ?? .ECONNREFUSED)
        }
        return fd
    }

    private static func sendRawLineStatic(_ payload: Data, to socketPath: String) throws -> Data {
        let fd = try openConnectedClientSocketStatic(to: socketPath)
        defer { Darwin.close(fd) }

        payload.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var writtenTotal = 0
            while writtenTotal < raw.count {
                let n = Darwin.write(fd, base.advanced(by: writtenTotal), raw.count - writtenTotal)
                if n > 0 {
                    writtenTotal += n
                } else if errno == EINTR {
                    continue
                } else {
                    break
                }
            }
        }

        var response = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = buf.withUnsafeMutableBytes { raw -> ssize_t in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.read(fd, base, raw.count)
            }
            if n > 0 {
                response.append(contentsOf: buf[0..<Int(n)])
                if response.contains(0x0A) {
                    break
                }
            } else if n == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                break
            }
        }
        return response
    }
}
