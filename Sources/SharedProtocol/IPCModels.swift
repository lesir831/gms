// Sources/SharedProtocol/IPCModels.swift
import Foundation

// MARK: - Constants

public enum IPCConstants {
    public static let version = "1.0.1"
    public static let bundleIdentifier = "net.lesir.gms"
    public static let keychainService = "net.lesir.gms"
    public static let launchAgentLabel = "net.lesir.gms"
    public static let launchAgentPlistFileName = "net.lesir.gms.plist"
    public static let socketEnvironmentVariable = "GMS_SOCKET"
    public static let defaultSocketRelativeDirectory = "Library/Application Support/GMS"
    public static let defaultSocketFileName = "daemon.sock"

    /// Magic CGEventSource userData tag ("MRGU") distinguishing daemon/CLI synthetic HID events
    /// from physical local keyboard/mouse hardware events.
    public static let eventSourceUserData: Int64 = 0x4D524755

    /// Lease TTL bounds in seconds (min=5 allows Milestone 3's `--ttl 15` and fast tests).
    public static let minTTLSeconds: Int = 5
    public static let maxTTLSeconds: Int = 1800
    public static let defaultTTLSeconds: Int = 300

    /// Maximum single-line IPC JSON payload size (64 KiB).
    public static let maxMessageBytes: Int = 65_536

    public static func isValidTTL(_ ttlSeconds: Int) -> Bool {
        (minTTLSeconds...maxTTLSeconds).contains(ttlSeconds)
    }

    public static func isValidTaskLabel(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && value.utf8.count <= 256
            && value.rangeOfCharacter(from: .controlCharacters) == nil
            && value.rangeOfCharacter(from: .newlines) == nil
    }

    public static func defaultSocketPath(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String {
        if let overridePath = environment[socketEnvironmentVariable],
           !overridePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return overridePath
        }
        return homeDirectory
            .appendingPathComponent(defaultSocketRelativeDirectory, isDirectory: true)
            .appendingPathComponent(defaultSocketFileName, isDirectory: false)
            .path
    }
}

// MARK: - Error Codes

public enum IPCErrorCode: String, Codable, Sendable, Equatable, CaseIterable {
    case notOnConsole = "ERR_NOT_ON_CONSOLE"
    case revokedByLocalUser = "REVOKED_BY_LOCAL_USER"
    case unlockFailed = "ERR_UNLOCK_FAILED"
    case permissionDenied = "ERR_PERMISSION_DENIED"
    case noActiveLease = "ERR_NO_ACTIVE_LEASE"
    case leaseMismatch = "ERR_LEASE_MISMATCH"
    case invalidRequest = "ERR_INVALID_REQUEST"
    case invalidTTL = "ERR_INVALID_TTL"
    case virtualDisplayFailed = "ERR_VIRTUAL_DISPLAY_FAILED"
    case screenshotFailed = "ERR_SCREENSHOT_FAILED"
    case windowMoveFailed = "ERR_WINDOW_MOVE_FAILED"
    case daemonUnavailable = "ERR_DAEMON_UNAVAILABLE"
    case internalError = "ERR_INTERNAL"
}

// MARK: - Shared DTOs

public struct DisplayBounds: Codable, Sendable, Equatable {
    public let x: Int
    public let y: Int
    public let width: Int
    public let height: Int

    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

public struct ActiveLeaseDTO: Codable, Sendable, Equatable {
    public let leaseId: String
    public let expiresAt: Date
    public let virtualDisplayId: UInt32
    public let bounds: DisplayBounds
    public let watchPid: Int32?
    public let makeVirtualMain: Bool
    public let taskName: String?
    public let agentId: String?
    public let acquiredAt: Date?

