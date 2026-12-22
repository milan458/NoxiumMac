import CryptoKit
import Foundation

/// A 32-byte key sealed with AES-GCM under another key.
public struct WrappedKey: Codable, Equatable, Hashable, Sendable {
    /// 12-byte AES-GCM nonce.
    public var nonce: Data
    /// Ciphertext followed by the 16-byte tag.
    public var ciphertext: Data

    public init(nonce: Data, ciphertext: Data) {
        self.nonce = nonce
        self.ciphertext = ciphertext
    }

    /// nonce ‖ ciphertext ‖ tag, for storing in a single blob.
    public var combined: Data { nonce + ciphertext }

    public init?(combined: Data) {
        guard combined.count > 12 + 16 else { return nil }
        nonce = combined.prefix(12)
        ciphertext = combined.dropFirst(12)
    }
}

public enum KeyWrap {
    /// Purpose strings bound into the AAD so a wrapped key can't be swapped between roles.
    public enum Purpose: String, Sendable {
        case vaultKey = "darkroom.vault-key.v1"
        case fileKey = "darkroom.file-key.v1"
        case rollKey = "darkroom.roll-key.v1"
        case importKey = "darkroom.import-key.v1"
    }

    public static func newKey() -> SymmetricKey { SymmetricKey(size: .bits256) }

    public static func wrap(_ key: SymmetricKey, with wrappingKey: SymmetricKey, purpose: Purpose) throws -> WrappedKey {
        let raw = key.withUnsafeBytes { Data($0) }
        let box = try AES.GCM.seal(raw, using: wrappingKey, authenticating: Data(purpose.rawValue.utf8))
        return WrappedKey(nonce: Data(box.nonce), ciphertext: box.ciphertext + box.tag)
    }

    public static func unwrap(_ wrapped: WrappedKey, with wrappingKey: SymmetricKey, purpose: Purpose) throws -> SymmetricKey {
        do {
            let raw = try open(wrapped.ciphertext, nonce: wrapped.nonce, key: wrappingKey, aad: Data(purpose.rawValue.utf8))
            guard raw.count == 32 else { throw VaultCryptoError.unwrapFailed }
            return SymmetricKey(data: raw)
        } catch {
            throw VaultCryptoError.unwrapFailed
        }
    }

    static func open(_ ciphertextAndTag: Data, nonce: Data, key: SymmetricKey, aad: Data) throws -> Data {
        guard ciphertextAndTag.count >= 16 else { throw VaultCryptoError.unwrapFailed }
        let box = try AES.GCM.SealedBox(
            nonce: AES.GCM.Nonce(data: nonce),
            ciphertext: ciphertextAndTag.dropLast(16),
            tag: ciphertextAndTag.suffix(16)
        )
        return try AES.GCM.open(box, using: key, authenticating: aad)
    }
}

/// Small encrypted blobs (metadata JSON). Format: nonce ‖ ciphertext ‖ tag.
public enum MetaBox {
    public static func seal(_ plaintext: Data, key: SymmetricKey, context: String) throws -> Data {
        let box = try AES.GCM.seal(plaintext, using: key, authenticating: Data(context.utf8))
        guard let combined = box.combined else { throw VaultCryptoError.unwrapFailed }
        return combined
    }

    public static func open(_ combined: Data, key: SymmetricKey, context: String) throws -> Data {
        do {
            let box = try AES.GCM.SealedBox(combined: combined)
            return try AES.GCM.open(box, using: key, authenticating: Data(context.utf8))
        } catch {
            throw VaultCryptoError.unwrapFailed
        }
    }

    public static func seal<T: Encodable>(json value: T, key: SymmetricKey, context: String) throws -> Data {
        try seal(JSONEncoder.sorted.encode(value), key: key, context: context)
    }

    public static func open<T: Decodable>(_ type: T.Type, from combined: Data, key: SymmetricKey, context: String) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return try decoder.decode(T.self, from: open(combined, key: key, context: context))
    }
}

public extension SymmetricKey {
    var rawData: Data { withUnsafeBytes { Data($0) } }

    /// A subkey for a separate purpose (for example a thumbnail key from a file key).
    func derived(info: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: self, info: Data(info.utf8), outputByteCount: 32)
    }
}
