import Foundation
import GRDB
import Testing
import VaultCrypto
@testable import VaultStore

@Suite("Frames, rolls, notes, fixer tray")
struct VaultSessionTests {
    @Test func addFrameRoundTripsBytesAndThumbnail() throws {
        let env = try TestEnvironment()
        let session = try env.manager.createVault(pattern: Patterns.main, name: "Main", role: .main)
        let payload = SecureRandom.bytes(2_500_000)
        let url = try env.writeTempFile(payload, name: "IMG_0001.HEIC")
        var input = NewFrame(kind: .photo, source: .file(url), originalFilename: "IMG_0001.HEIC", uti: "public.heic")
        input.thumbnail = Data("thumb".utf8)
        input.captureDate = Date(timeIntervalSince1970: 1_600_000_000)
        input.width = 4032
        input.height = 3024
        let frame = try session.add(input)
        #expect(try session.data(for: frame) == payload)
        #expect(try session.thumbnailData(for: frame) == Data("thumb".utf8))
        #expect(frame.meta.captureDate == input.captureDate)
        // The file on disk is ciphertext with a random name.
        let stored = try Data(contentsOf: env.files.url(vaultId: session.vaultId, ref: frame.fileRef))
        #expect(stored.prefix(4) == Data("DRK1".utf8))
        #expect(stored.range(of: payload.prefix(64)) == nil)
        #expect(!frame.fileRef.contains("IMG"))
        // Metadata in the DB is encrypted.
        let raw = try env.database.writer.read { try ItemRecord.fetchOne($0, key: frame.id) }
        #expect(try #require(raw).encryptedMeta.range(of: Data("IMG_0001".utf8)) == nil)
    }

    @Test func notesAutosaveCreatesNewFile() throws {
        let env = try TestEnvironment()
        let session = try env.manager.createVault(pattern: Patterns.main, name: "Main", role: .main)
        let note = try session.addNote(title: "Codes", body: "first")
        try session.saveNote(note.id, title: "Codes", body: "second version")
        let updated = try #require(try session.frame(id: note.id))
        #expect(updated.fileRef != note.fileRef)
        #expect(!env.files.exists(vaultId: session.vaultId, ref: note.fileRef))
        #expect(try session.noteBody(updated) == "second version")
        #expect(updated.meta.notePreview == "second version")
    }

    @Test func fixerTrayLifecycle() throws {
        let env = try TestEnvironment()
        let session = try env.manager.createVault(pattern: Patterns.main, name: "Main", role: .main)
        let a = try session.addNote(title: "a", body: "a")
        let b = try session.addNote(title: "b", body: "b")
        try session.delete([a.id, b.id])
        #expect(try session.frames().isEmpty)
        #expect(try session.deletedFrames().count == 2)
        try session.restore([a.id])
        #expect(try session.frames().map(\.id) == [a.id])
        env.clock.addTimeInterval(29 * 86_400)
        #expect(try session.purgeExpired() == 0)
        env.clock.addTimeInterval(2 * 86_400)
        #expect(try session.purgeExpired() == 1)
        #expect(!env.files.exists(vaultId: session.vaultId, ref: b.fileRef))
        let tombstones = try env.database.writer.read { try TombstoneRecord.fetchAll($0) }
        #expect(tombstones.map(\.recordName) == [b.id])
    }

    @Test func rollsNestMoveAndDelete() throws {
        let env = try TestEnvironment()
        let session = try env.manager.createVault(pattern: Patterns.main, name: "Main", role: .main)
        let parent = try session.createRoll(name: "Trips")
        let child = try session.createRoll(name: "Rome", parentRollId: parent.id)
        let note = try session.addNote(title: "ticket", body: "x")
        try session.move([note], toRoll: child.id)
        #expect(try session.frame(id: note.id)?.rollId == child.id)
        // Can't move a roll into its own child.
        try session.moveRoll(parent.id, toParent: child.id)
        #expect(try session.rolls().first { $0.id == parent.id }?.parentRollId == nil)
        // Delete, keeping frames: they go to the parent.
        try session.deleteRoll(child.id, keepFrames: true)
        #expect(try session.frame(id: note.id)?.rollId == parent.id)
        // Delete with frames: they go to the fixer tray.
        try session.deleteRoll(parent.id, keepFrames: false)
        #expect(try session.frames().isEmpty)
        #expect(try session.deletedFrames().map(\.id) == [note.id])
        #expect(try session.rolls().isEmpty)
    }

    @Test func rollWithOwnPatternStaysLocked() throws {
        let env = try TestEnvironment()
        let session = try env.manager.createVault(pattern: Patterns.main, name: "Main", role: .main)
        let roll = try session.createRoll(name: "Private")
        let note = try session.addNote(title: "inside", body: "hidden body")
        let outside = try session.addNote(title: "outside", body: "visible")
        try session.move([note], toRoll: roll.id)
        try session.setRollPattern(roll.id, pattern: Patterns.roll)
        session.lockRolls()

        let reopened = try env.manager.unlock(.pattern(Patterns.main))
        #expect(try reopened.frames().map(\.id) == [outside.id])
        #expect(try reopened.rolls().first?.isLocked == true)
        #expect(throws: VaultError.wrongPattern) { try reopened.unlockRoll(roll.id, pattern: Patterns.wrong) }
        try reopened.unlockRoll(roll.id, pattern: Patterns.roll)
        let inside = try #require(try reopened.frame(id: note.id))
        #expect(try reopened.noteBody(inside) == "hidden body")

        try reopened.removeRollPattern(roll.id)
        let again = try env.manager.unlock(.pattern(Patterns.main))
        #expect(try Set(again.frames().map(\.id)) == [note.id, outside.id])
    }