    public init(
        leaseId: String,
        expiresAt: Date,
        virtualDisplayId: UInt32,
        bounds: DisplayBounds,
        watchPid: Int32? = nil,
        makeVirtualMain: Bool = false,
        taskName: String? = nil,
        agentId: String? = nil,
        acquiredAt: Date? = nil
    ) {
        self.leaseId = leaseId
        self.expiresAt = expiresAt
        self.virtualDisplayId = virtualDisplayId
        self.bounds = bounds
        self.watchPid = watchPid
        self.makeVirtualMain = makeVirtualMain
        self.taskName = taskName
        self.agentId = agentId
        self.acquiredAt = acquiredAt
    }
}

// MARK: - Requests

public enum IPCCommand: String, Codable, Sendable, Equatable, CaseIterable {
    case status = "status"
    // Internal control requests. Credentials never cross this socket.
    case requestAccessibility = "request-accessibility"
    case requestScreenRecording = "request-screen-recording"
    case prepareStop = "prepare-stop"
    case acquire = "acquire"
    case heartbeat = "heartbeat"
    case moveWindow = "move-window"
    case screenshot = "screenshot"
    case release = "release"
}

public struct IPCRequest: Codable, Sendable, Equatable {
    public let command: IPCCommand
    public let ttlSeconds: Int?
    public let watchPid: Int32?
    public let makeVirtualMain: Bool?
    public let leaseId: String?
    public let force: Bool?
    public let app: String?
    public let taskName: String?
    public let agentId: String?
    public let outPath: String?

    public init(
        command: IPCCommand,
        ttlSeconds: Int? = nil,
        watchPid: Int32? = nil,
        makeVirtualMain: Bool? = nil,
        leaseId: String? = nil,
        force: Bool? = nil,
        app: String? = nil,
        outPath: String? = nil,
        taskName: String? = nil,
        agentId: String? = nil
    ) {
        self.command = command
        self.ttlSeconds = ttlSeconds
        self.watchPid = watchPid
        self.makeVirtualMain = makeVirtualMain
        self.leaseId = leaseId
        self.force = force
        self.app = app
        self.outPath = outPath
        self.taskName = taskName
        self.agentId = agentId
    }

    public static func status() -> IPCRequest {
        IPCRequest(command: .status)
    }

    public static func acquire(
        ttlSeconds: Int? = nil,
        watchPid: Int32? = nil,
        makeVirtualMain: Bool? = nil,
        taskName: String? = nil,
        agentId: String? = nil
    ) -> IPCRequest {
        IPCRequest(
            command: .acquire,
            ttlSeconds: ttlSeconds,
            watchPid: watchPid,
            makeVirtualMain: makeVirtualMain,
            taskName: taskName,
            agentId: agentId
        )
    }

    public static func heartbeat(leaseId: String, ttlSeconds: Int? = nil) -> IPCRequest {
        IPCRequest(command: .heartbeat, ttlSeconds: ttlSeconds, leaseId: leaseId)
    }

    public static func moveWindow(app: String, leaseId: String? = nil) -> IPCRequest {
        IPCRequest(command: .moveWindow, leaseId: leaseId, app: app)
    }

    public static func screenshot(outPath: String, leaseId: String? = nil) -> IPCRequest {
        IPCRequest(command: .screenshot, leaseId: leaseId, outPath: outPath)
    }

    public static func release(leaseId: String? = nil, force: Bool? = nil) -> IPCRequest {
        IPCRequest(command: .release, leaseId: leaseId, force: force)
    }
}

// MARK: - Responses (Flat JSON matching Spec Section 4.2)

public enum WindowCaptureState: String, Codable, Sendable {
    case available, screenLocked, offConsole, permissionRequired, noWindows, unavailable, unknown
}

public struct SetupStatus: Codable, Sendable, Equatable {
    public let accessibilityGranted: Bool
    public let screenRecordingGranted: Bool
    public let credentialStored: Bool

    public init(accessibilityGranted: Bool, screenRecordingGranted: Bool, credentialStored: Bool) {
        self.accessibilityGranted = accessibilityGranted
        self.screenRecordingGranted = screenRecordingGranted
        self.credentialStored = credentialStored
    }

