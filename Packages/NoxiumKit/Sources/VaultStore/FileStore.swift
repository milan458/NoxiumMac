import CryptoKit
import Foundation
import VaultCrypto

/// Encrypted files on disk: `<root>/Vaults/<vault id>/<random id>`.
///
/// - Folder and file names are random IDs, never real names.
/// - Files use `FileProtectionType.complete` and are excluded from the device backup
///   (the CloudKit backup is the supported route).
/// - A file is only ever replaced after its replacement is fully written and verified.
public final class FileStore: @unchecked Sendable {
    public let root: URL
    public let tempRoot: URL
    /// Mac only: every vault's files share one folder, so browsing the disk doesn't show how many
    /// vaults there are. The files themselves are the same in both layouts.
    public enum Layout: Sendable { case folderPerVault, flat }
    public let layout: Layout
    private let fileManager = FileManager.default

    public init(root: URL, tempRoot: URL? = nil, layout: Layout = .folderPerVault) throws {
        self.root = root
        self.layout = layout
        self.tempRoot = tempRoot ?? FileManager.default.temporaryDirectory.appendingPathComponent("DarkroomDecrypted", isDirectory: true)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        Self.excludeFromBackup(root)
    }

    public func folder(forVault vaultId: String) throws -> URL {
        if layout == .flat { return root }
        let url = root.appendingPathComponent(vaultId, isDirectory: true)
        if !fileManager.fileExists(atPath: url.path) {
            try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
            Self.excludeFromBackup(url)
        }
        return url
    }

    public func url(vaultId: String, ref: String) throws -> URL {
        try folder(forVault: vaultId).appendingPathComponent(ref)
    }

    public func exists(vaultId: String, ref: String) -> Bool {
        guard let url = try? url(vaultId: vaultId, ref: ref) else { return false }
        return fileManager.fileExists(atPath: url.path)
    }

    /// Encrypts `source` into a new file and verifies every tag before returning its ref.
    public func storeFile(from source: URL, vaultId: String, key: SymmetricKey, ref: String? = nil, progress: ((Double) -> Void)? = nil) throws -> (ref: String, size: Int) {
        let ref = ref ?? SecureRandom.identifier()
        let destination = try url(vaultId: vaultId, ref: ref)
        let partial = destination.appendingPathExtension("partial")
        do {
            try ChunkedCipher.encryptFile(at: source, to: partial, key: key, progress: progress)
            try ChunkedCipher.verifyFile(at: partial, key: key)
            try fileManager.moveItem(at: partial, to: destination)
        } catch {
            try? fileManager.removeItem(at: partial)
            throw error
        }
        finish(destination)
        return (ref, Self.size(of: destination))
    }

    /// Encrypts an in-memory buffer (thumbnails, notes, camera stills).
    public func storeData(_ data: Data, vaultId: String, key: SymmetricKey) throws -> (ref: String, size: Int) {
        let ref = SecureRandom.identifier()
        let encrypted = try ChunkedCipher.encrypt(data, key: key)
        try writeVerified(encrypted, to: url(vaultId: vaultId, ref: ref), key: key)
        return (ref, encrypted.count)
    }

    /// Stores an already-encrypted DRK1 file (from iCloud or the share extension) after verifying it.
    public func adoptEncryptedFile(at source: URL, vaultId: String, ref: String? = nil, key: SymmetricKey, move: Bool) throws -> (ref: String, size: Int) {
        try ChunkedCipher.verifyFile(at: source, key: key)
        let ref = ref ?? SecureRandom.identifier()
        let destination = try url(vaultId: vaultId, ref: ref)
        let partial = destination.appendingPathExtension("partial")
        try? fileManager.removeItem(at: partial)
        if move { try fileManager.moveItem(at: source, to: partial) } else { try fileManager.copyItem(at: source, to: partial) }
        if fileManager.fileExists(atPath: destination.path) {
            _ = try fileManager.replaceItemAt(destination, withItemAt: partial)
        } else {
            try fileManager.moveItem(at: partial, to: destination)
        }
        finish(destination)
        return (ref, Self.size(of: destination))
    }

    /// Stores ciphertext received from iCloud while the vault is locked (multi-device sync).
    /// It can't be verified without the key; "Check vault" verifies it later. Never
    /// overwrites an existing file.
    public func adoptUnverified(at source: URL, vaultId: String, ref: String) throws {
        let destination = try url(vaultId: vaultId, ref: ref)
        guard !fileManager.fileExists(atPath: destination.path) else { return }
        let partial = destination.appendingPathExtension("partial")
        try? fileManager.removeItem(at: partial)
        try fileManager.copyItem(at: source, to: partial)
        try fileManager.moveItem(at: partial, to: destination)
        finish(destination)
    }

