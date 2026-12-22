import CryptoKit
import Foundation
import LocalAuthentication
import Security

/// Keeps the main vault's key in the keychain behind Touch ID.
///
/// Every call sets `kSecUseDataProtectionKeychain`: without it macOS uses the older file-based
/// keychain, which ignores the Touch ID rule. That keychain needs entitlements approved by the
/// embedded provisioning profile, so an unsigned build fails with errSecMissingEntitlement.
/// `.biometryCurrentSet` means adding or removing a fingerprint makes the key unreadable.
enum TouchID {
    struct KeychainError: LocalizedError {
        let status: OSStatus
        var errorDescription: String? {
            let text = SecCopyErrorMessageString(status, nil) as String? ?? "Keychain error"
            return "\(text) (\(status))"
        }
    }

    private static let service = "com.milansharma.noxium.mac.touchid"

    private static var base: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecUseDataProtectionKeychain: true]
    }

    /// Whether this build may use that keychain at all. Test builds made without an Apple profile can't.
    static let isAllowedByBuild: Bool = {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        return SecTaskCopyValueForEntitlement(task, "keychain-access-groups" as CFString, nil) != nil
    }()

    static var isAvailable: Bool {
        isAllowedByBuild && LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
    }

    /// Looks for a saved key without showing a prompt.
    static var hasKey: Bool {
        guard isAllowedByBuild else { return false }
        let context = LAContext()
        context.interactionNotAllowed = true
        let query = base.merging([kSecUseAuthenticationContext: context, kSecReturnAttributes: true]) { $1 }
        let status = SecItemCopyMatching(query as CFDictionary, nil)
        return status == errSecSuccess || status == errSecInteractionNotAllowed
    }

    static func save(_ key: SymmetricKey, vaultId: String) throws {
        try remove()
        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .biometryCurrentSet, &error) else {
            if let error { throw error.takeRetainedValue() as Error }
            throw KeychainError(status: errSecParam)
        }
        let item = base.merging([
            kSecAttrAccount: vaultId,
            kSecAttrAccessControl: access,
            kSecAttrSynchronizable: false,
            kSecValueData: key.withUnsafeBytes { Data($0) },
        ]) { $1 }
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    /// Shows the Touch ID prompt and returns the saved key.
    static func load() async throws -> (vaultId: String, key: SymmetricKey) {
        let context = LAContext()
        context.localizedFallbackTitle = "" // The pattern is the fallback, not the Mac's password.
        _ = try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: "open your main vault")
        return try await Task.detached {
            let query = base.merging([
                kSecUseAuthenticationContext: context,
                kSecReturnData: true,
                kSecReturnAttributes: true,
                kSecMatchLimit: kSecMatchLimitOne,
            ]) { $1 }
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            guard status == errSecSuccess else { throw KeychainError(status: status) }
            guard let item = result as? [CFString: Any], let data = item[kSecValueData] as? Data, let vaultId = item[kSecAttrAccount] as? String else {
                throw KeychainError(status: errSecDecode)
            }
            return (vaultId, SymmetricKey(data: data))
        }.value
    }

    static func remove() throws {
        guard isAllowedByBuild else { return }
        let status = SecItemDelete(base as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }
}