    public var missing: [String] {
        var items: [String] = []
        if !accessibilityGranted { items.append("辅助功能") }
        if !screenRecordingGranted { items.append("屏幕录制") }
        if !credentialStored { items.append("本机登录密码") }
        return items
    }
}

public struct StatusPayload: Sendable, Equatable {
    public let screenLocked: Bool?
    public let sessionOnConsole: Bool?
    public let activeLeases: [ActiveLeaseDTO]
    public let systemAsleep: Bool?
    public let displaysAsleep: Bool?
    public let windowCaptureState: WindowCaptureState
    public let setup: SetupStatus?

    /// Older clients read this field to inspect a single lease.
    public var activeLease: ActiveLeaseDTO? { activeLeases.first }

    public init(screenLocked: Bool?, sessionOnConsole: Bool?, activeLeases: [ActiveLeaseDTO],
                systemAsleep: Bool? = nil, displaysAsleep: Bool? = nil,
                windowCaptureState: WindowCaptureState = .unknown, setup: SetupStatus? = nil) {
        self.screenLocked = screenLocked
        self.sessionOnConsole = sessionOnConsole
        self.activeLeases = activeLeases
        self.systemAsleep = systemAsleep
        self.displaysAsleep = displaysAsleep
        self.windowCaptureState = windowCaptureState
        self.setup = setup
    }

    public init(screenLocked: Bool, sessionOnConsole: Bool, activeLease: ActiveLeaseDTO?) {
        self.init(screenLocked: screenLocked, sessionOnConsole: sessionOnConsole,
                  activeLeases: activeLease.map { [$0] } ?? [])
    }
}

public struct AcquirePayload: Sendable, Equatable {
    public let leaseId: String
    public let expiresAt: Date
    public let virtualDisplayId: UInt32
    public let bounds: DisplayBounds
    public let taskName: String?
    public let agentId: String?

    public init(leaseId: String, expiresAt: Date, virtualDisplayId: UInt32, bounds: DisplayBounds,
                taskName: String? = nil, agentId: String? = nil) {
        self.leaseId = leaseId
        self.expiresAt = expiresAt
        self.virtualDisplayId = virtualDisplayId
        self.bounds = bounds
        self.taskName = taskName
        self.agentId = agentId
    }
}

public struct HeartbeatPayload: Sendable, Equatable {
    public let leaseId: String
    public let expiresAt: Date

    public init(leaseId: String, expiresAt: Date) {
        self.leaseId = leaseId
        self.expiresAt = expiresAt
    }
}

public struct MoveWindowPayload: Sendable, Equatable {
    public let movedWindows: Int
    public let displayId: UInt32

    public init(movedWindows: Int, displayId: UInt32) {
        self.movedWindows = movedWindows
        self.displayId = displayId
    }
}

public struct ScreenshotPayload: Sendable, Equatable {
    public let path: String
    public let width: Int
    public let height: Int

    public init(path: String, width: Int, height: Int) {
        self.path = path
        self.width = width
        self.height = height
    }
}

public struct ReleasePayload: Sendable, Equatable {
    public let released: Bool
    public let screenLocked: Bool

    public let remainingLeases: Int?

    public init(released: Bool, screenLocked: Bool, remainingLeases: Int? = nil) {
        self.remainingLeases = remainingLeases
        self.released = released
        self.screenLocked = screenLocked
    }
}

public struct ErrorPayload: Sendable, Equatable {
    public let errorCode: IPCErrorCode
    public let message: String

    public init(errorCode: IPCErrorCode, message: String) {
        self.errorCode = errorCode
        self.message = message
    }
}

public enum IPCResponse: Sendable, Equatable {
    case status(StatusPayload)
    case acquire(AcquirePayload)
    case heartbeat(HeartbeatPayload)
    case moveWindow(MoveWindowPayload)
    case screenshot(ScreenshotPayload)
    case release(ReleasePayload)
    case error(ErrorPayload)

    public var isOK: Bool {
        if case .error = self {
            return false
        }
        return true
    }

