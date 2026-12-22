import Foundation
import GRDB

/// The local SQLite database. Plaintext columns are only what's needed to query;
/// everything human-readable lives in encrypted blobs.
public final class AppDatabase: @unchecked Sendable {
    public let writer: any DatabaseWriter

    public init(_ writer: any DatabaseWriter) throws {
        self.writer = writer
        try Self.migrator.migrate(writer)
    }

    /// Opens (or creates) the database file. Secure delete is on so erased rows
    /// are overwritten rather than left in free pages.
    public static func open(at url: URL) throws -> AppDatabase {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let pool = try DatabasePool(path: url.path, configuration: configuration)
        let db = try AppDatabase(pool)
        FileStore.protect(url, protection: .untilFirstAuth)
        return db
    }

    public static func inMemory() throws -> AppDatabase {
        try AppDatabase(DatabaseQueue(configuration: configuration))
    }

    static var configuration: Configuration {
        var config = Configuration()
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA secure_delete = ON")
        }
        return config
    }

    public static let schemaVersions = ["v1", "v2", "v3", "v4"]

    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()

        migrator.registerMigration("v1") { db in
            try db.create(table: "device") { t in
                t.primaryKey("id", .text)
                t.column("salt", .blob).notNull()
                t.column("kdfParams", .blob).notNull()
                t.column("createdAt", .datetime).notNull()
            }
            try db.create(table: "vault") { t in
                t.primaryKey("id", .text)
                t.column("wrappedVaultKey", .blob).notNull()
                t.column("wrapNonce", .blob).notNull()
                t.column("kdfParams", .blob).notNull()
                t.column("encryptedMeta", .blob).notNull()
                t.column("cloudZoneName", .text).notNull()
                t.column("updatedAt", .datetime).notNull()
            }
            try db.create(table: "roll") { t in
                t.primaryKey("id", .text)
                t.column("vaultId", .text).notNull().indexed().references("vault", onDelete: .cascade)
                t.column("parentRollId", .text).references("roll", onDelete: .setNull)
                t.column("encryptedMeta", .blob).notNull()
                t.column("position", .double).notNull()
                t.column("updatedAt", .datetime).notNull()
            }
            try db.create(table: "item") { t in
                t.primaryKey("id", .text)
                t.column("vaultId", .text).notNull().references("vault", onDelete: .cascade)
                t.column("rollId", .text).references("roll", onDelete: .setNull)
                t.column("kind", .text).notNull()
                t.column("position", .double).notNull()
                t.column("deletedAt", .datetime)
                t.column("encryptedMeta", .blob).notNull()
                t.column("fileRef", .text).notNull()
                t.column("thumbRef", .text)
                t.column("byteSize", .integer).notNull()
                t.column("syncState", .integer).notNull()
                t.column("updatedAt", .datetime).notNull()
            }
            try db.create(index: "item_vault_position", on: "item", columns: ["vaultId", "position"])
            try db.create(index: "item_vault_deleted", on: "item", columns: ["vaultId", "deletedAt"])
            try db.create(table: "tombstone") { t in
                t.primaryKey("id", .text)
                t.column("vaultId", .text).notNull().indexed()
                t.column("recordName", .text).notNull()
                t.column("deletedAt", .datetime).notNull()
            }
            try db.create(table: "failedLogin") { t in
                t.primaryKey("id", .integer)
                t.column("count", .integer).notNull()
                t.column("lockedUntil", .datetime)
            }
        }

        // v2: passphrase alternative (3.8) and CKSyncEngine state (5).
        migrator.registerMigration("v2") { db in
            try db.alter(table: "vault") { t in
                t.add(column: "altWrappedVaultKey", .blob)
                t.add(column: "altWrapNonce", .blob)
            }
            try db.create(table: "syncEngineState") { t in
                t.primaryKey("id", .text)
                t.column("data", .blob).notNull()
            }
        }

        // v3: CloudKit bookkeeping — which database a vault's zone lives in (private or
        // shared), and the last-known server system fields per record for conflict handling.
        migrator.registerMigration("v3") { db in
            try db.alter(table: "vault") { t in
                t.add(column: "cloudScope", .text).notNull().defaults(to: "private")
                t.add(column: "cloudZoneOwner", .text)
            }
            try db.create(table: "recordSystemFields") { t in
                t.column("zoneName", .text).notNull()
                t.column("recordName", .text).notNull()
                t.column("data", .blob).notNull()
                // The fileRef whose encrypted file is already in iCloud, so it isn't re-uploaded.
                t.column("assetRef", .text)
                t.primaryKey(["zoneName", "recordName"])
            }
        }

        // v4: per-field merge. A remote version that arrived while this device had unsynced
        // edits waits here (still encrypted) until the vault is open and the two can be merged.
        migrator.registerMigration("v4") { db in
            try db.alter(table: "item") { t in
                t.add(column: "remoteMeta", .blob)
                t.add(column: "remoteFileRef", .text)
                t.add(column: "remoteThumbRef", .text)
                t.add(column: "remoteByteSize", .integer)
                t.add(column: "remoteUpdatedAt", .datetime)
            }
            try db.alter(table: "roll") { t in
                t.add(column: "remoteMeta", .blob)
                t.add(column: "remoteUpdatedAt", .datetime)
            }
        }

        return migrator
    }

    /// Flushes the WAL and rebuilds the file so erased data doesn't linger on disk.
    public func compact() throws {
        try writer.writeWithoutTransaction { db in
            try db.execute(sql: "PRAGMA wal_checkpoint(TRUNCATE)")
            try db.execute(sql: "VACUUM")
            try db.execute(sql: "PRAGMA wal_checkpoint(TRUNCATE)")
        }
    }
}
