import Foundation
import CryptoKit
import LocalAuthentication
import Security

/// Keychain + AES-256-GCM 本地加密。待处理截图密文与 Face ID 应用锁开关存于本机钥匙串。
enum SecurityService {
    private static let keychainService = "com.energyledger.local"
    private static let encryptionKeyAccount = "pending_screenshot_key"
    private static let appLockAccount = "app_lock_enabled"

    private static func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
    }

    private static func data(for account: String) -> Data? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return data
    }

    private static func setData(_ data: Data, for account: String) throws {
        var query = baseQuery(account: account)
        query[kSecValueData as String] = data
        let status = SecItemAdd(query as CFDictionary, nil)
        if status == errSecDuplicateItem {
            let update = [kSecValueData as String: data]
            let updateStatus = SecItemUpdate(baseQuery(account: account) as CFDictionary, update as CFDictionary)
            guard updateStatus == errSecSuccess else {
                throw LedgerError.storageFailed("更新钥匙串失败 (\(updateStatus))")
            }
        } else if status != errSecSuccess {
            throw LedgerError.storageFailed("写入钥匙串失败 (\(status))")
        }
    }

    private static func string(for account: String) -> String? {
        guard let data = data(for: account) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func setString(_ value: String, for account: String) {
        try? setData(Data(value.utf8), for: account)
    }

    private static func symmetricKey() throws -> SymmetricKey {
        if let stored = data(for: encryptionKeyAccount) {
            return SymmetricKey(data: stored)
        }
        let key = SymmetricKey(size: .bits256)
        let raw = key.withUnsafeBytes { Data($0) }
        try setData(raw, for: encryptionKeyAccount)
        return key
    }

    static func encrypt(_ plaintext: Data) throws -> Data {
        let sealed = try AES.GCM.seal(plaintext, using: symmetricKey())
        guard let combined = sealed.combined else {
            throw LedgerError.storageFailed("加密截图失败")
        }
        return combined
    }

    static func decrypt(_ ciphertext: Data) throws -> Data {
        let box = try AES.GCM.SealedBox(combined: ciphertext)
        return try AES.GCM.open(box, using: symmetricKey())
    }

    static var isAppLockEnabled: Bool {
        string(for: appLockAccount) == "1"
    }

    static func setAppLockEnabled(_ enabled: Bool) {
        setString(enabled ? "1" : "0", for: appLockAccount)
    }

    static func unlockWithBiometrics() async -> Bool {
        let context = LAContext()
        context.localizedCancelTitle = "取消"
        let reason = "解锁 Energy 记账的本地账单数据"
        return await withCheckedContinuation { continuation in
            context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { success, _ in
                continuation.resume(returning: success)
            }
        }
    }
}