    public var errorCode: IPCErrorCode? {
        if case let .error(payload) = self {
            return payload.errorCode
        }
        return nil
    }

    public var errorMessage: String? {
        if case let .error(payload) = self {
            return payload.message
        }
        return nil
    }

    public static func status(
        screenLocked: Bool,
        sessionOnConsole: Bool,
        activeLease: ActiveLeaseDTO?
    ) -> IPCResponse {
        .status(StatusPayload(
            screenLocked: screenLocked,
            sessionOnConsole: sessionOnConsole,
            activeLease: activeLease
        ))
    }

    public static func status(
        screenLocked: Bool?, sessionOnConsole: Bool?, activeLeases: [ActiveLeaseDTO],
        systemAsleep: Bool? = nil, displaysAsleep: Bool? = nil,
        windowCaptureState: WindowCaptureState = .unknown, setup: SetupStatus? = nil
    ) -> IPCResponse {
        .status(StatusPayload(screenLocked: screenLocked, sessionOnConsole: sessionOnConsole,
                              activeLeases: activeLeases, systemAsleep: systemAsleep,
                              displaysAsleep: displaysAsleep, windowCaptureState: windowCaptureState, setup: setup))
    }

    public static func acquire(
        leaseId: String,
        expiresAt: Date,
        virtualDisplayId: UInt32,
        bounds: DisplayBounds,
        taskName: String? = nil,
        agentId: String? = nil
    ) -> IPCResponse {
        .acquire(AcquirePayload(
            leaseId: leaseId,
            expiresAt: expiresAt,
            virtualDisplayId: virtualDisplayId,
            bounds: bounds,
            taskName: taskName,
            agentId: agentId
        ))
    }

    public static func heartbeat(leaseId: String, expiresAt: Date) -> IPCResponse {
        .heartbeat(HeartbeatPayload(leaseId: leaseId, expiresAt: expiresAt))
    }

    public static func moveWindow(movedWindows: Int, displayId: UInt32) -> IPCResponse {
        .moveWindow(MoveWindowPayload(movedWindows: movedWindows, displayId: displayId))
    }

    public static func screenshot(path: String, width: Int, height: Int) -> IPCResponse {
        .screenshot(ScreenshotPayload(path: path, width: width, height: height))
    }

    public static func release(released: Bool, screenLocked: Bool, remainingLeases: Int? = nil) -> IPCResponse {
        .release(ReleasePayload(released: released, screenLocked: screenLocked, remainingLeases: remainingLeases))
    }

    public static func error(_ errorCode: IPCErrorCode, message: String) -> IPCResponse {
        .error(ErrorPayload(errorCode: errorCode, message: message))
    }
}

extension IPCResponse: Codable {
    private enum CodingKeys: String, CodingKey {
        case ok
        case screenLocked
        case sessionOnConsole
        case activeLease, activeLeases
        case systemAsleep, displaysAsleep, windowCaptureState, setup
        case taskName, agentId, remainingLeases
        case leaseId
        case expiresAt
        case virtualDisplayId
        case bounds
        case movedWindows
        case displayId
        case path
        case width
        case height
        case released
        case errorCode
        case message
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)

