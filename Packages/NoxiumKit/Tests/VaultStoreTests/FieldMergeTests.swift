import Foundation
import GRDB
import Testing
import VaultCrypto
@testable import VaultStore

@Suite("Per-field merge across devices")
struct FieldMergeTests {
    let t0 = Date(timeIntervalSince1970: 1_750_000_000)

    @Test func stampMarksOnlyChangedFields() {
        var meta = ItemMeta(name: "a", originalFilename: "a.jpg", uti: "public.jpeg", wrappedFileKey: Data([1]))
        let before = meta
        meta.isFavourite = true
        let times = FieldMerge.stamp(old: before, new: meta, times: nil, now: t0)
        #expect(times == ["isFavourite": t0])
    }

    @Test func differentFieldsFromEachSideBothSurvive() throws {
        let base = ItemMeta(name: "IMG_1", originalFilename: "IMG_1.HEIC", uti: "public.heic", wrappedFileKey: Data([1]))
        var phone = base
        phone.isFavourite = true
        phone.fieldTimes = ["isFavourite": t0.addingTimeInterval(10)]
        var pad = base
        pad.name = "Passport"
        pad.fieldTimes = ["name": t0.addingTimeInterval(20)]
        let result = try #require(FieldMerge.merge(local: .init(phone, times: phone.fieldTimes, updated: t0.addingTimeInterval(10)), remote: .init(pad, times: pad.fieldTimes, updated: t0.addingTimeInterval(20))))
        #expect(result.value.isFavourite)
        #expect(result.value.name == "Passport")
        #expect(!result.remoteFileWins)
    }

    @Test func sameFieldNewestWinsAndTiesStayLocal() throws {
        let base = ItemMeta(name: "x", originalFilename: "x", uti: "public.jpeg", wrappedFileKey: Data([1]))
        var local = base, remote = base
        local.name = "local"; local.fieldTimes = ["name": t0.addingTimeInterval(30)]
        remote.name = "remote"; remote.fieldTimes = ["name": t0.addingTimeInterval(20)]
        #expect(FieldMerge.merge(local: .init(local, times: local.fieldTimes, updated: t0), remote: .init(remote, times: remote.fieldTimes, updated: t0))?.value.name == "local")
        remote.fieldTimes = ["name": t0.addingTimeInterval(30)]
        #expect(FieldMerge.merge(local: .init(local, times: local.fieldTimes, updated: t0), remote: .init(remote, times: remote.fieldTimes, updated: t0))?.value.name == "local")
    }

    @Test func fileBoundFieldsTravelTogether() throws {
        var local = ItemMeta(name: "n", originalFilename: "n", uti: "public.utf8-plain-text", wrappedFileKey: Data([1]))
        local.notePreview = "old"
        local.fieldTimes = ["file": t0]
        var remote = local
        remote.wrappedFileKey = Data([2])
        remote.notePreview = "new"
        remote.fieldTimes = ["file": t0.addingTimeInterval(5)]
        let result = try #require(FieldMerge.merge(local: .init(local, times: local.fieldTimes, updated: t0), remote: .init(remote, times: remote.fieldTimes, updated: t0)))
        #expect(result.remoteFileWins)
        #expect(result.value.wrappedFileKey == Data([2]) && result.value.notePreview == "new")
    }