    private func writeVerified(_ encrypted: Data, to destination: URL, key: SymmetricKey) throws {
        let partial = destination.appendingPathExtension("partial")
        do {
            try encrypted.write(to: partial, options: .atomic)
            try ChunkedCipher.verifyFile(at: partial, key: key)
            try fileManager.moveItem(at: partial, to: destination)
        } catch {
            try? fileManager.removeItem(at: partial)
            throw error
        }
        finish(destination)
    }

    public func reader(vaultId: String, ref: String, key: SymmetricKey) throws -> ChunkedReader {
        try ChunkedReader(url: url(vaultId: vaultId, ref: ref), key: key)
    }

    public func readAll(vaultId: String, ref: String, key: SymmetricKey) throws -> Data {
        try reader(vaultId: vaultId, ref: ref, key: key).readAll()
    }

    public func verify(vaultId: String, ref: String, key: SymmetricKey) throws {
        try ChunkedCipher.verifyFile(at: url(vaultId: vaultId, ref: ref), key: key)
    }

    public func remove(vaultId: String, ref: String) {
        guard let url = try? url(vaultId: vaultId, ref: ref) else { return }
        try? fileManager.removeItem(at: url)
    }

    public func removeVaultFolder(_ vaultId: String) throws {
        if layout == .flat { return } // Files go one by one: see VaultManager.eraseVault.
        let url = root.appendingPathComponent(vaultId, isDirectory: true)
        if fileManager.fileExists(atPath: url.path) { try fileManager.removeItem(at: url) }
    }

    /// Flat layout: deletes files no vault refers to, such as those of an interrupted import.
    /// Only call when no vault is open, or a file being added could be taken for a stray.
    public func removeUnreferenced(keeping refs: Set<String>) {
        guard layout == .flat else { return }
        for name in (try? fileManager.contentsOfDirectory(atPath: root.path)) ?? [] where !refs.contains(name) {
            try? fileManager.removeItem(at: root.appendingPathComponent(name))
        }
    }

    public func vaultFolderIds() -> [String] {
        if layout == .flat { return [] }
        return (try? fileManager.contentsOfDirectory(atPath: root.path))?.filter { !$0.hasPrefix(".") } ?? []
    }

    public func bytesUsed(vaultId: String) -> Int {
        let folder = root.appendingPathComponent(vaultId, isDirectory: true)
        guard let enumerator = fileManager.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total = 0
        for case let url as URL in enumerator {
            total += (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        }
        return total
    }

    // MARK: Decrypted temp files (share sheet, export, playback fallbacks)

    /// A fresh temp file URL for decrypted content. Wiped by `clearTemp()` on lock.
    public func makeTempURL(filename: String) throws -> URL {
        let folder = tempRoot.appendingPathComponent(SecureRandom.identifier(), isDirectory: true)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        Self.excludeFromBackup(folder)
        return folder.appendingPathComponent(Self.safeFilename(filename))
    }

    public func decryptToTemp(vaultId: String, ref: String, key: SymmetricKey, filename: String) throws -> URL {
        let destination = try makeTempURL(filename: filename)
        try ChunkedCipher.decryptFile(at: url(vaultId: vaultId, ref: ref), to: destination, key: key)
        Self.protect(destination, protection: .complete)
        return destination
    }

    public func clearTemp() {
        try? fileManager.removeItem(at: tempRoot)
    }

    // MARK: Helpers

    private func finish(_ url: URL) {
        Self.protect(url, protection: .complete)
        Self.excludeFromBackup(url)
    }

    static func size(of url: URL) -> Int {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    }

    static func safeFilename(_ name: String) -> String {
        let cleaned = name.components(separatedBy: CharacterSet(charactersIn: "/:\\\0")).joined(separator: "_")
        return cleaned.isEmpty ? "file" : cleaned
    }

    public enum Protection { case complete, untilFirstAuth }

    public static func protect(_ url: URL, protection: Protection) {
        #if os(iOS)
        let type: FileProtectionType = protection == .complete ? .complete : .completeUntilFirstUserAuthentication
        try? FileManager.default.setAttributes([.protectionKey: type], ofItemAtPath: url.path)
        #endif
    }

    public static func excludeFromBackup(_ url: URL) {
        var url = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }
}
