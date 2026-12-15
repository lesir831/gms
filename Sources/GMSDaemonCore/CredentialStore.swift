// Sources/GMSDaemonCore/CredentialStore.swift
import Darwin
import Foundation
import OpenDirectory
import Security
import SharedProtocol

public final class CredentialStore: CredentialStoring, @unchecked Sendable {
    private enum KeychainOperation {
        case save
        case load
        case delete
    }

    public let service: String
    public let account: String

    private let lock = NSLock()
    private static let keychainItemLabel = "GMS 本机解锁密码"

    public init(
        service: String = IPCConstants.keychainService,
        account: String = NSUserName()
    ) {
        self.service = service
        self.account = account
    }

    // MARK: - Local Offline Password Verification (OpenDirectory)

    public func verifyLocalPassword(_ password: String) throws -> Bool {
        guard !password.isEmpty else {
            return false
        }

        return try autoreleasepool {
            do {
                let session = ODSession.default()
                let node = try ODNode(session: session, type: ODNodeType(kODNodeTypeLocalNodes))
                let record: ODRecord
                do {
                    record = try node.record(
                        withRecordType: kODRecordTypeUsers,
                        name: account,
                        attributes: nil
                    )
                } catch let lookupError as NSError {
                    // Obj-C -[ODNode recordWithRecordType:name:attributes:error:] returns nil with nil error
                    // when the user record does not exist, which Swift bridges as Foundation._GenericObjCError.
                    if lookupError.domain == "Foundation._GenericObjCError" {
                        return false
                    }
                    throw lookupError
                }

                try record.verifyPassword(password)
                return true
            } catch let nsError as NSError {
                if nsError.domain == ODFrameworkErrorDomain,
                   Self.isCredentialMismatchErrorCode(nsError.code) {
                    return false
                }
                throw DaemonError.internalError("验证本机密码时发生系统异常，请稍后重试或重启电脑。")
            }
        }
    }

    // MARK: - Keychain Persistence (Data Protection Keychain with Login Keychain Fallback)

    public func saveVerifiedPassword(_ password: String) throws {
        let isValid = try verifyLocalPassword(password)
        guard isValid else {
            throw DaemonError.permissionDenied(
                "开机密码不正确，请确认输入的是这台 Mac 的登录密码（注意大小写和输入法，不是 Apple ID 密码）。"
            )
        }

        var passwordBytes = Array(password.utf8)
        defer {
            Self.zeroizeBytes(&passwordBytes)
        }

        lock.lock()
        defer { lock.unlock() }

        let dpkStatus = upsertKeychainItem(passwordBytes: passwordBytes, useDataProtection: true)
        if dpkStatus == errSecSuccess {
            return
        }

        if dpkStatus == errSecMissingEntitlement {
            let legacyStatus = upsertKeychainItem(passwordBytes: passwordBytes, useDataProtection: false)
            if legacyStatus == errSecSuccess {
                return
            }
            throw Self.mapKeychainError(status: legacyStatus, operation: .save)
        }

        throw Self.mapKeychainError(status: dpkStatus, operation: .save)
    }

    public func loadPassword() throws -> String {
        lock.lock()
        defer { lock.unlock() }

        let dpkResult = readKeychainPassword(useDataProtection: true)
        if dpkResult.status == errSecSuccess {
            if let password = dpkResult.password {
                return password
            }
            throw DaemonError.internalError(
                "钥匙串中保存的解锁密码数据已损坏，请运行 gms-cli password 重新配置。"
            )
        }

        if dpkResult.status == errSecMissingEntitlement || dpkResult.status == errSecItemNotFound {
            let legacyResult = readKeychainPassword(useDataProtection: false)
            if legacyResult.status == errSecSuccess {
                if let password = legacyResult.password {
                    return password
                }
                throw DaemonError.internalError(
                    "钥匙串中保存的解锁密码数据已损坏，请运行 gms-cli password 重新配置。"
                )
            }

            if legacyResult.status == errSecItemNotFound {
                throw DaemonError.permissionDenied(
                    "尚未保存本机解锁密码，请运行 gms-cli password 进行配置。"
                )
            }

            throw Self.mapKeychainError(status: legacyResult.status, operation: .load)
        }

        throw Self.mapKeychainError(status: dpkResult.status, operation: .load)
    }

    public func hasStoredPassword() -> Bool {
        lock.lock()
        defer { lock.unlock() }

        let dpkStatus = checkKeychainItemExists(useDataProtection: true)
        if dpkStatus == errSecSuccess {
            return true
        }

        if dpkStatus == errSecMissingEntitlement || dpkStatus == errSecItemNotFound {
            return checkKeychainItemExists(useDataProtection: false) == errSecSuccess
        }

        return false
    }

    public func deletePassword() throws {
        lock.lock()
        defer { lock.unlock() }

        let dpkStatus = deleteKeychainItem(useDataProtection: true)
        let dpkAcceptable = dpkStatus == errSecSuccess
            || dpkStatus == errSecItemNotFound
            || dpkStatus == errSecMissingEntitlement

        let legacyStatus = deleteKeychainItem(useDataProtection: false)
        let legacyAcceptable = legacyStatus == errSecSuccess || legacyStatus == errSecItemNotFound

        if !legacyAcceptable {
            throw Self.mapKeychainError(status: legacyStatus, operation: .delete)
        }

        if !dpkAcceptable {
            throw Self.mapKeychainError(status: dpkStatus, operation: .delete)
        }
    }

    // MARK: - Private Keychain Operations

