import CryptoKit
import Foundation
import Sodium

public enum VaultCryptoError: Error, Equatable, Sendable {
    case keyDerivationFailed
    case invalidSalt
    case unwrapFailed
    case invalidHeader
    case unsupportedVersion(UInt8)
    case truncated
    case authenticationFailed(chunk: Int)
    case chunkOutOfRange
    case invalidEnvelope
}

/// Argon2id parameters. Recorded in every vault header so they can be raised later.
public struct KDFParams: Codable, Equatable, Hashable, Sendable {
    public var algorithm: String
    public var opsLimit: Int
    public var memLimit: Int
    /// A per-vault salt. `nil` means "use the device salt". Shared vaults carry their own.
    public var salt: Data?

    public init(algorithm: String = "argon2id13", opsLimit: Int, memLimit: Int, salt: Data? = nil) {
        self.algorithm = algorithm
        self.opsLimit = opsLimit
        self.memLimit = memLimit
        self.salt = salt
    }

    /// About 0.5 s on an iPhone 12: 64 MiB, 3 passes.
    public static let standard = KDFParams(opsLimit: 3, memLimit: 64 * 1024 * 1024)

    /// Minimum libsodium allows. Only for tests and UI-test launches.
    public static let fastForTesting = KDFParams(opsLimit: 1, memLimit: 8 * 1024)

    public func withoutSalt() -> KDFParams {
        var copy = self
        copy.salt = nil
        return copy
    }

    public func encoded() -> Data {
        (try? JSONEncoder.sorted.encode(self)) ?? Data()
    }

    public static func decode(_ data: Data) -> KDFParams? {
        try? JSONDecoder().decode(KDFParams.self, from: data)
    }
}

public enum PatternKDF {
    public static let saltLength = 16
    public static let keyLength = 32

    /// Derives the 32-byte pattern (or passphrase) key with Argon2id.
    public static func deriveKey(secret: String, salt: Data, params: KDFParams) throws -> SymmetricKey {
        guard salt.count == saltLength else { throw VaultCryptoError.invalidSalt }
        let sodium = Sodium()
        guard let bytes = sodium.pwHash.hash(
            outputLength: keyLength,
            passwd: Array(secret.utf8),
            salt: Array(salt),
            opsLimit: params.opsLimit,
            memLimit: params.memLimit,
            alg: .Argon2ID13
        ) else {
            throw VaultCryptoError.keyDerivationFailed
        }
        return SymmetricKey(data: bytes)
    }

    public static func randomSalt() -> Data { SecureRandom.bytes(saltLength) }
}

public enum SecureRandom {
    public static func bytes(_ count: Int) -> Data {
        guard count > 0 else { return Data() }
        var data = Data(count: count)
        let status = data.withUnsafeMutableBytes { buffer -> OSStatus in
            guard let base = buffer.baseAddress else { return errSecAllocate }
            return SecRandomCopyBytes(kSecRandomDefault, count, base)
        }
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed")
        return data
    }

    /// A random identifier for folder and file names: 32 lowercase hex characters.
    public static func identifier() -> String {
        bytes(16).map { String(format: "%02x", $0) }.joined()
    }
}

extension JSONEncoder {
    static var sorted: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .millisecondsSince1970
        return encoder
    }
}
