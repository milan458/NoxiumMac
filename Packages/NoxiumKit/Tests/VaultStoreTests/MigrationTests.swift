import Foundation
import GRDB
import Testing
import VaultCrypto
@testable import VaultStore

/// Spec 11: for each schema version, a fixture database from the previous version upgrades
/// without loss, and every item still opens.
///
/// `Fixtures/<version>/` holds a real database at that schema version plus its encrypted
/// files. When adding a schema version, generate a fixture for the version before it:
///   DARKROOM_WRITE_FIXTURES=v2 swift test --filter writeFixture
/// Never regenerate an existing fixture: it stands for data already on users' phones.
@Suite("Migrations and update safety")
struct MigrationTests {
    static let fixtureNotes = ["Bank codes": "1234-5678", "Packing list": "passport\ncharger", "Empty": ""]
    static let photoBytes = Data((0..<3000).map { UInt8($0 % 251) })
    static let previousVersions = AppDatabase.schemaVersions.dropLast()

    static func fixtureURL(_ version: String) -> URL? {
        let url = Bundle.module.resourceURL?.appendingPathComponent("Fixtures/\(version)")
        return url.flatMap { FileManager.default.fileExists(atPath: $0.appendingPathComponent("db.sqlite").path) ? $0 : nil }
    }

    @Test func freshDatabaseHasAllMigrations() throws {
        let db = try AppDatabase.inMemory()
        let applied = try db.writer.read { try AppDatabase.migrator.appliedMigrations($0) }
        #expect(applied == AppDatabase.schemaVersions)
    }

    @Test(arguments: Array(previousVersions))
    func fixtureUpgradesWithoutLoss(version: String) throws {
        let fixture = try #require(Self.fixtureURL(version), "missing Fixtures/\(version) — see the comment above")
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("mig-" + UUID().uuidString)
        try FileManager.default.copyItem(at: fixture, to: work)
        defer { try? FileManager.default.removeItem(at: work) }

        let before = try DatabaseQueue(path: work.appendingPathComponent("db.sqlite").path)
        let applied = try before.read { try AppDatabase.migrator.appliedMigrations($0) }
        #expect(applied.last == version)
        try before.close()

        let database = try AppDatabase.open(at: work.appendingPathComponent("db.sqlite"))
        let files = try FileStore(root: work.appendingPathComponent("Vaults"))
        let manager = VaultManager(database: database, files: files, kdfParams: .fastForTesting)
        let session = try manager.unlock(.pattern(Patterns.main))
        let frames = try session.frames()
        #expect(frames.count == Self.fixtureNotes.count + 1)
        for frame in frames where frame.kind == .note {
            #expect(try session.noteBody(frame) == Self.fixtureNotes[frame.meta.name])
        }
        let photo = try #require(frames.first { $0.kind == .photo })
        #expect(try session.data(for: photo) == Self.photoBytes)
        #expect(try session.thumbnailData(for: photo) == Data("thumb".utf8))
        #expect(try session.rolls().map(\.meta.name) == ["Roll A"])
        #expect(try session.fullCheck().isEmpty)
        #expect(try manager.unlock(.pattern(Patterns.decoy)).frames().isEmpty)
        // Newer features work on an upgraded vault.
        try manager.setPassphrase(of: session, to: "upgraded passphrase")
        #expect(try manager.unlock(.passphrase("upgraded passphrase")).vaultId == session.vaultId)
        try session.addNote(title: "after upgrade", body: "ok")
        #expect(try session.frames().count == Self.fixtureNotes.count + 2)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DARKROOM_WRITE_FIXTURES"] != nil))
    func writeFixture() throws {
        let version = try #require(ProcessInfo.processInfo.environment["DARKROOM_WRITE_FIXTURES"])
        try #require(AppDatabase.schemaVersions.contains(version))
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/\(version)")
        try #require(!FileManager.default.fileExists(atPath: source.path), "Fixtures/\(version) exists; never regenerate a fixture")

        let env = try TestEnvironment()
        let main = try env.manager.createVault(pattern: Patterns.main, name: "Main", role: .main)
        _ = try env.manager.createVault(pattern: Patterns.decoy, name: "Main", role: .decoy)
        for (title, body) in Self.fixtureNotes { try main.addNote(title: title, body: body) }
        var photo = NewFrame(kind: .photo, source: .data(Self.photoBytes), originalFilename: "IMG_0001.JPG", uti: "public.jpeg")
        photo.thumbnail = Data("thumb".utf8)
        try main.add(photo)
        try main.createRoll(name: "Roll A")

        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let queue = try DatabaseQueue(path: source.appendingPathComponent("db.sqlite").path)
        try AppDatabase.migrator.migrate(queue, upTo: version)
        let tables = try queue.read { try String.fetchAll($0, sql: "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' AND name NOT LIKE 'grdb_%'") }
        for table in tables {
            let columns = try queue.read { try Row.fetchAll($0, sql: "PRAGMA table_info(\(table))").map { $0["name"] as String } }
            let rows = try env.database.writer.read { try Row.fetchAll($0, sql: "SELECT \(columns.joined(separator: ",")) FROM \(table)") }
            try queue.write { db in
                for row in rows {
                    try db.execute(sql: "INSERT INTO \(table) (\(columns.joined(separator: ","))) VALUES (\(columns.map { _ in "?" }.joined(separator: ",")))", arguments: StatementArguments(columns.map { row[$0] as DatabaseValue }))
                }
            }
        }
        try queue.writeWithoutTransaction { try $0.execute(sql: "VACUUM") }
        try queue.close()
        try FileManager.default.copyItem(at: env.files.root, to: source.appendingPathComponent("Vaults"))
    }
}