    private func baseQuery(useDataProtection: Bool) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        if useDataProtection {
            query[kSecUseDataProtectionKeychain as String] = true
        }
        return query
    }

    private func upsertKeychainItem(passwordBytes: [UInt8], useDataProtection: Bool) -> OSStatus {
        autoreleasepool {
            let mutableData = NSMutableData(length: passwordBytes.count) ?? NSMutableData()
            if !passwordBytes.isEmpty {
                passwordBytes.withUnsafeBytes { rawBuffer in
                    if let sourceBase = rawBuffer.baseAddress {
                        memcpy(mutableData.mutableBytes, sourceBase, rawBuffer.count)
                    }
                }
            }
            defer {
                if mutableData.length > 0 {
                    _ = memset_s(mutableData.mutableBytes, mutableData.length, 0, mutableData.length)
                }
            }

            var addQuery = baseQuery(useDataProtection: useDataProtection)
            addQuery[kSecValueData as String] = mutableData
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            addQuery[kSecAttrLabel as String] = Self.keychainItemLabel

            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            if addStatus != errSecDuplicateItem {
                return addStatus
            }

            let matchQuery = baseQuery(useDataProtection: useDataProtection)
            let attributesToUpdate: [String: Any] = [
                kSecValueData as String: mutableData,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                kSecAttrLabel as String: Self.keychainItemLabel
            ]
            return SecItemUpdate(matchQuery as CFDictionary, attributesToUpdate as CFDictionary)
        }
    }

    private func readKeychainPassword(useDataProtection: Bool) -> (status: OSStatus, password: String?) {
        autoreleasepool {
            var query = baseQuery(useDataProtection: useDataProtection)
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne

            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            guard status == errSecSuccess else {
                return (status, nil)
            }
            guard let nsData = result as? NSData, nsData.length > 0 else {
                return (status, nil)
            }

            // Copy directly into a uniquely-owned [UInt8] buffer and wipe in-place via memset_s
            // (avoids Swift Data CoW zeroing a copy while leaving the original bytes intact).
            var bytes = [UInt8](repeating: 0, count: nsData.length)
            defer {
                Self.zeroizeBytes(&bytes)
            }
            nsData.getBytes(&bytes, length: nsData.length)

            guard let password = String(bytes: bytes, encoding: .utf8), !password.isEmpty else {
                return (status, nil)
            }
            return (status, password)
        }
    }

    private func checkKeychainItemExists(useDataProtection: Bool) -> OSStatus {
        autoreleasepool {
            var query = baseQuery(useDataProtection: useDataProtection)
            // Querying attributes without kSecReturnData avoids interactive Login Keychain prompts.
            query[kSecReturnAttributes as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne

            var result: CFTypeRef?
            return SecItemCopyMatching(query as CFDictionary, &result)
        }
    }

    private func deleteKeychainItem(useDataProtection: Bool) -> OSStatus {
        autoreleasepool {
            let query = baseQuery(useDataProtection: useDataProtection)
            return SecItemDelete(query as CFDictionary)
        }
    }

    // MARK: - Memory Hygiene & Error Helpers

    private static func zeroizeBytes(_ bytes: inout [UInt8]) {
        guard !bytes.isEmpty else {
            return
        }
        bytes.withUnsafeMutableBytes { rawBuffer in
            if let baseAddress = rawBuffer.baseAddress {
                _ = memset_s(baseAddress, rawBuffer.count, 0, rawBuffer.count)
            }
        }
    }

    private static func isCredentialMismatchErrorCode(_ code: Int) -> Bool {
        // OpenDirectory credential errors occupy 5000...5599 (e.g., kODErrorCredentialsInvalid = 5000,
        // kODErrorCredentialsNotAuthorized = 5101, kODErrorCredentialsOperationFailed = 5103,
        // kODErrorCredentialsAccountNotFound = 5300, kODErrorCredentialsAccountLocked = 5305).
        (5000..<5600).contains(code)
    }

    private static func mapKeychainError(status: OSStatus, operation: KeychainOperation) -> DaemonError {
        switch operation {
        case .save:
            switch status {
            case errSecUserCanceled:
                return DaemonError.permissionDenied(
                    "您取消了系统钥匙串授权，密码尚未保存。请重新运行 gms-cli password 并在系统提示中确认。"
                )
            case errSecAuthFailed, errSecInteractionNotAllowed:
                return DaemonError.permissionDenied(
                    "无法写入系统钥匙串，请先在「钥匙串访问」中解锁「登录」钥匙串后重试。"
                )
            default:
                return DaemonError.internalError(
                    "保存密码到系统钥匙串失败（代码：\(status)），请重启应用后重试。"
                )
            }

        case .load:
            switch status {
            case errSecUserCanceled:
                return DaemonError.permissionDenied(
                    "系统钥匙串授权被取消，无法读取本机解锁密码。请在系统弹窗中点击「允许」或「始终允许」后重试。"
                )
            case errSecAuthFailed, errSecInteractionNotAllowed:
                return DaemonError.permissionDenied(
                    "无法读取系统钥匙串中的解锁密码（钥匙串可能已锁定），请先在「钥匙串访问」中解锁「登录」钥匙串后重试。"
                )
            default:
                return DaemonError.internalError(
                    "读取系统钥匙串中的解锁密码失败（代码：\(status)），请重启应用后重试。"
                )
            }

        case .delete:
            switch status {
            case errSecUserCanceled:
                return DaemonError.permissionDenied(
                    "您取消了系统钥匙串授权，原有密码未被删除。"
                )
            case errSecAuthFailed, errSecInteractionNotAllowed:
                return DaemonError.permissionDenied(
                    "无法删除系统钥匙串中的旧密码，请先在「钥匙串访问」中解锁「登录」钥匙串后重试。"
                )
            default:
                return DaemonError.internalError(
                    "删除系统钥匙串中的密码失败（代码：\(status)），请重启应用后重试。"
                )
            }
        }
    }
}
