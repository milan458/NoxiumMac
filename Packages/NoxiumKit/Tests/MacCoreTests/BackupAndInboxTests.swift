import Foundation
import Testing
import VaultCrypto
import VaultStore
@testable import MacCore

@Suite("Flat storage, backup, inbox, export")
struct BackupAndInboxTests {
    typealias Env = MacCoreTests.Env
    static let decoy = BoltPattern(drawing: [0, 1, 2, 7, 12, 17])
    static let duress = BoltPattern(drawing: [24, 23, 22, 17, 12, 7])

    func add(_ data: Data, to session: VaultSession, name: String = "a.jpg") throws -> Frame {
        var frame = NewFrame(kind: .photo, source: .data(data), originalFilename: name, uti: "public.jpeg")
        frame.thumbnail = Data("thumb".utf8)
        return try session.add(frame)
    }

    func fileNames(_ url: URL) -> Set<String> { Set((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []) }

    func drive(_ env: Env) throws -> URL {
        let url = env.root.appendingPathComponent("drive")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func erasingOneVaultLeavesTheOther() throws {
        let env = try Env()
        let manager = try env.manager()
        let main = try MacVault.create(manager, pattern: env.pattern, role: .main)
        let decoy = try MacVault.create(manager, pattern: Self.decoy, role: .decoy)
        let kept = try add(Data("keep".utf8), to: main)
        _ = try add(Data("gone".utf8), to: decoy)
        #expect(fileNames(manager.files.root).count == 4)
        try manager.eraseVault(id: decoy.vaultId, deleteFromICloud: false)
        #expect(fileNames(manager.files.root) == Set([kept.fileRef, kept.thumbRef].compactMap { $0 }))
        #expect(try main.data(for: kept) == Data("keep".utf8))
    }

    @Test func emergencyPatternErasesTheOtherVaults() throws {
        let env = try Env()
        let manager = try env.manager()
        _ = try add(Data("gone".utf8), to: MacVault.create(manager, pattern: env.pattern, role: .main))
        _ = try MacVault.create(manager, pattern: Self.duress, role: .duress)
        let session = try manager.unlock(.pattern(Self.duress))
        #expect(try session.frames().isEmpty)
        #expect(fileNames(manager.files.root).isEmpty)
        #expect(throws: VaultError.wrongPattern) { try manager.unlock(.pattern(env.pattern)) }
    }

    @Test func leftoversOfAnInterruptedImportAreClearedAtLaunch() throws {
        let env = try Env()
        let frame: Frame
        do {
            let manager = try env.manager()
            frame = try add(Data("keep".utf8), to: MacVault.create(manager, pattern: env.pattern, role: .main))
            try Data("junk".utf8).write(to: manager.files.root.appendingPathComponent("abc.partial"))
        }
        let manager = try env.manager()
        #expect(fileNames(manager.files.root) == Set([frame.fileRef, frame.thumbRef].compactMap { $0 }))
    }

    @Test func backupRestoresInFull() throws {
        let env = try Env()
        let drive = try drive(env)
        let manager = try env.manager()
        let main = try MacVault.create(manager, pattern: env.pattern, role: .main)
        try manager.setPassphrase(of: main, to: "one two three four five six seven eight")
        let big = SecureRandom.bytes(1_500_000)
        _ = try add(big, to: main)
        _ = try add(Data("decoy".utf8), to: MacVault.create(manager, pattern: Self.decoy, role: .decoy))
        #expect(try VaultBackup.run(manager, into: drive).copied == 4)
        #expect(try VaultBackup.run(manager, into: drive).copied == 0)

        let otherMac = env.root.appendingPathComponent("other")
        let restore = try BackupRestore(from: drive, staging: env.root.appendingPathComponent("staging"))
        #expect(try !restore.opens(.pattern(Self.duress)))
        #expect(try restore.opens(.passphrase("One two three  four five six seven eight")))
        #expect(try restore.install(at: otherMac) == 0)
        let restored = try MacVault.manager(in: otherMac, kdfParams: .fastForTesting)
        let session = try restored.unlock(.pattern(env.pattern))
        let photo = try #require(try session.frames().first)
        #expect(try session.data(for: photo) == big)
        #expect(try session.fullCheck().isEmpty)
        #expect(try restored.unlock(.pattern(Self.decoy)).frames().count == 1)

        // The second Mac must not write over the first one's backup.
        try VaultBackup.run(restored, into: drive)
        #expect(fileNames(drive) == ["NoxiumVault Backup", "NoxiumVault Backup 2"])
    }

    @Test func aBackupFromBeforeTheRenameCarriesOn() throws {
        let env = try Env()
        let drive = try drive(env)
        let manager = try env.manager()
        let main = try MacVault.create(manager, pattern: env.pattern, role: .main)
        try VaultBackup.run(manager, into: drive)
        let old = drive.appendingPathComponent("Noxium Backup")
        try FileManager.default.moveItem(at: drive.appendingPathComponent("NoxiumVault Backup"), to: old)

        let added = try add(Data("later".utf8), to: main)
        try VaultBackup.run(manager, into: drive)
        #expect(fileNames(drive) == ["Noxium Backup"])
        #expect(fileNames(old.appendingPathComponent("Files")).contains(added.fileRef))
        _ = try BackupRestore(from: drive, staging: env.root.appendingPathComponent("staging"))
    }

    @Test func deletedItemsLeaveTheNextBackup() throws {
        let env = try Env()
        let drive = try drive(env)
        let manager = try env.manager()
        let main = try MacVault.create(manager, pattern: env.pattern, role: .main)
        let gone = try add(Data("gone".utf8), to: main)
        try VaultBackup.run(manager, into: drive)
        let files = drive.appendingPathComponent("NoxiumVault Backup/Files")
        #expect(fileNames(files).contains(gone.fileRef))
        try main.eraseNow([gone.id])
        try VaultBackup.run(manager, into: drive)
        #expect(fileNames(files).isEmpty)
    }

    /// A run that dies while copying must leave the earlier backup fully usable.
    @Test func interruptedBackupKeepsTheLastOne() throws {
        let env = try Env()
        let drive = try drive(env)
        let manager = try env.manager()
        let main = try MacVault.create(manager, pattern: env.pattern, role: .main)
        _ = try add(Data("first".utf8), to: main)
        try VaultBackup.run(manager, into: drive)
        let second = try add(Data("second".utf8), to: main)
        // A folder where the new file should go makes the copy fail part-way.
        let blocker = drive.appendingPathComponent("NoxiumVault Backup/Files/\(second.fileRef)/x")
        try FileManager.default.createDirectory(at: blocker, withIntermediateDirectories: true)
        #expect(throws: (any Error).self) { try VaultBackup.run(manager, into: drive) }

        let root = env.root.appendingPathComponent("other")
        let restore = try BackupRestore(from: drive, staging: env.root.appendingPathComponent("staging"))
        #expect(try restore.install(at: root) == 0)
        let restored = try MacVault.manager(in: root)
        let session = try restored.unlock(.pattern(env.pattern))
        #expect(try session.frames().count == 1)
        #expect(try session.fullCheck().isEmpty)
    }

    @Test func restoreNeverReplacesALibraryWithVaults() throws {
        let env = try Env()
        let drive = try drive(env)
        do {
            let manager = try env.manager()
            _ = try MacVault.create(manager, pattern: env.pattern, role: .main)
            try VaultBackup.run(manager, into: drive)
        }
        let restore = try BackupRestore(from: drive, staging: env.root.appendingPathComponent("staging"))
        #expect(throws: BackupError.libraryNotEmpty) { try restore.install(at: env.vaultRoot) }
        let manager = try env.manager()
        let role = try manager.unlock(.pattern(env.pattern)).meta.role
        #expect(role == .main)
        #expect(throws: BackupError.notABackup) { try BackupRestore(from: env.vaultRoot.appendingPathComponent("Files"), staging: env.root.appendingPathComponent("s2")) }
    }

    @Test func sealedFilesWaitForTheMainVault() throws {
        let env = try Env()
        let manager = try env.manager()
        let inbox = SealedInbox(root: env.root.appendingPathComponent("inbox"))
        let url = try env.file(Data("dropped".utf8), "note.pdf")
        #expect(throws: VaultError.vaultNotFound) { try inbox.seal(url, uti: "com.adobe.pdf") }
        let main = try MacVault.create(manager, pattern: env.pattern, role: .main)
        _ = try inbox.privateKey(for: main)
        try inbox.seal(url, uti: "com.adobe.pdf")
        #expect(FileManager.default.fileExists(atPath: url.path))

        let decoy = try MacVault.create(manager, pattern: Self.decoy, role: .decoy)
        #expect(try inbox.privateKey(for: decoy) == nil)

        let key = try #require(try inbox.privateKey(for: main))
        let item = try #require(inbox.waiting().first)
        let opened = try inbox.open(item, with: key) { try manager.files.makeTempURL(filename: $0) }
        #expect(try Data(contentsOf: opened.url) == Data("dropped".utf8))
        #expect(opened.manifest.originalFilename == "note.pdf")
        inbox.remove(item)
        #expect(inbox.waiting().isEmpty)
    }

    @Test func livePhotoVideoIsCheckedAndExported() throws {
        let env = try Env()
        let manager = try env.manager()
        let main = try MacVault.create(manager, pattern: env.pattern, role: .main)
        let picture = env.root.appendingPathComponent("IMG_1.HEIC"), video = env.root.appendingPathComponent("IMG_1.mov")
        try Data("picture".utf8).write(to: picture)
        try Data("video".utf8).write(to: video)
        var input = NewFrame(kind: .livePhoto, source: .file(picture), originalFilename: "IMG_1.HEIC", uti: "public.heic")
        input.pairedVideo = video
        let frame = try main.add(input)
        _ = try VerifiedOriginal.checkVideo(video, against: frame, in: main)
        #expect(throws: OriginalError.doesNotMatch) { try VerifiedOriginal.checkVideo(picture, against: frame, in: main) }

        let folder = try drive(env)
        try Data("in the way".utf8).write(to: folder.appendingPathComponent("IMG_1.mov"))
        #expect(try Exporter.export(frame, from: main, to: folder).lastPathComponent == "IMG_1 2.HEIC")
        #expect(try Data(contentsOf: folder.appendingPathComponent("IMG_1 2.mov")) == Data("video".utf8))

        #expect(try main.damagedCount() == 0)
        main.files.remove(vaultId: main.vaultId, ref: try #require(frame.meta.pairedFileRef))
        #expect(try main.damagedCount() == 1)
    }

    @Test func sealingWorksAgainAfterAnEmergencyErase() throws {
        let env = try Env()
        let manager = try env.manager()
        let inbox = SealedInbox(root: env.root.appendingPathComponent("inbox"))
        _ = try inbox.privateKey(for: try MacVault.create(manager, pattern: env.pattern, role: .main))
        let emergency = BoltPattern(drawing: [20, 21, 22, 23, 24, 19])
        try MacVault.create(manager, pattern: emergency, role: .duress).close()
        let left = try manager.unlock(.pattern(emergency))
        inbox.wipe()
        #expect(try inbox.privateKey(for: left) != nil)
        #expect(inbox.isReady)
    }

    @Test func exportNeverOverwrites() throws {
        let env = try Env()
        let manager = try env.manager()
        let main = try MacVault.create(manager, pattern: env.pattern, role: .main)
        let frame = try add(Data("x".utf8), to: main)
        let folder = try drive(env)
        #expect(try Exporter.export(frame, from: main, to: folder).lastPathComponent == "a.jpg")
        #expect(try Exporter.export(frame, from: main, to: folder).lastPathComponent == "a 2.jpg")
        #expect(try Data(contentsOf: folder.appendingPathComponent("a 2.jpg")) == Data("x".utf8))
    }

    @Test func checkoutSellsAProductThisAppAccepts() {
        #expect(LicenceProducts.ids.contains(LicenceProducts.forSale))
        #expect(LicenceProducts.checkout.host() == "checkout.dodopayments.com")
        #expect(LicenceProducts.checkout.lastPathComponent == LicenceProducts.forSale)
        #expect(LicenceProducts.checkout.query()?.contains("discountCode=") == true)
    }

    @Test func licenceKeys() {
        #expect(LicenceKey.looksValid(" \"1a2b3c4d-0000-1111-2222-333344445555\"\n"))
        #expect(!LicenceKey.looksValid("1a2b3c4d-0000"))
        let record = LicenceRecord(key: "k", instanceId: "i", lastChecked: Date(timeIntervalSince1970: 0))
        #expect(!record.needsCheck(now: Date(timeIntervalSince1970: 86_400)))
        #expect(record.needsCheck(now: Date(timeIntervalSince1970: 8 * 86_400)))
    }
}
