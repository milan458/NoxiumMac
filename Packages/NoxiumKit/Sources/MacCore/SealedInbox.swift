import CryptoKit
import Foundation
import VaultCrypto
import VaultStore

/// Files dropped on the menu bar while Noxium is locked.
///
/// They are encrypted to a public key kept on disk. The matching private key is stored encrypted under
/// the main vault's key, so nothing can open them until that vault is opened.
public final class SealedInbox: @unchecked Sendable {
    public struct Item: Sendable {
        public let id: String
        let file: URL
        let envelope: URL
    }

    private static let context = "noxium.mac.inbox-key.v1"
    private let root: URL
    private var publicKeyURL: URL { root.appendingPathComponent("public") }
    private var privateKeyURL: URL { root.appendingPathComponent("private") }

    public init(root: URL) { self.root = root }

    /// False until a main vault has been made.
    public var isReady: Bool { publicKey != nil }

    private var publicKey: Curve25519.KeyAgreement.PublicKey? {
        (try? Data(contentsOf: publicKeyURL)).flatMap { try? .init(rawRepresentation: $0) }
    }

    /// Finds or makes the key pair. Main vault only; any other vault gets nothing and leaves no sign.
    public func privateKey(for session: VaultSession) throws -> Curve25519.KeyAgreement.PrivateKey? {
        guard session.meta.role == .main else { return nil }
        let vaultKey = session.vaultKeyForKeychain
        if let sealed = try? Data(contentsOf: privateKeyURL),
           let raw = try? MetaBox.open(sealed, key: vaultKey, context: Self.context),
           let key = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: raw) {
            if publicKey?.rawRepresentation != key.publicKey.rawRepresentation {
                try key.publicKey.rawRepresentation.write(to: publicKeyURL, options: .atomic)
            }
            return key
        }
        // Another main vault, opened from iCloud, may own what is waiting. Never replace the key to it.
        guard waiting().isEmpty else { return nil }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let key = ImportSeal.makeKeyPair()
        try MetaBox.seal(key.rawRepresentation, key: vaultKey, context: Self.context).write(to: privateKeyURL, options: .atomic)
        try key.publicKey.rawRepresentation.write(to: publicKeyURL, options: .atomic)
        return key
    }

    /// Encrypts a file and checks the encrypted copy. The original isn't touched.
    public func seal(_ url: URL, filename: String? = nil, uti: String) throws {
        guard let publicKey else { throw VaultError.vaultNotFound }
        try VerifiedOriginal.requireRegularFile(url)
        let id = SecureRandom.identifier()
        let file = root.appendingPathComponent(id)
        let key = KeyWrap.newKey()
        do {
            try ChunkedCipher.encryptFile(at: url, to: file, key: key)
            try ChunkedCipher.verifyFile(at: file, key: key)
            let size = VaultBackup.fileSize(url) ?? 0
            let manifest = ImportManifest(originalFilename: filename ?? url.lastPathComponent, uti: uti, byteSize: size, sharedAt: Date())
            let envelope = try ImportSeal.seal(fileKey: key, manifest: manifest, to: publicKey)
            // Written last: a file without its envelope was never finished.
            try JSONEncoder().encode(envelope).write(to: file.appendingPathExtension("envelope"), options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
    }

    public func waiting() -> [Item] {
        ((try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "envelope" }
            .map { Item(id: $0.deletingPathExtension().lastPathComponent, file: $0.deletingPathExtension(), envelope: $0) }
    }

    /// Decrypts a waiting file to `makeURL(filename)` so it can be imported like any other.
    public func open(_ item: Item, with key: Curve25519.KeyAgreement.PrivateKey, makeURL: (String) throws -> URL) throws -> (url: URL, manifest: ImportManifest) {
        let envelope = try JSONDecoder().decode(ImportEnvelope.self, from: Data(contentsOf: item.envelope))
        let (fileKey, manifest) = try ImportSeal.open(envelope, with: key)
        let url = try makeURL(manifest.originalFilename)
        try ChunkedCipher.decryptFile(at: item.file, to: url, key: fileKey)
        return (url, manifest)
    }

    /// Call only once the vault holds a checked copy.
    public func remove(_ item: Item) {
        try? FileManager.default.removeItem(at: item.envelope)
        try? FileManager.default.removeItem(at: item.file)
    }

    /// Emergency erase, or erasing the main vault.
    public func wipe() { try? FileManager.default.removeItem(at: root) }
}