    /// End to end: a remote version parked while this device had unsynced edits merges on unlock.
    @Test func parkedRemoteVersionMergesInSession() throws {
        let env = try TestEnvironment()
        let session = try env.manager.createVault(pattern: Patterns.main, name: "Main", role: .main)
        let frame = try session.add(NewFrame(kind: .photo, source: .data(Data([1, 2, 3])), originalFilename: "IMG_1.JPG", uti: "public.jpeg"))

        // "Other device": renames the frame at t+20.
        var remote = frame.meta
        remote.name = "Renamed elsewhere"
        remote.fieldTimes = ["name": env.clock.addingTimeInterval(20)]
        let remoteSealed = try MetaBox.seal(json: remote, key: session.key, context: Contexts.itemMeta)

        // This device: favourites it at t+10 (unsynced).
        env.clock.addTimeInterval(10)
        try session.setFavourite([frame.id], true)

        try env.database.writer.write { db in
            try db.execute(sql: "UPDATE item SET remoteMeta = ?, remoteFileRef = ?, remoteUpdatedAt = ? WHERE id = ?",
                           arguments: [remoteSealed, frame.fileRef, env.clock.addingTimeInterval(10), frame.id])
        }
        let box = ChangeCollector()
        session.onChange = { box.append($0) }
        env.clock.addTimeInterval(30)
        #expect(try session.mergeRemoteChanges() == 1)

        let merged = try #require(try session.frame(id: frame.id))
        #expect(merged.meta.name == "Renamed elsewhere")
        #expect(merged.meta.isFavourite)
        #expect(merged.syncState == .pending, "merged result must be uploaded again")
        #expect(box.items.contains(.itemsSaved([frame.id])))
        let leftover = try env.database.writer.read { try Row.fetchOne($0, sql: "SELECT remoteMeta FROM item WHERE id = ?", arguments: [frame.id]) }
        #expect(leftover?["remoteMeta"] as Data? == nil)
        #expect(try session.data(for: merged) == Data([1, 2, 3]))
    }

    @Test func noteEditedOnBothSidesKeepsNewerFile() throws {
        let env = try TestEnvironment()
        let session = try env.manager.createVault(pattern: Patterns.main, name: "Main", role: .main)
        let note = try session.addNote(title: "List", body: "milk")
        let key = try session.fileKey(for: note)

        // Other device writes a new file at t+50.
        let remoteFile = try env.files.storeData(Data("milk, eggs".utf8), vaultId: session.vaultId, key: key)
        var remote = note.meta
        remote.notePreview = "milk, eggs"
        remote.fieldTimes = ["file": env.clock.addingTimeInterval(50)]
        let remoteSealed = try MetaBox.seal(json: remote, key: session.key, context: Contexts.itemMeta)

        env.clock.addTimeInterval(10)
        try session.saveNote(note.id, title: "List", body: "bread") // local edit at t+10
        let localRef = try #require(try session.frame(id: note.id)).fileRef
        try env.database.writer.write { db in
            try db.execute(sql: "UPDATE item SET remoteMeta = ?, remoteFileRef = ?, remoteByteSize = ?, remoteUpdatedAt = ? WHERE id = ?",
                           arguments: [remoteSealed, remoteFile.ref, remoteFile.size, env.clock.addingTimeInterval(40), note.id])
        }
        try session.mergeRemoteChanges()
        let merged = try #require(try session.frame(id: note.id))
        #expect(try session.noteBody(merged) == "milk, eggs")
        #expect(merged.fileRef == remoteFile.ref)
        #expect(!env.files.exists(vaultId: session.vaultId, ref: localRef), "the losing file is removed only after the switch")
    }

    @Test func rollRenamedOnBothSides() throws {
        let env = try TestEnvironment()
        let session = try env.manager.createVault(pattern: Patterns.main, name: "Main", role: .main)
        let roll = try session.createRoll(name: "Trips", colour: .amber)
        var remote = roll.meta
        remote.colour = .sky
        remote.fieldTimes = ["colour": env.clock.addingTimeInterval(20)]
        let sealed = try MetaBox.seal(json: remote, key: session.key, context: Contexts.rollMeta)
        env.clock.addTimeInterval(10)
        try session.updateRoll(roll.id) { $0.name = "Holidays" }
        try env.database.writer.write { db in
            try db.execute(sql: "UPDATE roll SET remoteMeta = ?, remoteUpdatedAt = ? WHERE id = ?", arguments: [sealed, env.clock.addingTimeInterval(10), roll.id])
        }
        try session.mergeRemoteChanges()
        let merged = try #require(try session.rolls().first)
        #expect(merged.meta.name == "Holidays")
        #expect(merged.meta.colour == .sky)
    }
}
