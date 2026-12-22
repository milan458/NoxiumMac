import Foundation
import GRDB
import Testing
import VaultCrypto
@testable import VaultStore

@Suite("Vault creation, unlock, decoy, duress, lockout")
struct VaultManagerTests {
    @Test func createAndUnlock() throws {
        let env = try TestEnvironment()
        let created = try env.manager.createVault(pattern: Patterns.main, name: "Main", role: .main)
        let opened = try env.manager.unlock(.pattern(Patterns.main))
        #expect(opened.vaultId == created.vaultId)
        #expect(opened.meta.role == .main)
    }

    @Test func rejectsShortPattern() throws {
        let env = try TestEnvironment()
        #expect(throws: VaultError.patternTooShort) {
            try env.manager.createVault(pattern: BoltPattern(drawing: [0, 1, 2]), name: "x", role: .main)
        }
    }

    @Test func wrongPatternOpensNothing() throws {
        let env = try TestEnvironment()
        _ = try env.manager.createVault(pattern: Patterns.main, name: "Main", role: .main)
        #expect(throws: VaultError.wrongPattern) { try env.manager.unlock(.pattern(Patterns.wrong)) }
    }

    @Test func wrongPatternWithNoVaultsLooksTheSame() throws {
        let env = try TestEnvironment()
        try env.manager.ensureDevice()
        #expect(throws: VaultError.wrongPattern) { try env.manager.unlock(.pattern(Patterns.wrong)) }
    }

    @Test func decoyOpensItsOwnVault() throws {
        let env = try TestEnvironment()
        let main = try env.manager.createVault(pattern: Patterns.main, name: "Main", role: .main)
        let decoy = try env.manager.createVault(pattern: Patterns.decoy, name: "Main", role: .decoy)
        try main.addNote(title: "real", body: "secret")
        try decoy.addNote(title: "decoy", body: "nothing here")
        let openedDecoy = try env.manager.unlock(.pattern(Patterns.decoy))
        #expect(openedDecoy.vaultId == decoy.vaultId)
        #expect(try openedDecoy.frames().map(\.meta.name) == ["decoy"])
        let openedMain = try env.manager.unlock(.pattern(Patterns.main))
        #expect(try openedMain.frames().map(\.meta.name) == ["real"])
    }

    @Test func rejectsPatternThatOpensAnotherVault() throws {
        let env = try TestEnvironment()
        _ = try env.manager.createVault(pattern: Patterns.main, name: "Main", role: .main)
        #expect(throws: VaultError.patternInUse) { try env.manager.createVault(pattern: Patterns.main, name: "Decoy", role: .decoy) }
    }

    @Test func lockoutThresholds() throws {
        let env = try TestEnvironment()
        _ = try env.manager.createVault(pattern: Patterns.main, name: "Main", role: .main)
        for _ in 0..<4 { #expect(throws: VaultError.wrongPattern) { try env.manager.unlock(.pattern(Patterns.wrong)) } }
        // Fifth failure: 30 s.
        #expect(throws: VaultError.lockedOut(until: env.clock.addingTimeInterval(30))) { try env.manager.unlock(.pattern(Patterns.wrong)) }
        // Even the right pattern is refused while locked out.
        #expect(throws: VaultError.lockedOut(until: env.clock.addingTimeInterval(30))) { try env.manager.unlock(.pattern(Patterns.main)) }
        env.clock.addTimeInterval(31)
        for _ in 0..<4 { _ = try? env.manager.unlock(.pattern(Patterns.wrong)); env.clock.addTimeInterval(31) }
        // Tenth failure: 5 minutes.
        #expect(throws: VaultError.lockedOut(until: env.clock.addingTimeInterval(300))) { try env.manager.unlock(.pattern(Patterns.wrong)) }
        env.clock.addTimeInterval(301)
        for _ in 0..<4 { _ = try? env.manager.unlock(.pattern(Patterns.wrong)); env.clock.addTimeInterval(301) }
        // Fifteenth: 30 minutes.
        #expect(throws: VaultError.lockedOut(until: env.clock.addingTimeInterval(1800))) { try env.manager.unlock(.pattern(Patterns.wrong)) }
        #expect(env.manager.lockoutStatus().failures == 15)
        env.clock.addTimeInterval(1801)
        _ = try env.manager.unlock(.pattern(Patterns.main))
        #expect(env.manager.lockoutStatus().failures == 0)
    }

    @Test func changePatternKeepsFiles() throws {
        let env = try TestEnvironment()
        let session = try env.manager.createVault(pattern: Patterns.main, name: "Main", role: .main)
        let note = try session.addNote(title: "t", body: "body text")
        try env.manager.changePattern(of: session, to: Patterns.roll)
        #expect(throws: VaultError.wrongPattern) { try env.manager.unlock(.pattern(Patterns.main)) }
        let reopened = try env.manager.unlock(.pattern(Patterns.roll))
        #expect(try reopened.noteBody(try #require(try reopened.frame(id: note.id))) == "body text")
    }

    @Test func passphraseAlternative() throws {
        let env = try TestEnvironment()
        let session = try env.manager.createVault(pattern: Patterns.main, name: "Main", role: .main)
        try env.manager.setPassphrase(of: session, to: "correct horse battery")
        #expect(try env.manager.unlock(.passphrase("correct horse battery")).vaultId == session.vaultId)
        #expect(throws: VaultError.wrongPattern) { try env.manager.unlock(.passphrase("wrong passphrase")) }
        #expect(throws: VaultError.passphraseTooShort) { try env.manager.setPassphrase(of: session, to: "short") }
        try env.manager.setPassphrase(of: session, to: nil)
        #expect(throws: VaultError.wrongPattern) { try env.manager.unlock(.passphrase("correct horse battery")) }
    }

    @Test func recoveryPhraseOpensMainIgnoringCaseAndSpacing() throws {
        let env = try TestEnvironment()
        let session = try env.manager.createVault(pattern: Patterns.main, name: "Main", role: .main)
        let phrase = "twelve growing umbrellas took highly across your cow"
        try env.manager.setPassphrase(of: session, to: phrase)
        #expect(try env.manager.unlock(.passphrase("Twelve  growing umbrellas took\nhighly across YOUR cow ")).vaultId == session.vaultId)
        #expect(throws: VaultError.wrongPattern) { try env.manager.unlock(.passphrase("twelve growing umbrellas took highly across your dog")) }
        // Short passphrases stay exact.
        try env.manager.setPassphrase(of: session, to: "Correct Horse")
        #expect(throws: VaultError.wrongPattern) { try env.manager.unlock(.passphrase("correct horse")) }
    }

    @Test func faceIDKeyOpensOnlyMain() throws {
        let env = try TestEnvironment()
        let main = try env.manager.createVault(pattern: Patterns.main, name: "Main", role: .main)
        let decoy = try env.manager.createVault(pattern: Patterns.decoy, name: "Main", role: .decoy)
        #expect(try env.manager.unlock(vaultId: main.vaultId, key: main.vaultKeyForKeychain).vaultId == main.vaultId)
        #expect(throws: VaultError.wrongPattern) { try env.manager.unlock(vaultId: decoy.vaultId, key: decoy.vaultKeyForKeychain) }
    }

    /// Spec 11: after the duress pattern, no trace of the other vaults remains on disk or in the database.
    @Test func duressErasesEverythingElse() throws {
        let env = try TestEnvironment(onDisk: true)
        let main = try env.manager.createVault(pattern: Patterns.main, name: "Main", role: .main)
        let decoy = try env.manager.createVault(pattern: Patterns.decoy, name: "Holiday", role: .decoy)
        let marker = "TOP-SECRET-MARKER-\(UUID().uuidString)"
        try main.addNote(title: marker, body: marker)
        let photo = try env.writeTempFile(Data(repeating: 7, count: 5000), name: "a.jpg")
        try main.add(NewFrame(kind: .photo, source: .file(photo), originalFilename: "a.jpg", uti: "public.jpeg"))
        _ = try main.createRoll(name: "Roll")
        try decoy.addNote(title: "decoy", body: "decoy")

        let duress = try env.manager.createVault(pattern: Patterns.duress, name: "Main", role: .duress)
        try duress.updateMeta { $0.duressScope = .deviceAndICloud }
        try duress.addNote(title: "groceries", body: "milk")

        let erasedBox = ErasedCollector()
        env.manager.onVaultErased = { erasedBox.append($0) }

        let opened = try env.manager.unlock(.pattern(Patterns.duress))
        #expect(opened.vaultId == duress.vaultId)
        #expect(opened.meta.role == .main, "duress vault must look ordinary afterwards")
        #expect(try opened.frames().map(\.meta.name) == ["groceries"])

        // Database: only the duress vault's rows remain.
        let counts = try env.database.writer.read { db in
            (try VaultRecord.fetchCount(db),
             try ItemRecord.filter(Column("vaultId") != duress.vaultId).fetchCount(db),
             try RollRecord.fetchCount(db),
             try TombstoneRecord.filter(Column("vaultId") != duress.vaultId).fetchCount(db))
        }
        #expect(counts.0 == 1 && counts.1 == 0 && counts.2 == 0 && counts.3 == 0)

        // Disk: only the duress vault's folder.
        #expect(env.files.vaultFolderIds() == [duress.vaultId])

        // The SQLite files (db, wal, shm) don't contain the old vault IDs.
        let dbFolder = env.directory
        for name in try FileManager.default.contentsOfDirectory(atPath: dbFolder.path) where name.hasPrefix("db.sqlite") {
            let bytes = try Data(contentsOf: dbFolder.appendingPathComponent(name))
            #expect(bytes.range(of: Data(main.vaultId.utf8)) == nil, "\(name) still mentions main vault")
            #expect(bytes.range(of: Data(decoy.vaultId.utf8)) == nil, "\(name) still mentions decoy vault")
        }

        #expect(Set(erasedBox.items.map(\.vaultId)) == [main.vaultId, decoy.vaultId])
        #expect(erasedBox.items.allSatisfy { $0.deleteFromICloud })
        #expect(throws: VaultError.wrongPattern) { try env.manager.unlock(.pattern(Patterns.main)) }
    }

    @Test func duressDefaultsToThisDeviceOnly() throws {
        let env = try TestEnvironment()
        _ = try env.manager.createVault(pattern: Patterns.main, name: "Main", role: .main)
        let duress = try env.manager.createVault(pattern: Patterns.duress, name: "Main", role: .duress)
        #expect(duress.meta.duressScope == .thisDeviceOnly)
        let erasedBox = ErasedCollector()
        env.manager.onVaultErased = { erasedBox.append($0) }
        _ = try env.manager.unlock(.pattern(Patterns.duress))
        #expect(erasedBox.items.count == 1)
        #expect(erasedBox.items.allSatisfy { !$0.deleteFromICloud })
    }
}

final class ErasedCollector: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var items: [ErasedVault] = []
    func append(_ item: ErasedVault) { lock.lock(); items.append(item); lock.unlock() }
}