        switch self {
        case let .status(payload):
            try container.encode(true, forKey: .ok)
            try container.encode(payload.screenLocked, forKey: .screenLocked)
            try container.encode(payload.sessionOnConsole, forKey: .sessionOnConsole)
            try container.encode(payload.activeLeases, forKey: .activeLeases)
            try container.encode(payload.systemAsleep, forKey: .systemAsleep)
            try container.encode(payload.displaysAsleep, forKey: .displaysAsleep)
            try container.encode(payload.windowCaptureState, forKey: .windowCaptureState)
            try container.encodeIfPresent(payload.setup, forKey: .setup)
            // Explicitly emit `"activeLease": null` when nil (Spec Section 4.2).
            try container.encode(payload.activeLease, forKey: .activeLease)

        case let .acquire(payload):
            try container.encode(true, forKey: .ok)
            try container.encode(payload.leaseId, forKey: .leaseId)
            try container.encode(payload.expiresAt, forKey: .expiresAt)
            try container.encode(payload.virtualDisplayId, forKey: .virtualDisplayId)
            try container.encode(payload.bounds, forKey: .bounds)
            try container.encodeIfPresent(payload.taskName, forKey: .taskName)
            try container.encodeIfPresent(payload.agentId, forKey: .agentId)

        case let .heartbeat(payload):
            try container.encode(true, forKey: .ok)
            try container.encode(payload.leaseId, forKey: .leaseId)
            try container.encode(payload.expiresAt, forKey: .expiresAt)

        case let .moveWindow(payload):
            try container.encode(true, forKey: .ok)
            try container.encode(payload.movedWindows, forKey: .movedWindows)
            try container.encode(payload.displayId, forKey: .displayId)

        case let .screenshot(payload):
            try container.encode(true, forKey: .ok)
            try container.encode(payload.path, forKey: .path)
            try container.encode(payload.width, forKey: .width)
            try container.encode(payload.height, forKey: .height)

        case let .release(payload):
            try container.encode(true, forKey: .ok)
            try container.encode(payload.released, forKey: .released)
            try container.encodeIfPresent(payload.remainingLeases, forKey: .remainingLeases)
            try container.encode(payload.screenLocked, forKey: .screenLocked)

        case let .error(payload):
            try container.encode(false, forKey: .ok)
            try container.encode(payload.errorCode, forKey: .errorCode)
            try container.encode(payload.message, forKey: .message)
        }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let ok = try container.decode(Bool.self, forKey: .ok)

        if !ok {
            let errorCode = try container.decode(IPCErrorCode.self, forKey: .errorCode)
            let message = try container.decode(String.self, forKey: .message)
            self = .error(ErrorPayload(errorCode: errorCode, message: message))
            return
        }

        if container.contains(.sessionOnConsole) {
            let leases: [ActiveLeaseDTO]
            if let list = try container.decodeIfPresent([ActiveLeaseDTO].self, forKey: .activeLeases) {
                leases = list
            } else {
                let legacy = try container.decodeIfPresent(ActiveLeaseDTO.self, forKey: .activeLease)
                leases = legacy.map { [$0] } ?? []
            }
            self = .status(StatusPayload(
                screenLocked: try container.decodeIfPresent(Bool.self, forKey: .screenLocked),
                sessionOnConsole: try container.decodeIfPresent(Bool.self, forKey: .sessionOnConsole),
                activeLeases: leases,
                systemAsleep: try container.decodeIfPresent(Bool.self, forKey: .systemAsleep),
                displaysAsleep: try container.decodeIfPresent(Bool.self, forKey: .displaysAsleep),
                windowCaptureState: try container.decodeIfPresent(WindowCaptureState.self, forKey: .windowCaptureState) ?? .unknown,
                setup: try container.decodeIfPresent(SetupStatus.self, forKey: .setup)
            ))
            return
        }

        if container.contains(.virtualDisplayId) {
            let leaseId = try container.decode(String.self, forKey: .leaseId)
            let expiresAt = try container.decode(Date.self, forKey: .expiresAt)
            let virtualDisplayId = try container.decode(UInt32.self, forKey: .virtualDisplayId)
            let bounds = try container.decode(DisplayBounds.self, forKey: .bounds)
            self = .acquire(AcquirePayload(
                leaseId: leaseId,
                expiresAt: expiresAt,
                virtualDisplayId: virtualDisplayId,
                bounds: bounds,
                taskName: try container.decodeIfPresent(String.self, forKey: .taskName),
                agentId: try container.decodeIfPresent(String.self, forKey: .agentId)
            ))
            return
        }

        if container.contains(.leaseId) && container.contains(.expiresAt) {
            let leaseId = try container.decode(String.self, forKey: .leaseId)
            let expiresAt = try container.decode(Date.self, forKey: .expiresAt)
            self = .heartbeat(HeartbeatPayload(leaseId: leaseId, expiresAt: expiresAt))
            return
        }

