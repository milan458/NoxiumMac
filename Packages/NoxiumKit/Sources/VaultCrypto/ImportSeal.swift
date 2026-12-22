import CryptoKit
import Foundation

/// Public-key handoff for the share extension.
///
/// The extension only ever sees the app's import *public* key. For each shared file it
/// creates a random file key, encrypts the file with it (DRK1), and seals the file key to the
/// public key (X25519 + HKDF-SHA256 + AES-GCM). The app opens the envelope with the private
/// key on the next unlock and rewraps the file key under a vault key. The extension never
/// holds a vault key.
public struct ImportEnvelope: Codable, Equatable, Sendable {
    public var ephemeralPublicKey: Data
    public var sealedFileKey: Data
    /// Encrypted JSON of `ImportManifest` under the file key.
    public var sealedManifest: Data

    public init(ephemeralPublicKey: Data, sealedFileKey: Data, sealedManifest: Data) {
        self.ephemeralPublicKey = ephemeralPublicKey
        self.sealedFileKey = sealedFileKey
        self.sealedManifest = sealedManifest
    }
}

/// What the extension knows about a shared file. Encrypted inside the envelope.
public struct ImportManifest: Codable, Equatable, Sendable {
    public var originalFilename: String
    public var uti: String
    public var byteSize: Int
    public var sharedAt: Date

    public init(originalFilename: String, uti: String, byteSize: Int, sharedAt: Date) {
        self.originalFilename = originalFilename
        self.uti = uti
        self.byteSize = byteSize
        self.sharedAt = sharedAt
    }
}

public enum ImportSeal {
    private static let info = Data("darkroom.import.v1".utf8)
    private static let manifestContext = "darkroom.import-manifest.v1"

    public static func makeKeyPair() -> Curve25519.KeyAgreement.PrivateKey { .init() }

    /// Seals `fileKey` and the manifest to `recipient`. Run in the share extension.
    public static func seal(fileKey: SymmetricKey, manifest: ImportManifest, to recipient: Curve25519.KeyAgreement.PublicKey) throws -> ImportEnvelope {
        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        let wrappingKey = try wrappingKey(own: ephemeral, peer: recipient, ephemeralPublic: ephemeral.publicKey.rawRepresentation, recipientPublic: recipient.rawRepresentation)
        let sealedKey = try KeyWrap.wrap(fileKey, with: wrappingKey, purpose: .importKey)
        let sealedManifest = try MetaBox.seal(json: manifest, key: fileKey, context: manifestContext)
        return ImportEnvelope(ephemeralPublicKey: ephemeral.publicKey.rawRepresentation, sealedFileKey: sealedKey.combined, sealedManifest: sealedManifest)
    }

    /// Opens an envelope with the app's private key.
    public static func open(_ envelope: ImportEnvelope, with privateKey: Curve25519.KeyAgreement.PrivateKey) throws -> (fileKey: SymmetricKey, manifest: ImportManifest) {
        do {
            let peer = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: envelope.ephemeralPublicKey)
            let wrappingKey = try wrappingKey(own: privateKey, peer: peer, ephemeralPublic: envelope.ephemeralPublicKey, recipientPublic: privateKey.publicKey.rawRepresentation)
            guard let wrapped = WrappedKey(combined: envelope.sealedFileKey) else { throw VaultCryptoError.invalidEnvelope }
            let fileKey = try KeyWrap.unwrap(wrapped, with: wrappingKey, purpose: .importKey)
            let manifest = try MetaBox.open(ImportManifest.self, from: envelope.sealedManifest, key: fileKey, context: manifestContext)
            return (fileKey, manifest)
        } catch {
            throw VaultCryptoError.invalidEnvelope
        }
    }

    private static func wrappingKey(own: Curve25519.KeyAgreement.PrivateKey, peer: Curve25519.KeyAgreement.PublicKey, ephemeralPublic: Data, recipientPublic: Data) throws -> SymmetricKey {
        let shared = try own.sharedSecretFromKeyAgreement(with: peer)
        return shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: ephemeralPublic + recipientPublic, sharedInfo: info, outputByteCount: 32)
    }
}
