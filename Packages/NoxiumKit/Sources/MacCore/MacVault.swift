import Foundation
import GRDB
import VaultCrypto
import VaultStore

/// Where this app keeps its data, and how it creates vaults.
public enum MacVault {
    static let databaseName = "noxium.sqlite"
    static let filesName = "Files"

    /// Opens the library in `root`, creating it if needed, and clears what a crash or force-quit left behind.
    public static func manager(in root: URL, kdfParams: KDFParams = .standard) throws -> VaultManager {
        let files = try FileStore(
            root: root.appendingPathComponent(filesName, isDirectory: true),
            tempRoot: root.appendingPathComponent("Decrypted", isDirectory: true),
            layout: .flat
        )
        files.clearTemp()
        let database = try AppDatabase.open(at: root.appendingPathComponent(databaseName))
        let manager = VaultManager(database: database, files: files, kdfParams: kdfParams)
        files.removeUnreferenced(keeping: try manager.fileRefs())
        return manager
    }

    /// The shared code marks new vaults as backed up to iCloud, which queues every item for an upload.
    /// This app has no iCloud, so that is turned off. The field already exists: the format is unchanged.
    public static func create(_ manager: VaultManager, pattern: BoltPattern, name: String = "Noxium", role: VaultRole) throws -> VaultSession {
        let session = try manager.createVault(pattern: pattern, name: name, role: role)
        try session.updateMeta { meta in
            meta.backupEnabled = false
            meta.sort = .dateAdded
        }
        return session
    }

    /// Gives this library a new identity, so its next backup starts a new folder instead of
    /// replacing one that belongs to another Mac or holds vaults since erased here.
    public static func renewIdentity(_ manager: VaultManager) throws {
        try manager.database.writer.write { try $0.execute(sql: "UPDATE device SET id = ?", arguments: [SecureRandom.identifier()]) }
    }
}
