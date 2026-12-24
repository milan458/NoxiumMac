import Foundation
import GRDB
import Testing
import VaultCrypto
@testable import VaultStore
@testable import MacCore

/// Several Macs, one pretend iCloud.
@Suite("iCloud for the Mac")
struct CloudTests {
    static let main = BoltPattern(drawing: [20, 16, 11, 7, 8, 4])
    static let other = BoltPattern(drawing: [0, 1, 2, 7, 12, 17])
    static let erase = BoltPattern(drawing: [24, 23, 22, 17, 12, 7])

    final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 1_780_000_000) }

    final class Mac {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cloud-" + UUID().uuidString, isDirectory: true)
        let manager: VaultManager
        let vaults: CloudVaults
        let state: CloudState
        var session: VaultSession!
        var partSize = 1000

        init(_ cloud: MemoryCloud, _ clock: Clock) throws {
            manager = try MacVault.manager(in: root.appendingPathComponent("Library"), kdfParams: .fastForTesting)
            // Every look at the clock is a little later, as in life.
            manager.now = { clock.now += 0.01; return clock.now }
            state = try CloudState(root: root.appendingPathComponent("Cloud"))
            vaults = CloudVaults(cloud: cloud, state: state)
            let vaults = vaults
            manager.onVaultErased = { vaults.erased($0) }
        }
        deinit { try? FileManager.default.removeItem(at: root) }

        func make() async throws {
            session = try MacVault.create(manager, pattern: CloudTests.main, role: .main)
            try await vaults.turnOn(session, manager: manager)
        }

        func join(_ pattern: BoltPattern = CloudTests.main) async throws {
            #expect(try await vaults.bring(.pattern(pattern), to: manager))
            session = try manager.unlock(.pattern(pattern))
        }

        func sync(locked: Bool = false) async throws {
            let sync = vaults.sync(for: session.record, manager: manager)
            sync.partSize = partSize
            let session = session
            try await sync.run { locked ? nil : session }
        }

        @discardableResult
        func add(_ data: Data, _ name: String = "secret-name.jpg", album: String? = nil) throws -> Frame {
            var frame = NewFrame(kind: .photo, source: .data(data), originalFilename: name, uti: "public.jpeg")
            frame.thumbnail = Data("thumb of \(name)".utf8)
            frame.rollId = album
            return try session.add(frame)
        }

        var frames: [Frame] { get throws { try session.frames(includeDeleted: true) } }
        func frame(_ id: String) throws -> Frame { try #require(try session.frame(id: id)) }
    }

    struct Pair {
        let cloud = MemoryCloud()
        let clock = Clock()
        let a: Mac, b: Mac
        init() throws { a = try Mac(cloud, clock); b = try Mac(cloud, clock) }

        /// Both Macs with the same vault open.
        func joined(_ items: Int = 1) async throws -> [String] {
            try await a.make()
            let ids = try (0..<items).map { try a.add(Data("photo \($0)".utf8), "photo-\($0).jpg").id }
            try await a.sync()
            try await b.join()
            try await b.sync()
            return ids
        }

        func settle() async throws { for _ in 0..<3 { try await a.sync(); try await b.sync() } }

        func expectSame() throws {
            func summary(_ mac: Mac) throws -> [String] {
                try mac.frames.map { "\($0.id) \($0.rollId ?? "-") \($0.position) \($0.deletedAt?.milliseconds ?? 0) \($0.meta.name) \($0.meta.isFavourite) \($0.meta.rotation)" }.sorted()
                    + mac.session.rolls().map { "\($0.id) \($0.parentRollId ?? "-") \($0.meta.name)" }.sorted()
            }
            #expect(try summary(a) == summary(b))
        }
    }

    // MARK: Sending and opening elsewhere

    @Test func aSecondMacOpensTheVaultWithItsPattern() async throws {
        let pair = try Pair()
        try await pair.a.make()
        let big = SecureRandom.bytes(4321), small = Data("small".utf8)
        let album = try pair.a.session.createRoll(name: "Trips")
        let inner = try pair.a.session.createRoll(name: "Japan", parentRollId: album.id)
        let one = try pair.a.add(big, album: inner.id), two = try pair.a.add(small)
        try pair.a.session.setFavourite([two.id], true)
        try await pair.a.sync()
        #expect(try pair.a.frame(one.id).syncState == .sealed)

        try await pair.b.join()
        try await pair.b.sync()
        #expect(try pair.b.session.data(for: pair.b.frame(one.id)) == big)
        #expect(try pair.b.session.data(for: pair.b.frame(two.id)) == small)
        #expect(try pair.b.session.thumbnailData(for: pair.b.frame(one.id)) == Data("thumb of secret-name.jpg".utf8))
        #expect(try pair.b.frame(two.id).meta.isFavourite)
        #expect(try pair.b.frame(one.id).rollId == inner.id)
        #expect(try pair.b.session.rolls().first { $0.id == inner.id }?.parentRollId == album.id)
        #expect(try pair.b.frames.allSatisfy { $0.syncState == .sealed })
        #expect(try pair.b.session.damagedCount() == 0)
        try pair.expectSame()
    }

    @Test func theRecoveryWordsOpenItToo() async throws {
        let pair = try Pair()
        try await pair.a.make()
        let words = RecoveryPhrase.generate()
        try pair.a.manager.setPassphrase(of: pair.a.session, to: words)
        try await pair.a.sync()
        #expect(try await pair.b.vaults.bring(.passphrase(words), to: pair.b.manager))
        #expect(try pair.b.manager.unlock(.passphrase(words)).vaultId == pair.a.session.vaultId)
    }

    @Test func aWrongPatternOpensNothing() async throws {
        let pair = try Pair()
        _ = try await pair.a.make()
        try await pair.a.sync()
        #expect(try await !pair.b.vaults.bring(.pattern(Self.other), to: pair.b.manager))
        #expect(!pair.b.manager.hasAnyVault)
        #expect(!pair.b.state.isInUse)
    }

    @Test func iCloudSeesNoNamesOrContents() async throws {
        let pair = try Pair()
        try await pair.a.make()
        _ = try pair.a.session.createRoll(name: "Very private album")
        try pair.a.add(Data("the plain contents".utf8), "tax-return.jpg")
        try await pair.a.sync()
        let seen = pair.cloud.everything
        for secret in ["Very private album", "the plain contents", "tax-return", "thumb of", "Noxium", "public.jpeg"] {
            #expect(seen.range(of: Data(secret.utf8)) == nil, "\(secret)")
        }
    }

    @Test func nothingIsSentUntilItsTurnedOn() async throws {
        let pair = try Pair()
        pair.a.session = try MacVault.create(pair.a.manager, pattern: Self.main, role: .main)
        try pair.a.add(Data("x".utf8))
        await #expect(throws: CloudError.copyGone) { try await pair.a.sync() }
        #expect(pair.cloud.zoneNames.isEmpty)
    }

    @Test func aSecondRoundSendsNothingAgain() async throws {
        let pair = try Pair()
        _ = try await pair.joined(3)
        let parts = pair.cloud.savedParts, downloads = pair.cloud.downloads
        try await pair.settle()
        #expect(pair.cloud.savedParts == parts)
        #expect(pair.cloud.downloads == downloads)
    }

    @Test func livePhotosKeepTheirVideo() async throws {
        let pair = try Pair()
        try await pair.a.make()
        let video = SecureRandom.bytes(2500)
        let url = pair.a.root.appendingPathComponent("clip.mov")
        try video.write(to: url)
        var live = NewFrame(kind: .livePhoto, source: .data(Data("still".utf8)), originalFilename: "live.heic", uti: "public.heic")
        live.pairedVideo = url
        let id = try pair.a.session.add(live).id
        try await pair.a.sync()
        try await pair.b.join()
        try await pair.b.sync()
        let copy = try #require(try pair.b.session.decryptPairedToTemp(pair.b.frame(id)))
        #expect(try Data(contentsOf: copy) == video)
    }

    // MARK: Changes on both sides

    @Test func fiftyItemsEditedOfflineOnBothMacsEndUpTheSame() async throws {
        let pair = try Pair()
        let ids = try await pair.joined(50)
        let album = try pair.a.session.createRoll(name: "A's album")
        for (index, id) in ids.enumerated() {
            if index % 2 == 0 { try pair.a.session.update(id) { $0.name = "a\(index)" } }
            if index % 3 == 0 { try pair.b.session.setFavourite([id], true) }
            if index % 5 == 0 { try pair.b.session.update(id) { $0.name = "b\(index)" } }
            if index % 7 == 0 { try pair.a.session.move([pair.a.frame(id)], toRoll: album.id) }
            if index % 11 == 0 { try pair.b.session.delete([id]) }
        }
        try pair.a.add(Data("new a".utf8), "new-a.jpg")
        try pair.b.add(Data("new b".utf8), "new-b.jpg")
        try await pair.settle()
        try pair.expectSame()
        #expect(try pair.a.frames.count == 52)
        // Item 0 was changed in four ways at once, and all of them last.
        let zero = try pair.a.frame(ids[0])
        #expect(zero.meta.isFavourite && zero.meta.name == "b0" && zero.rollId == album.id && zero.isDeleted)
        // Item 6 was renamed on one Mac and made a favourite on the other.
        let six = try pair.b.frame(ids[6])
        #expect(six.meta.isFavourite && six.meta.name == "a6")
    }

    /// With the real clock, whose times are finer than the database keeps.
    @Test func editsOnBothMacsAtOnceAreBothKept() async throws {
        let pair = try Pair()
        pair.a.manager.now = { Date() }
        pair.b.manager.now = { Date() }
        for id in try await pair.joined(40) {
            try pair.b.session.setFavourite([id], true)
            try pair.a.session.update(id) { $0.name = "renamed" }
        }
        try await pair.b.sync()
        try await pair.a.sync()
        try await pair.b.sync()
        try pair.expectSame()
        #expect(try pair.b.frames.allSatisfy { $0.meta.isFavourite && $0.meta.name == "renamed" })
        let parts = pair.cloud.savedParts
        try await pair.settle()
        #expect(pair.cloud.savedParts == parts)
        #expect(try pair.a.vaults.unfinished(in: pair.a.manager, state: pair.a.state).isEmpty)
    }

    @Test func anotherMacGettingInFirstLosesNothing() async throws {
        let pair = try Pair()
        let id = try await pair.joined()[0]
        try pair.a.session.update(id) { $0.name = "renamed on a" }
        try pair.b.session.setFavourite([id], true)
        // B's change lands between A looking and A sending.
        let b = pair.b
        pair.cloud.beforeSave = {
            let done = DispatchSemaphore(value: 0)
            Task { try? await b.sync(); done.signal() }
            done.wait()
        }
        try await pair.a.sync()
        try await pair.settle()
        try pair.expectSame()
        #expect(try pair.a.frame(id).meta.name == "renamed on a")
        #expect(try pair.a.frame(id).meta.isFavourite)
    }

    @Test func albumsMovedIntoEachOtherStayVisible() async throws {
        let pair = try Pair()
        _ = try await pair.joined()
        let x = try pair.a.session.createRoll(name: "X"), y = try pair.a.session.createRoll(name: "Y")
        try await pair.settle()
        try pair.a.session.moveRoll(x.id, toParent: y.id)
        try pair.b.session.moveRoll(y.id, toParent: x.id)
        try await pair.settle()
        try pair.expectSame()
        #expect(try pair.a.session.rolls().contains { $0.parentRollId == nil })
    }

    @Test func aNewPatternReachesTheOtherMac() async throws {
        let pair = try Pair()
        _ = try await pair.joined()
        try pair.a.manager.changePattern(of: pair.a.session, to: Self.other)
        try await pair.a.sync()
        // B is locked and hasn't heard: its old pattern still works there, and the new one comes from iCloud.
        #expect(throws: VaultError.wrongPattern) { try pair.b.manager.unlock(.pattern(Self.other)) }
        #expect(try await pair.b.vaults.bring(.pattern(Self.other), to: pair.b.manager))
        pair.b.session = try pair.b.manager.unlock(.pattern(Self.other))
        try await pair.b.sync()
        #expect(throws: VaultError.wrongPattern) { try pair.b.manager.unlock(.pattern(Self.main)) }
        #expect(try pair.b.frames.count == 1)
    }

    @Test func aNewPatternOnOneMacAndWordsOnTheOtherBothLast() async throws {
        let pair = try Pair()
        _ = try await pair.joined()
        let words = RecoveryPhrase.generate()
        try pair.a.manager.changePattern(of: pair.a.session, to: Self.other)
        try pair.b.manager.setPassphrase(of: pair.b.session, to: words)
        try await pair.settle()
        for mac in [pair.a, pair.b] {
            #expect(try mac.manager.unlock(.pattern(Self.other)).vaultId == pair.a.session.vaultId)
            #expect(try mac.manager.unlock(.passphrase(words)).vaultId == pair.a.session.vaultId)
        }
    }

    // MARK: Deleting

    @Test func recentlyDeletedAndRecoveredTravel() async throws {
        let pair = try Pair()
        let id = try await pair.joined()[0]
        try pair.a.session.delete([id])
        try await pair.settle()
        #expect(try pair.b.frame(id).isDeleted)
        try pair.b.session.restore([id])
        try await pair.settle()
        #expect(try !pair.a.frame(id).isDeleted)
    }

    @Test func deletingForGoodMovesItToRecentlyDeletedElsewhere() async throws {
        let pair = try Pair()
        let id = try await pair.joined(2)[0]
        try pair.a.session.eraseNow([id])
        try await pair.settle()
        #expect(try pair.a.frames.count == 1)
        #expect(pair.cloud.names("Item").count == 1)
        #expect(pair.cloud.names("Part").count == 2)
        let there = try pair.b.frame(id)
        #expect(there.isDeleted)
        // Recovering it on that Mac brings it back everywhere.
        try pair.b.session.restore([id])
        try await pair.settle()
        #expect(try pair.a.session.data(for: pair.a.frame(id)) == Data("photo 0".utf8))
        try pair.expectSame()
    }

    @Test func anEditMadeOfflineSurvivesDeletionElsewhere() async throws {
        let pair = try Pair()
        let id = try await pair.joined()[0]
        try pair.a.session.eraseNow([id])
        try pair.b.session.update(id) { $0.name = "still wanted" }
        try await pair.settle()
        #expect(try pair.a.frame(id).meta.name == "still wanted")
        #expect(try pair.a.session.data(for: pair.a.frame(id)) == Data("photo 0".utf8))
    }

    @Test func deletingAnAlbumKeepsItsItemsElsewhere() async throws {
        let pair = try Pair()
        let id = try await pair.joined()[0]
        let album = try pair.a.session.createRoll(name: "Gone soon")
        try pair.a.session.move([pair.a.frame(id)], toRoll: album.id)
        try await pair.settle()
        #expect(try pair.b.frame(id).rollId == album.id)
        try pair.a.session.deleteRoll(album.id, keepFrames: true)
        try await pair.settle()
        #expect(try pair.b.session.rolls().isEmpty)
        #expect(try pair.b.frame(id).rollId == nil)
        try pair.expectSame()
    }

    // MARK: A deleted iCloud copy

    @Test func aDeletedCopyIsNeverRecreated() async throws {
        let pair = try Pair()
        let id = try await pair.joined()[0]
        try pair.a.vaults.turnOff(pair.a.session, manager: pair.a.manager, deletingCopy: true)
        try await pair.a.vaults.deleteWaitingCopies()
        #expect(pair.cloud.zoneNames.isEmpty)
        try pair.b.session.setFavourite([id], true)
        await #expect(throws: CloudError.copyGone) { try await pair.b.sync() }
        await #expect(throws: CloudError.copyGone) { try await pair.b.sync(locked: true) }
        #expect(pair.cloud.zoneNames.isEmpty)
        // B keeps everything.
        try pair.b.vaults.copyIsGone(pair.b.session, manager: pair.b.manager)
        #expect(try pair.b.session.data(for: pair.b.frame(id)) == Data("photo 0".utf8))
        #expect(!pair.b.session.meta.backupEnabled)
    }

    @Test func aCopyMadeAgainIsntMistakenForTheOldOne() async throws {
        let pair = try Pair()
        _ = try await pair.joined(2)
        try pair.a.vaults.turnOff(pair.a.session, manager: pair.a.manager, deletingCopy: true)
        try pair.a.session.eraseNow(pair.a.frames.map(\.id))
        try await pair.a.vaults.turnOn(pair.a.session, manager: pair.a.manager)
        try await pair.a.sync()
        await #expect(throws: CloudError.copyGone) { try await pair.b.sync() }
        #expect(try pair.b.frames.filter(\.isDeleted).isEmpty)
    }

    @Test func turningItOffAndOnAgainJoinsTheSameCopy() async throws {
        let pair = try Pair()
        let id = try await pair.joined()[0]
        try pair.a.vaults.turnOff(pair.a.session, manager: pair.a.manager, deletingCopy: false)
        try pair.a.session.update(id) { $0.name = "while off" }
        try pair.b.session.setFavourite([id], true)
        try await pair.b.sync()
        try await pair.a.vaults.turnOn(pair.a.session, manager: pair.a.manager)
        try await pair.settle()
        try pair.expectSame()
        #expect(try pair.b.frame(id).meta.name == "while off")
        #expect(try pair.a.frame(id).meta.isFavourite)
    }

    @Test func aCopyToDeleteWaitsUntilOnline() async throws {
        let pair = try Pair()
        _ = try await pair.joined()
        try pair.a.vaults.turnOff(pair.a.session, manager: pair.a.manager, deletingCopy: true)
        pair.cloud.failures = [.offline]
        await #expect(throws: CloudError.offline) { try await pair.a.vaults.deleteWaitingCopies() }
        #expect(pair.a.vaults.hasCopiesToDelete)
        try await pair.a.vaults.deleteWaitingCopies()
        #expect(!pair.a.vaults.hasCopiesToDelete)
        #expect(pair.cloud.zoneNames.isEmpty)
    }

    // MARK: Emergency erase

    @Test(arguments: [false, true]) func emergencyErase(alsoICloud: Bool) async throws {
        let pair = try Pair()
        _ = try await pair.joined()
        let empty = try MacVault.create(pair.a.manager, pattern: Self.erase, role: .duress)
        if alsoICloud { try empty.updateMeta { $0.duressScope = .deviceAndICloud } }
        let session = try pair.a.manager.unlock(.pattern(Self.erase))
        #expect(try session.frames().isEmpty)
        #expect(!pair.a.state.isInUse)
        // A round that was still going can't bring anything back.
        await #expect(throws: CloudError.copyGone) { try await pair.a.sync() }
        #expect(try FileManager.default.contentsOfDirectory(atPath: pair.a.manager.files.root.path).isEmpty)
        try await pair.a.vaults.deleteWaitingCopies()
        #expect(pair.cloud.zoneNames.isEmpty == alsoICloud)
        #expect(!pair.a.vaults.hasCopiesToDelete)
        #expect(try pair.b.frames.count == 1)
    }

    // MARK: When things go wrong

    @Test func aLargeFileCarriesOnWhereItStopped() async throws {
        let pair = try Pair()
        try await pair.a.make()
        let data = SecureRandom.bytes(9_500)
        let id = try pair.a.add(data).id
        // Look, save the vault, then four sends before the connection drops.
        pair.cloud.failures = [nil, nil, nil, nil, nil, nil, .offline]
        await #expect(throws: CloudError.offline) { try await pair.a.sync() }
        let before = pair.cloud.savedParts
        #expect(before > 0)
        #expect(pair.cloud.names("Item").isEmpty)
        // Locked now: sending needs no key.
        try await pair.a.sync(locked: true)
        #expect(pair.cloud.savedParts == pair.cloud.names("Part").count)

        try await pair.b.join()
        pair.cloud.failures = [nil, nil, nil, nil, nil, .offline]
        await #expect(throws: CloudError.offline) { try await pair.b.sync() }
        #expect(try pair.b.frame(id).syncState == .remoteOnly)
        try await pair.b.sync(locked: true)
        #expect(pair.cloud.downloads == pair.cloud.names("Part").count)
        #expect(try pair.b.session.data(for: pair.b.frame(id)) == data)
    }

    @Test func aDroppedConnectionAtAnyPointEndsUpTheSame() async throws {
        for step in 0..<14 {
            let pair = try Pair()
            let ids = try await pair.joined(2)
            try pair.a.session.update(ids[0]) { $0.name = "a" }
            try pair.b.session.setFavourite([ids[0]], true)
            try pair.a.add(SecureRandom.bytes(2_500))
            try pair.b.session.eraseNow([ids[1]])
            pair.cloud.failures = Array(repeating: nil, count: step) + [.offline]
            try? await pair.a.sync()
            try? await pair.b.sync()
            pair.cloud.failures = []
            try await pair.settle()
            #expect(try pair.a.frame(ids[0]).meta.name == "a" && pair.a.frame(ids[0]).meta.isFavourite, "step \(step)")
            #expect(try pair.b.frames.count == 2, "step \(step)")
            #expect(try pair.b.session.damagedCount() == 0, "step \(step)")
        }
    }

    @Test func losingTheBookkeepingLosesNothing() async throws {
        let pair = try Pair()
        let ids = try await pair.joined(3)
        pair.cloud.forgetHistory()
        try pair.b.session.setFavourite([ids[1]], true)
        try pair.a.session.eraseNow([ids[2]])
        try await pair.settle()
        #expect(try pair.a.frame(ids[1]).meta.isFavourite)
        #expect(try pair.b.frame(ids[2]).isDeleted)
        #expect(try pair.b.frames.count == 3)
    }

    @Test func changesArriveInPages() async throws {
        let pair = try Pair()
        pair.cloud.pageSize = 3
        _ = try await pair.joined(20)
        #expect(try pair.b.frames.count == 20)
        try pair.expectSame()
    }

    @Test func anotherAppleAccountGetsNothing() async throws {
        let pair = try Pair()
        try await pair.a.make()
        try pair.a.add(Data("x".utf8))
        pair.cloud.signedIn = "someone else"
        await #expect(throws: CloudError.differentAccount) { try await pair.a.sync() }
        pair.cloud.signedIn = nil
        await #expect(throws: CloudError.noAccount) { try await pair.a.sync() }
        #expect(pair.cloud.names("Item").isEmpty)
    }

    @Test func swappedKeysAreRefused() async throws {
        let pair = try Pair()
        _ = try await pair.joined()
        pair.cloud.tamper("Vault") { $0.fields["wrapped"] = .data(Data(repeating: 7, count: 48)) }
        try await pair.settle()
        for mac in [pair.a, pair.b] { #expect(try mac.manager.unlock(.pattern(Self.main)).vaultId == pair.a.session.vaultId) }
        // And the right ones were put back.
        let third = try Mac(pair.cloud, pair.clock)
        try await third.join()
    }

    @Test func fileNamesFromICloudCantLeaveTheFolder() async throws {
        let pair = try Pair()
        try await pair.a.make()
        try pair.a.add(Data("x".utf8))
        try await pair.a.sync()
        pair.cloud.tamper("Item") { $0.fields["fileRef"] = .text("../../outside") }
        try await pair.b.join()
        await #expect(throws: CloudError.newerVersion) { try await pair.b.sync() }
        #expect(try pair.b.frames.isEmpty)
    }

    @Test func iCloudStaysOnWhileSomethingIsOnlyThere() async throws {
        let pair = try Pair()
        try await pair.a.make()
        try pair.a.add(Data("x".utf8))
        try await pair.a.sync()
        try await pair.b.join()
        try await pair.b.vaults.sync(for: pair.b.session.record, manager: pair.b.manager).pull(pair.b.session)
        #expect(throws: CloudError.stillDownloading) { try pair.b.vaults.turnOff(pair.b.session, manager: pair.b.manager, deletingCopy: true) }
        // A folder backup doesn't call it missing.
        let drive = pair.b.root.appendingPathComponent("drive")
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        #expect(try VaultBackup.run(pair.b.manager, into: drive).missing == 0)
    }

    @Test func aSecondMainVaultLeavesSealedFilesAlone() async throws {
        let pair = try Pair()
        _ = try await pair.joined()
        let mine = try MacVault.create(pair.b.manager, pattern: Self.other, role: .main)
        let inbox = SealedInbox(root: pair.b.root.appendingPathComponent("Inbox"))
        #expect(try inbox.privateKey(for: mine) != nil)
        let file = pair.b.root.appendingPathComponent("note.txt")
        try Data("hello".utf8).write(to: file)
        try inbox.seal(file, uti: "public.plain-text")
        #expect(try inbox.privateKey(for: pair.b.session) == nil)
        let key = try #require(try inbox.privateKey(for: mine))
        let out = try inbox.open(inbox.waiting()[0], with: key) { pair.b.root.appendingPathComponent("out-" + $0) }
        #expect(try Data(contentsOf: out.url) == Data("hello".utf8))
    }
}
