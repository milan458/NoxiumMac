import Foundation
import VaultCrypto
import VaultStore

/// Where this app keeps its data, and how it creates vaults.
public enum MacVault {
    public static func manager(in root: URL, kdfParams: KDFParams = .standard) throws -> VaultManager {
        let files = try FileStore(
            root: root.appendingPathComponent("Vaults", isDirectory: true),
            tempRoot: root.appendingPathComponent("Decrypted", isDirectory: true)
        )
        // Decrypted copies left behind by a crash or force-quit.
        files.clearTemp()
        let database = try AppDatabase.open(at: root.appendingPathComponent("noxium.sqlite"))
        return VaultManager(database: database, files: files, kdfParams: kdfParams)
    }

    /// The shared code marks new vaults as backed up to iCloud, which queues every item for an upload.
    /// This app has no iCloud, so that is turned off. The field already exists: the format is unchanged.
    public static func create(_ manager: VaultManager, pattern: BoltPattern, name: String, role: VaultRole) throws -> VaultSession {
        let session = try manager.createVault(pattern: pattern, name: name, role: role)
        try session.updateMeta { $0.backupEnabled = false }
        return session
    }
}