    @Test func customOrderAndFavourites() throws {
        let env = try TestEnvironment()
        let session = try env.manager.createVault(pattern: Patterns.main, name: "Main", role: .main)
        let ids = try (0..<4).map { try session.addNote(title: "\($0)", body: "").id }
        try session.reorder(ids.reversed())
        #expect(try session.frames().map(\.id) == ids.reversed())
        try session.setFavourite([ids[1]], true)
        #expect(try session.frames().filter(\.meta.isFavourite).map(\.id) == [ids[1]])
    }

    @Test func photoAndVideoLimitsAreSeparateAndNotesAreFree() throws {
        let env = try TestEnvironment()
        let session = try env.manager.createVault(pattern: Patterns.main, name: "Main", role: .main)
        let limits = FrameLimits(photos: 2, videos: 1)
        let photo = NewFrame(kind: .photo, source: .data(Data([1, 2, 3])), originalFilename: "a.jpg", uti: "public.jpeg")
        let video = NewFrame(kind: .video, source: .data(Data([4, 5, 6])), originalFilename: "a.mov", uti: "com.apple.quicktime-movie")
        try session.add(photo, limits: limits)
        try session.add(photo, limits: limits)
        #expect(throws: VaultError.frameLimitReached(limit: 2)) { try session.add(photo, limits: limits) }
        try session.add(video, limits: limits)
        #expect(throws: VaultError.videoLimitReached(limit: 1)) { try session.add(video, limits: limits) }
        try session.addNote(title: "still fine", body: "")
        #expect(session.photoCount == 2)
        #expect(session.videoCount == 1)
    }

    @Test func integrityCheckFindsDamage() throws {
        let env = try TestEnvironment()
        let session = try env.manager.createVault(pattern: Patterns.main, name: "Main", role: .main)
        let good = try session.addNote(title: "good", body: String(repeating: "g", count: 100))
        let bad = try session.addNote(title: "bad", body: String(repeating: "b", count: 100))
        let missing = try session.addNote(title: "missing", body: "m")
        let badURL = try env.files.url(vaultId: session.vaultId, ref: bad.fileRef)
        var bytes = try Data(contentsOf: badURL)
        bytes[40] ^= 0xFF
        try bytes.write(to: badURL)
        env.files.remove(vaultId: session.vaultId, ref: missing.fileRef)
        #expect(try session.quickCheck().map(\.frameId) == [missing.id])
        let damaged = try session.fullCheck()
        #expect(Set(damaged.map(\.frameId)) == [bad.id, missing.id])
        #expect(!damaged.map(\.frameId).contains(good.id))
    }

    @Test func closeClearsTempFiles() throws {
        let env = try TestEnvironment()
        let session = try env.manager.createVault(pattern: Patterns.main, name: "Main", role: .main)
        let note = try session.addNote(title: "n", body: "body")
        let temp = try session.decryptToTemp(note)
        #expect(FileManager.default.fileExists(atPath: temp.path))
        session.close()
        #expect(!FileManager.default.fileExists(atPath: temp.path))
    }

    @Test func changeNotificationsFire() throws {
        let env = try TestEnvironment()
        let session = try env.manager.createVault(pattern: Patterns.main, name: "Main", role: .main)
        let box = ChangeCollector()
        session.onChange = { box.append($0) }
        let note = try session.addNote(title: "n", body: "b")
        try session.eraseNow([note.id])
        #expect(box.items.contains(.itemsSaved([note.id])))
        #expect(box.items.contains(.recordsDeleted([note.id])))
    }

    /// Spec 11 performance: 10,000-item vault opens to the contact sheet in under 1 s.
    /// Measured here on the Mac; the real budget must be confirmed on an iPhone 12.
    @Test func tenThousandItemsDecodeQuickly() throws {
        let env = try TestEnvironment(onDisk: true)
        let session = try env.manager.createVault(pattern: Patterns.main, name: "Main", role: .main)
        let fileKey = KeyWrap.newKey()
        let wrapped = try KeyWrap.wrap(fileKey, with: session.key, purpose: .fileKey).combined
        try env.database.writer.write { db in
            for index in 0..<10_000 {
                var meta = ItemMeta(name: "IMG_\(index)", originalFilename: "IMG_\(index).HEIC", uti: "public.heic", wrappedFileKey: wrapped)
                meta.captureDate = Date(timeIntervalSince1970: Double(1_600_000_000 + index))
                try ItemRecord(
                    id: SecureRandom.identifier(),
                    vaultId: session.vaultId,
                    rollId: nil,
                    kind: .photo,
                    position: Double(index),
                    deletedAt: nil,
                    encryptedMeta: MetaBox.seal(json: meta, key: session.key, context: Contexts.itemMeta),
                    fileRef: "f\(index)",
                    thumbRef: nil,
                    byteSize: 1000,
                    syncState: .sealed,
                    updatedAt: Date()
                ).insert(db)
            }
        }
        let start = Date()
        let frames = try session.frames()
        let elapsed = Date().timeIntervalSince(start)
        #expect(frames.count == 10_000)
        #expect(elapsed < 1.0, "decoding 10k frames took \(elapsed)s")
    }
}

final class ChangeCollector: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var items: [VaultChange] = []
    func append(_ item: VaultChange) { lock.lock(); items.append(item); lock.unlock() }
}