        if container.contains(.movedWindows) {
            let movedWindows = try container.decode(Int.self, forKey: .movedWindows)
            let displayId = try container.decode(UInt32.self, forKey: .displayId)
            self = .moveWindow(MoveWindowPayload(movedWindows: movedWindows, displayId: displayId))
            return
        }

        if container.contains(.path) {
            let path = try container.decode(String.self, forKey: .path)
            let width = try container.decode(Int.self, forKey: .width)
            let height = try container.decode(Int.self, forKey: .height)
            self = .screenshot(ScreenshotPayload(path: path, width: width, height: height))
            return
        }

        if container.contains(.released) {
            let released = try container.decode(Bool.self, forKey: .released)
            let screenLocked = try container.decode(Bool.self, forKey: .screenLocked)
            self = .release(ReleasePayload(
                released: released, screenLocked: screenLocked,
                remainingLeases: try container.decodeIfPresent(Int.self, forKey: .remainingLeases)
            ))
            return
        }

        throw DecodingError.dataCorrupted(
            DecodingError.Context(
                codingPath: decoder.codingPath,
                debugDescription: "Unrecognized IPCResponse JSON shape"
            )
        )
    }
}

// MARK: - JSON Coding & Line Framing

public enum IPCJSON {
    private static let iso8601StandardStyle = Date.ISO8601FormatStyle(
        includingFractionalSeconds: false,
        timeZone: .gmt
    )
    private static let iso8601FractionalStyle = Date.ISO8601FormatStyle(
        includingFractionalSeconds: true,
        timeZone: .gmt
    )

    public static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, nestedEncoder in
            var container = nestedEncoder.singleValueContainer()
            try container.encode(iso8601StandardStyle.format(date))
        }
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    public static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { nestedDecoder in
            let container = try nestedDecoder.singleValueContainer()
            let string = try container.decode(String.self)

            if string.utf8.contains(0x2E) { // '.' -> fractional seconds fast path
                if let date = try? iso8601FractionalStyle.parse(string) {
                    return date
                }
                if let date = try? iso8601StandardStyle.parse(string) {
                    return date
                }
            } else {
                if let date = try? iso8601StandardStyle.parse(string) {
                    return date
                }
                if let date = try? iso8601FractionalStyle.parse(string) {
                    return date
                }
            }

            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid ISO8601 date string: \(string)"
            )
        }
        return decoder
    }

    @inline(__always)
    private static func isASCIIWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D || byte == 0x0B || byte == 0x0C
    }

    /// Encodes a value into a single-line UTF-8 JSON payload terminated with `\n`.
    public static func encodeLine<T: Encodable>(_ value: T) throws -> Data {
        var data = try encoder.encode(value)
        data.append(0x0A)
        return data
    }

    /// Encodes a value into a single-line UTF-8 JSON string without a trailing newline.
    public static func encodeString<T: Encodable>(_ value: T) throws -> String {
        let data = try encoder.encode(value)
        return String(decoding: data, as: UTF8.self)
    }

    /// Decodes a single-line UTF-8 JSON frame (trimming ASCII whitespace/newlines zero-copy on `Data`).
    public static func decodeLine<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        guard let startIndex = data.firstIndex(where: { !isASCIIWhitespace($0) }),
              let endIndex = data.lastIndex(where: { !isASCIIWhitespace($0) }) else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: [], debugDescription: "IPC frame is empty")
            )
        }
        let trimmedSlice = data[startIndex...endIndex]
        return try decoder.decode(type, from: trimmedSlice)
    }

    /// Decodes a single-line UTF-8 JSON string (ignoring leading/trailing whitespace and newlines).
    public static func decodeLine<T: Decodable>(_ type: T.Type, from string: String) throws -> T {
        try decodeLine(type, from: Data(string.utf8))
    }
}
