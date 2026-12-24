import Foundation
import GRDB
import VaultStore

/// What this Mac last saw in iCloud. Kept apart from the vault's own database, so the vault format is
/// unchanged and a backup never carries it. Losing it is safe: everything is compared again.
public final class CloudState: @unchecked Sendable {
    struct Zone: Codable, FetchableRecord, PersistableRecord {
        static let databaseTableName = "zone"
        var zone: String
        /// Uploads stop if the Mac signs in to another Apple Account.
        var account: String
        /// Tells this copy from a later one made after it was deleted.
        var copyId: String
        var token: Data?
        /// The vault record as last agreed with iCloud.
        var base: Data?
        var baseUpdated: Int64?
        var system: Data?
        var change: String?
    }

    /// An album or item as last agreed with iCloud.
    struct Known: Codable, FetchableRecord, PersistableRecord {
        static let databaseTableName = "known"
        var zone: String
        var name: String
        var isItem: Bool
        var updated: Int64
        /// Nil once iCloud no longer has it.
        var system: Data?
        var change: String?
        var base: Data?
    }

    struct Base: Codable, Equatable {
        /// The item's album, or the album's parent.
        var container: String?
        var position: Double
        var deletedAt: Int64?
        var files: ItemFiles?
    }

    /// A piece already uploaded for an item that isn't finished.
    struct Part: Codable, FetchableRecord, PersistableRecord {
        static let databaseTableName = "part"
        var zone: String
        var name: String
        var item: String
    }

    /// An iCloud copy waiting to be deleted.
    struct Doomed: Codable, FetchableRecord, PersistableRecord {
        static let databaseTableName = "doomed"
        var zone: String
        var account: String
    }

    let db: DatabaseQueue
    /// Encrypted pieces on their way in or out.
    let workFolder: URL

    public init(root: URL) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        workFolder = root.appendingPathComponent("Work", isDirectory: true)
        var config = Configuration()
        config.prepareDatabase { try $0.execute(sql: "PRAGMA secure_delete = ON") }
        db = try DatabaseQueue(path: root.appendingPathComponent("cloud.sqlite").path, configuration: config)
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.create(table: "zone") { t in
                t.primaryKey("zone", .text)
                t.column("account", .text).notNull()
                t.column("copyId", .text).notNull()
                t.column("token", .blob)
                t.column("base", .blob)
                t.column("baseUpdated", .integer)
                t.column("system", .blob)
                t.column("change", .text)
            }
            try db.create(table: "known") { t in
                t.column("zone", .text).notNull()
                t.column("name", .text).notNull()
                t.column("isItem", .boolean).notNull()
                t.column("updated", .integer).notNull()
                t.column("system", .blob)
                t.column("change", .text)
                t.column("base", .blob)
                t.primaryKey(["zone", "name"])
            }
            try db.create(table: "part") { t in
                t.column("zone", .text).notNull()
                t.column("name", .text).notNull()
                t.column("item", .text).notNull().indexed()
                t.primaryKey(["zone", "name"])
            }
            try db.create(table: "doomed") { t in
                t.primaryKey("zone", .text)
                t.column("account", .text).notNull()
            }
        }
        try migrator.migrate(db)
    }

    func zone(_ name: String) throws -> Zone? { try db.read { try Zone.fetchOne($0, key: name) } }

    public func isSyncing(_ vault: VaultRecord) -> Bool { ((try? zone(vault.cloudZoneName)) ?? nil) != nil }

    /// True while any vault here uses iCloud. Never shown: it could hint at another vault.
    public var isInUse: Bool { ((try? db.read { try Zone.fetchCount($0) }) ?? 0) > 0 }

    func update(_ name: String, _ change: (inout Zone) -> Void) throws {
        try db.write { db in
            guard var zone = try Zone.fetchOne(db, key: name) else { return }
            change(&zone)
            try zone.update(db)
        }
    }

    func known(_ zone: String) throws -> [String: Known] {
        try db.read { db in Dictionary(uniqueKeysWithValues: try Known.filter(Column("zone") == zone).fetchAll(db).map { ($0.name, $0) }) }
    }

    /// Forgets a vault here. Its iCloud copy isn't touched unless `deletingCopy` is set.
    public func forget(zone name: String, deletingCopy: Bool = false) throws {
        try db.write { db in
            if deletingCopy, let zone = try Zone.fetchOne(db, key: name) { try Doomed(zone: name, account: zone.account).save(db) }
            for table in ["zone", "known", "part"] { try db.execute(sql: "DELETE FROM \(table) WHERE zone = ?", arguments: [name]) }
        }
        try? FileManager.default.removeItem(at: workFolder)
        try db.vacuum()
    }

    static func encode(_ base: Base) -> Data? { try? JSONEncoder().encode(base) }
    static func decode(_ data: Data?) -> Base? { data.flatMap { try? JSONDecoder().decode(Base.self, from: $0) } }
}
