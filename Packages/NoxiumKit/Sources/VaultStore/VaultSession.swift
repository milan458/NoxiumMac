import CryptoKit
import Foundation
import GRDB
import VaultCrypto

/// What changed in an open vault, so backup can queue uploads.
public enum VaultChange: Sendable, Equatable {
    case vault
    case rollsSaved([String])
    case itemsSaved([String])
    case recordsDeleted([String])
}

/// Input for adding a frame.
public struct NewFrame: Sendable {
    public var kind: ItemKind
    public var source: Source
    public var thumbnail: Data?
    public var originalFilename: String
    public var uti: String
    public var width: Int?
    public var height: Int?
    public var duration: Double?
    public var captureDate: Date?
    public var location: GeoPoint?
    public var pairedVideo: URL?
    public var sourceAssetId: String?
    public var rollId: String?

    public enum Source: Sendable {
        case file(URL)
        case data(Data)
        /// Already DRK1-encrypted with `fileKey` (share extension handoff).
        case encryptedFile(URL, fileKey: SymmetricKey)
    }

    public init(kind: ItemKind, source: Source, originalFilename: String, uti: String) {
        self.kind = kind
        self.source = source
        self.originalFilename = originalFilename
        self.uti = uti
    }
}

/// An unlocked vault. Holds the vault key in memory until `close()`.
public final class VaultSession: @unchecked Sendable {
    public let vaultId: String
    /// Read by the screens while iCloud changes them in the background.
    public private(set) var record: VaultRecord {
        get { valueLock.lock(); defer { valueLock.unlock() }; return heldRecord }
        set { valueLock.lock(); heldRecord = newValue; valueLock.unlock() }
    }
    public private(set) var meta: VaultMeta {
        get { valueLock.lock(); defer { valueLock.unlock() }; return heldMeta }
        set { valueLock.lock(); heldMeta = newValue; valueLock.unlock() }
    }
    private var heldRecord: VaultRecord
    private var heldMeta: VaultMeta
    private let valueLock = NSLock()
    /// Held for a whole change, so two at once can't undo each other.
    private let changeLock = NSRecursiveLock()
    let key: SymmetricKey
    unowned let manager: VaultManager
    public var onChange: (@Sendable (VaultChange) -> Void)?

    private let lock = NSLock()
    private var rollKeys: [String: SymmetricKey] = [:]
    private var rollCache: [String: RollRecord] = [:]

    public static let fixerTrayDays = 30

    init(record: VaultRecord, key: SymmetricKey, meta: VaultMeta, manager: VaultManager) {
        vaultId = record.id
        heldRecord = record
        self.key = key
        heldMeta = meta
        self.manager = manager
    }

    var database: AppDatabase { manager.database }
    public var files: FileStore { manager.files }
    var now: Date { manager.now() }

    /// The vault key, for Face ID enrolment and backup only.
    public var vaultKeyForKeychain: SymmetricKey { key }

    public func close() {
        lock.lock()
        rollKeys.removeAll()
        lock.unlock()
        files.clearTemp()
    }

    // MARK: Vault meta and record

    public func updateMeta(_ change: (inout VaultMeta) -> Void) throws {
        changeLock.lock(); defer { changeLock.unlock() }
        var newMeta = meta
        change(&newMeta)
        let sealed = try MetaBox.seal(json: newMeta, key: key, context: Contexts.vaultMeta)
        try updateRecord { $0.encryptedMeta = sealed }
        meta = newMeta
    }

    func updateRecord(_ change: (inout VaultRecord) -> Void) throws {
        changeLock.lock(); defer { changeLock.unlock() }
        var updated = record
        change(&updated)
        updated.updatedAt = now
        try database.writer.write { try updated.update($0) }
        record = updated
        onChange?(.vault)
    }

    /// Mac only: takes the wrapped keys and settings another Mac saved for this same vault.
    /// Settings that don't open with this vault's key are refused, and nothing changes.
    /// `merge` gets the record as it is now.
    public func replaceRecord(_ merge: (VaultRecord) throws -> VaultRecord) throws {
        changeLock.lock(); defer { changeLock.unlock() }
        let new = try merge(record)
        guard new.id == vaultId else { throw VaultError.vaultNotFound }
        let newMeta = try MetaBox.open(VaultMeta.self, from: new.encryptedMeta, key: key, context: Contexts.vaultMeta)
        try database.writer.write { try new.update($0) }
        record = new
        meta = newMeta
    }

    // MARK: Rolls

    public func rolls() throws -> [Roll] {
        let records = try database.writer.read {
            try RollRecord.filter(Column("vaultId") == vaultId).order(Column("position")).fetchAll($0)
        }
        lock.lock(); defer { lock.unlock() }
        rollCache = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        return records.compactMap { record in
            guard let meta = try? MetaBox.open(RollMeta.self, from: record.encryptedMeta, key: key, context: Contexts.rollMeta) else { return nil }
            return Roll(id: record.id, vaultId: vaultId, parentRollId: record.parentRollId, position: record.position, updatedAt: record.updatedAt, meta: meta, isLocked: meta.hasOwnPattern && rollKeys[record.id] == nil)
        }
    }

    @discardableResult
    public func createRoll(name: String, colour: RollColour = .amber, parentRollId: String? = nil) throws -> Roll {
        let meta = RollMeta(name: name, colour: colour, createdAt: now)
        let position = try database.writer.read { db in
            try Double.fetchOne(db, sql: "SELECT MAX(position) FROM roll WHERE vaultId = ?", arguments: [vaultId]) ?? 0
        } + 1
        let record = RollRecord(id: SecureRandom.identifier(), vaultId: vaultId, parentRollId: parentRollId, encryptedMeta: try MetaBox.seal(json: meta, key: key, context: Contexts.rollMeta), position: position, updatedAt: now)
        try database.writer.write { try record.insert($0) }
        onChange?(.rollsSaved([record.id]))
        return Roll(id: record.id, vaultId: vaultId, parentRollId: parentRollId, position: position, updatedAt: record.updatedAt, meta: meta, isLocked: false)
    }

    public func updateRoll(_ rollId: String, _ change: (inout RollMeta) -> Void) throws {
        try database.writer.write { db in
            guard var record = try RollRecord.fetchOne(db, key: rollId) else { return }
            var meta = try MetaBox.open(RollMeta.self, from: record.encryptedMeta, key: key, context: Contexts.rollMeta)
            let before = meta
            change(&meta)
            meta.fieldTimes = FieldMerge.stamp(old: before, new: meta, times: before.fieldTimes, now: now)
            record.encryptedMeta = try MetaBox.seal(json: meta, key: key, context: Contexts.rollMeta)
            record.updatedAt = now
            try record.update(db)
        }
        onChange?(.rollsSaved([rollId]))
    }

    public func moveRoll(_ rollId: String, toParent parentId: String?) throws {
        guard parentId != rollId else { return }
        // Refuse to move a roll inside its own descendant.
        let all = try rolls()
        var cursor = parentId
        while let current = cursor {
            if current == rollId { return }
            cursor = all.first { $0.id == current }?.parentRollId
        }
        try database.writer.write { db in
            try db.execute(sql: "UPDATE roll SET parentRollId = ?, updatedAt = ? WHERE id = ?", arguments: [parentId, now, rollId])
        }
        onChange?(.rollsSaved([rollId]))
    }

    public func reorderRolls(_ orderedIds: [String]) throws {
        try database.writer.write { db in
            for (index, id) in orderedIds.enumerated() {
                try db.execute(sql: "UPDATE roll SET position = ?, updatedAt = ? WHERE id = ?", arguments: [Double(index), now, id])
            }
        }
        onChange?(.rollsSaved(orderedIds))
    }

    /// Deletes a roll. Its frames either move to the parent roll or go to the fixer tray.
    public func deleteRoll(_ rollId: String, keepFrames: Bool) throws {
        let all = try rolls()
        guard let roll = all.first(where: { $0.id == rollId }) else { return }
        let descendants = descendantIds(of: rollId, in: all)
        let affectedRolls = [rollId] + descendants
        let frameIds = try database.writer.read { db in
            try String.fetchAll(db, ItemRecord.select(Column("id")).filter(affectedRolls.contains(Column("rollId"))))
        }
        if keepFrames {
            let frames = try self.frames(ids: frameIds)
            try move(frames, toRoll: roll.parentRollId)
        } else {
            try delete(frameIds)
            try database.writer.write { db in
                try db.execute(sql: "UPDATE item SET rollId = NULL WHERE rollId IN (\(affectedRolls.map { _ in "?" }.joined(separator: ",")))", arguments: StatementArguments(affectedRolls))
            }
        }
        try database.writer.write { db in
            // Child rolls move up to the deleted roll's parent.
            if keepFrames {
                try db.execute(sql: "UPDATE roll SET parentRollId = ? WHERE parentRollId = ?", arguments: [roll.parentRollId, rollId])
            }
            try RollRecord.deleteOne(db, key: rollId)
            if !keepFrames {
                for id in descendants { try RollRecord.deleteOne(db, key: id) }
            }
            try self.insertTombstones(db, recordNames: keepFrames ? [rollId] : affectedRolls)
        }
        onChange?(.recordsDeleted(keepFrames ? [rollId] : affectedRolls))
    }

    func descendantIds(of rollId: String, in all: [Roll]) -> [String] {
        let children = all.filter { $0.parentRollId == rollId }.map(\.id)
        return children + children.flatMap { descendantIds(of: $0, in: all) }
    }

    // MARK: Per-roll patterns

    /// Gives a roll its own bolt pattern. Its frames are re-sealed under a new roll key,
    /// so they stay locked even inside the open vault.
    public func setRollPattern(_ rollId: String, pattern: BoltPattern) throws {
        guard pattern.isComplete else { throw VaultError.patternTooShort }
        let device = try manager.ensureDevice()
        let rollKey = KeyWrap.newKey()
        let patternKey = try PatternKDF.deriveKey(secret: "roll:" + pattern.encoded, salt: device.salt, params: record.params)
        let wrapped = try KeyWrap.wrap(rollKey, with: patternKey, purpose: .rollKey)
        guard let oldKey = metaKey(forRoll: rollId) else { throw VaultError.rollLocked }
        let frames = try self.frames(includeDeleted: true).filter { $0.rollId == rollId }
        try updateRoll(rollId) { meta in
            meta.hasOwnPattern = true
            meta.ownWrappedKey = wrapped.combined
        }
        lock.lock(); rollKeys[rollId] = rollKey; lock.unlock()
        try reseal(frames, oldKey: oldKey, newKey: rollKey, destination: rollId)
    }

    /// Removes a roll's own pattern (roll must be unlocked).
    public func removeRollPattern(_ rollId: String) throws {
        lock.lock(); let rollKey = rollKeys[rollId]; lock.unlock()
        guard let rollKey else { throw VaultError.rollLocked }
        let frames = try self.frames(includeDeleted: true).filter { $0.rollId == rollId }
        try updateRoll(rollId) { meta in
            meta.hasOwnPattern = false
            meta.ownWrappedKey = nil
        }
        lock.lock(); rollKeys[rollId] = nil; rollCache[rollId] = nil; lock.unlock()
        guard let newKey = metaKey(forRoll: rollId) else { throw VaultError.rollLocked }
        try reseal(frames, oldKey: rollKey, newKey: newKey, destination: rollId)
    }

    public func unlockRoll(_ rollId: String, pattern: BoltPattern) throws {
        guard let roll = try rolls().first(where: { $0.id == rollId }), let wrappedData = roll.meta.ownWrappedKey, let wrapped = WrappedKey(combined: wrappedData) else { throw VaultError.vaultNotFound }
        let device = try manager.ensureDevice()
        let patternKey = try PatternKDF.deriveKey(secret: "roll:" + pattern.encoded, salt: device.salt, params: record.params)
        guard let rollKey = try? KeyWrap.unwrap(wrapped, with: patternKey, purpose: .rollKey) else { throw VaultError.wrongPattern }
        lock.lock(); rollKeys[rollId] = rollKey; lock.unlock()
    }

    public func lockRolls() {
        lock.lock(); rollKeys.removeAll(); lock.unlock()
    }

    /// The key that seals metadata (and wraps file keys) for frames in `rollId`:
    /// the nearest ancestor roll with its own pattern, else the vault key. `nil` = locked.
    func metaKey(forRoll rollId: String?) -> SymmetricKey? {
        guard let rollId else { return key }
        lock.lock(); defer { lock.unlock() }
        var cursor: String? = rollId
        var guardCount = 0
        while let current = cursor, guardCount < 64 {
            guardCount += 1
            if let rollKey = rollKeys[current] { return rollKey }
            guard let record = rollCache[current] ?? (try? database.writer.read({ try RollRecord.fetchOne($0, key: current) })) else { return key }
            rollCache[current] = record
            if let meta = try? MetaBox.open(RollMeta.self, from: record.encryptedMeta, key: key, context: Contexts.rollMeta), meta.hasOwnPattern {
                return nil
            }
            cursor = record.parentRollId
        }
        return key
    }

    // MARK: Frames

    /// Decrypts metadata for every frame this session can see. Frames in locked rolls are skipped.
    public func frames(includeDeleted: Bool = false) throws -> [Frame] {
        _ = try rolls() // refresh roll cache
        let records = try database.writer.read { db -> [ItemRecord] in
            var request = ItemRecord.filter(Column("vaultId") == vaultId)
            if !includeDeleted { request = request.filter(Column("deletedAt") == nil) }
            return try request.order(Column("position")).fetchAll(db)
        }
        return decode(records)
    }

    public func deletedFrames() throws -> [Frame] {
        try frames(includeDeleted: true).filter(\.isDeleted).sorted { ($0.deletedAt ?? .distantPast) > ($1.deletedAt ?? .distantPast) }
    }

    public func frames(ids: [String]) throws -> [Frame] {
        guard !ids.isEmpty else { return [] }
        let records = try database.writer.read { try ItemRecord.filter(ids.contains(Column("id"))).fetchAll($0) }
        return decode(records)
    }

    public func frame(id: String) throws -> Frame? { try frames(ids: [id]).first }

    public var frameCount: Int {
        (try? database.writer.read { try ItemRecord.filter(Column("vaultId") == vaultId && Column("kind") != ItemKind.note.rawValue).fetchCount($0) }) ?? 0
    }

    private func decode(_ records: [ItemRecord]) -> [Frame] {
        var keys: [String?: SymmetricKey?] = [:]
        return records.compactMap { record in
            let metaKey: SymmetricKey?
            if let cached = keys[record.rollId] { metaKey = cached } else {
                metaKey = self.metaKey(forRoll: record.rollId)
                keys[record.rollId] = metaKey
            }
            guard let metaKey, let meta = try? MetaBox.open(ItemMeta.self, from: record.encryptedMeta, key: metaKey, context: Contexts.itemMeta) else { return nil }
            return Frame(
                id: record.id,
                vaultId: record.vaultId,
                rollId: record.rollId,
                kind: record.kind,
                position: record.position,
                deletedAt: record.deletedAt,
                fileRef: record.fileRef,
                thumbRef: record.thumbRef,
                byteSize: record.byteSize,
                syncState: record.syncState,
                updatedAt: record.updatedAt,
                meta: meta
            )
        }
    }

    /// Encrypts and stores a new frame. Every file is verified before the row is written.
    @discardableResult
    public func add(_ input: NewFrame, limits: FrameLimits? = nil, progress: ((Double) -> Void)? = nil) throws -> Frame {
        if let limits { try limits.check(adding: input.kind, to: self) }
        guard let metaKey = metaKey(forRoll: input.rollId) else { throw VaultError.rollLocked }
        let fileKey: SymmetricKey
        let stored: (ref: String, size: Int)
        switch input.source {
        case .file(let url):
            fileKey = KeyWrap.newKey()
            stored = try files.storeFile(from: url, vaultId: vaultId, key: fileKey, progress: progress)
        case .data(let data):
            fileKey = KeyWrap.newKey()
            stored = try files.storeData(data, vaultId: vaultId, key: fileKey)
        case .encryptedFile(let url, let key):
            fileKey = key
            stored = try files.adoptEncryptedFile(at: url, vaultId: vaultId, key: key, move: true)
        }
        var cleanup = [stored.ref]
        do {
            var thumbRef: String?
            var size = stored.size
            if let thumbnail = input.thumbnail {
                let thumb = try files.storeData(thumbnail, vaultId: vaultId, key: fileKey.derived(info: "thumb"))
                thumbRef = thumb.ref
                cleanup.append(thumb.ref)
                size += thumb.size
            }
            var meta = ItemMeta(
                name: (input.originalFilename as NSString).deletingPathExtension,
                originalFilename: input.originalFilename,
                uti: input.uti,
                importDate: now,
                wrappedFileKey: try KeyWrap.wrap(fileKey, with: metaKey, purpose: .fileKey).combined
            )
            meta.width = input.width
            meta.height = input.height
            meta.duration = input.duration
            meta.captureDate = input.captureDate
            meta.location = input.location
            meta.sourceAssetId = input.sourceAssetId
            if let paired = input.pairedVideo {
                let pairedKey = KeyWrap.newKey()
                let pairedStored = try files.storeFile(from: paired, vaultId: vaultId, key: pairedKey, ref: Self.pairedRef(for: stored.ref))
                cleanup.append(pairedStored.ref)
                meta.pairedFileRef = pairedStored.ref
                meta.wrappedPairedKey = try KeyWrap.wrap(pairedKey, with: metaKey, purpose: .fileKey).combined
                size += pairedStored.size
            }
            let position = try nextPosition()
            let record = ItemRecord(
                id: SecureRandom.identifier(), vaultId: vaultId, rollId: input.rollId, kind: input.kind, position: position,
                deletedAt: nil, encryptedMeta: try MetaBox.seal(json: meta, key: metaKey, context: Contexts.itemMeta),
                fileRef: stored.ref, thumbRef: thumbRef, byteSize: size, syncState: self.meta.backupEnabled ? .pending : .notBackedUp, updatedAt: now
            )
            try database.writer.write { try record.insert($0) }
            onChange?(.itemsSaved([record.id]))
            return Frame(
                id: record.id,
                vaultId: vaultId,
                rollId: record.rollId,
                kind: record.kind,
                position: position,
                deletedAt: nil,
                fileRef: record.fileRef,
                thumbRef: thumbRef,
                byteSize: size,
                syncState: record.syncState,
                updatedAt: record.updatedAt,
                meta: meta
            )
        } catch {
            for ref in cleanup { files.remove(vaultId: vaultId, ref: ref) }
            throw error
        }
    }

    /// The paired Live Photo video sits next to the photo, so backup can find it without the key.
    public static func pairedRef(for fileRef: String) -> String { fileRef + "p" }

    private func nextPosition() throws -> Double {
        try database.writer.read { db in
            try Double.fetchOne(db, sql: "SELECT MAX(position) FROM item WHERE vaultId = ?", arguments: [vaultId]) ?? 0
        } + 1
    }

    /// Changes a frame's metadata (rename, favourite, rotate, resume position…).
    @discardableResult
    public func update(_ frameId: String, _ change: (inout ItemMeta) -> Void) throws -> Frame? {
        guard var frame = try frame(id: frameId) else { return nil }
        guard let metaKey = metaKey(forRoll: frame.rollId) else { throw VaultError.rollLocked }
        let before = frame.meta
        change(&frame.meta)
        frame.meta.fieldTimes = FieldMerge.stamp(old: before, new: frame.meta, times: before.fieldTimes, now: now)
        let sealed = try MetaBox.seal(json: frame.meta, key: metaKey, context: Contexts.itemMeta)
        let state: SyncState = meta.backupEnabled ? .pending : .notBackedUp
        try database.writer.write { db in
            try db.execute(sql: "UPDATE item SET encryptedMeta = ?, updatedAt = ?, syncState = CASE WHEN syncState = ? THEN syncState ELSE ? END WHERE id = ?", arguments: [sealed, now, SyncState.remoteOnly.rawValue, state.rawValue, frameId])
        }
        onChange?(.itemsSaved([frameId]))
        return try self.frame(id: frameId)
    }

    public func setFavourite(_ ids: [String], _ value: Bool) throws {
        for id in ids { try update(id) { $0.isFavourite = value } }
    }

    /// Moves frames to a roll (nil = top level), re-sealing when the key domain changes.
    public func move(_ frames: [Frame], toRoll rollId: String?) throws {
        let byRoll = Dictionary(grouping: frames, by: \.rollId)
        for (fromRoll, group) in byRoll {
            try reseal(group, from: fromRoll, to: rollId)
        }
    }

    private func reseal(_ frames: [Frame], from fromRoll: String?, to toRoll: String?) throws {
        guard let oldKey = metaKey(forRoll: fromRoll), let newKey = metaKey(forRoll: toRoll) else { throw VaultError.rollLocked }
        try reseal(frames, oldKey: oldKey, newKey: newKey, destination: toRoll)
    }

    private func reseal(_ frames: [Frame], oldKey: SymmetricKey, newKey: SymmetricKey, destination: String?) throws {
        guard !frames.isEmpty else { return }
        let state: SyncState = meta.backupEnabled ? .pending : .notBackedUp
        try database.writer.write { db in
            for frame in frames {
                var meta = frame.meta
                let fileKey = try KeyWrap.unwrap(XWrapped(meta.wrappedFileKey), with: oldKey, purpose: .fileKey)
                meta.wrappedFileKey = try KeyWrap.wrap(fileKey, with: newKey, purpose: .fileKey).combined
                if let paired = meta.wrappedPairedKey {
                    let pairedKey = try KeyWrap.unwrap(XWrapped(paired), with: oldKey, purpose: .fileKey)
                    meta.wrappedPairedKey = try KeyWrap.wrap(pairedKey, with: newKey, purpose: .fileKey).combined
                }
                let sealed = try MetaBox.seal(json: meta, key: newKey, context: Contexts.itemMeta)
                try db.execute(
                    sql: "UPDATE item SET rollId = ?, encryptedMeta = ?, updatedAt = ?, syncState = CASE WHEN syncState = ? THEN syncState ELSE ? END WHERE id = ?",
                    arguments: [destination, sealed, now, SyncState.remoteOnly.rawValue, state.rawValue, frame.id]
                )
            }
        }
        onChange?(.itemsSaved(frames.map(\.id)))
    }

    /// Custom order: positions follow `orderedIds`.
    public func reorder(_ orderedIds: [String]) throws {
        try database.writer.write { db in
            for (index, id) in orderedIds.enumerated() {
                try db.execute(sql: "UPDATE item SET position = ?, updatedAt = ? WHERE id = ?", arguments: [Double(index + 1), now, id])
            }
        }
        onChange?(.itemsSaved(orderedIds))
    }

    // MARK: Fixer tray

    /// Moves frames to the fixer tray. They stay 30 days.
    public func delete(_ ids: [String]) throws {
        guard !ids.isEmpty else { return }
        try database.writer.write { db in
            try ItemRecord.filter(ids.contains(Column("id"))).updateAll(db, Column("deletedAt").set(to: now), Column("updatedAt").set(to: now))
        }
        onChange?(.itemsSaved(ids))
    }

    public func restore(_ ids: [String]) throws {
        try database.writer.write { db in
            try ItemRecord.filter(ids.contains(Column("id"))).updateAll(db, Column("deletedAt").set(to: nil), Column("updatedAt").set(to: now))
        }
        onChange?(.itemsSaved(ids))
    }

    /// Erases frames for good: files, rows, and (through a tombstone) the iCloud copy.
    public func eraseNow(_ ids: [String]) throws {
        let records = try database.writer.read { try ItemRecord.filter(ids.contains(Column("id"))).fetchAll($0) }
        let frames = decode(records)
        try database.writer.write { db in
            try ItemRecord.filter(ids.contains(Column("id"))).deleteAll(db)
            try insertTombstones(db, recordNames: records.map(\.id))
        }
        for record in records {
            files.remove(vaultId: vaultId, ref: record.fileRef)
            if let thumb = record.thumbRef { files.remove(vaultId: vaultId, ref: thumb) }
        }
        for frame in frames {
            if let paired = frame.meta.pairedFileRef { files.remove(vaultId: vaultId, ref: paired) }
        }
        onChange?(.recordsDeleted(records.map(\.id)))
    }

    public func emptyFixerTray() throws {
        let ids = try database.writer.read { db in
            try String.fetchAll(db, ItemRecord.select(Column("id")).filter(Column("vaultId") == vaultId && Column("deletedAt") != nil))
        }
        try eraseNow(ids)
    }

    /// Erases frames that have been in the fixer tray longer than 30 days.
    @discardableResult
    public func purgeExpired() throws -> Int {
        let cutoff = now.addingTimeInterval(-Double(Self.fixerTrayDays) * 86_400)
        let ids = try database.writer.read { db in
            try String.fetchAll(db, ItemRecord.select(Column("id")).filter(Column("vaultId") == vaultId && Column("deletedAt") != nil && Column("deletedAt") < cutoff))
        }
        try eraseNow(ids)
        return ids.count
    }

    private func insertTombstones(_ db: Database, recordNames: [String]) throws {
        guard meta.backupEnabled else { return }
        for name in recordNames {
            try TombstoneRecord(id: SecureRandom.identifier(), vaultId: vaultId, recordName: name, deletedAt: now).insert(db)
        }
    }

    // MARK: File access

    public func fileKey(for frame: Frame) throws -> SymmetricKey {
        guard let metaKey = metaKey(forRoll: frame.rollId) else { throw VaultError.rollLocked }
        return try KeyWrap.unwrap(XWrapped(frame.meta.wrappedFileKey), with: metaKey, purpose: .fileKey)
    }

    public func pairedKey(for frame: Frame) throws -> SymmetricKey? {
        guard let wrapped = frame.meta.wrappedPairedKey else { return nil }
        guard let metaKey = metaKey(forRoll: frame.rollId) else { throw VaultError.rollLocked }
        return try KeyWrap.unwrap(XWrapped(wrapped), with: metaKey, purpose: .fileKey)
    }

    public func isOriginalAvailable(_ frame: Frame) -> Bool {
        files.exists(vaultId: vaultId, ref: frame.fileRef)
    }

    public func thumbnailData(for frame: Frame) throws -> Data? {
        guard let thumbRef = frame.thumbRef, files.exists(vaultId: vaultId, ref: thumbRef) else { return nil }
        return try files.readAll(vaultId: vaultId, ref: thumbRef, key: fileKey(for: frame).derived(info: "thumb"))
    }

    public func reader(for frame: Frame) throws -> ChunkedReader {
        guard isOriginalAvailable(frame) else { throw VaultError.fileMissing }
        return try files.reader(vaultId: vaultId, ref: frame.fileRef, key: fileKey(for: frame))
    }

    public func data(for frame: Frame) throws -> Data {
        try reader(for: frame).readAll()
    }

    /// Decrypts to a temp file that `close()` (on lock) removes.
    public func decryptToTemp(_ frame: Frame) throws -> URL {
        guard isOriginalAvailable(frame) else { throw VaultError.fileMissing }
        return try files.decryptToTemp(vaultId: vaultId, ref: frame.fileRef, key: fileKey(for: frame), filename: frame.meta.originalFilename)
    }

    public func decryptPairedToTemp(_ frame: Frame) throws -> URL? {
        guard let ref = frame.meta.pairedFileRef, let key = try pairedKey(for: frame) else { return nil }
        let name = ((frame.meta.originalFilename as NSString).deletingPathExtension) + ".MOV"
        return try files.decryptToTemp(vaultId: vaultId, ref: ref, key: key, filename: name)
    }
}

// Notes, integrity checks and storage housekeeping.
public extension VaultSession {
    // MARK: Notes

    @discardableResult
    public func addNote(title: String, body: String, rollId: String? = nil) throws -> Frame {
        var input = NewFrame(kind: .note, source: .data(Data(body.utf8)), originalFilename: title.isEmpty ? "Note" : title, uti: "public.utf8-plain-text")
        input.rollId = rollId
        let frame = try add(input)
        return try update(frame.id) { meta in
            meta.name = title
            meta.notePreview = Self.preview(body)
        } ?? frame
    }

    public func noteBody(_ frame: Frame) throws -> String {
        // Lenient on purpose: a stray invalid byte must not make a whole note unreadable.
        // swiftlint:disable:next optional_data_string_conversion
        String(decoding: try data(for: frame), as: UTF8.self)
    }

    /// Saves a note. Files are immutable: a new file is written and verified, then the old one goes.
    public func saveNote(_ frameId: String, title: String, body: String) throws {
        guard let frame = try frame(id: frameId) else { return }
        let key = try fileKey(for: frame)
        let stored = try files.storeData(Data(body.utf8), vaultId: vaultId, key: key)
        let oldRef = frame.fileRef
        guard let metaKey = metaKey(forRoll: frame.rollId) else { throw VaultError.rollLocked }
        var meta = frame.meta
        meta.name = title
        meta.notePreview = Self.preview(body)
        var times = FieldMerge.stamp(old: frame.meta, new: meta, times: frame.meta.fieldTimes, now: now)
        times[FieldMerge.fileStamp] = now // a new file, even if the text happens to match
        meta.fieldTimes = times
        let sealed = try MetaBox.seal(json: meta, key: metaKey, context: Contexts.itemMeta)
        try database.writer.write { db in
            try db.execute(
                sql: "UPDATE item SET fileRef = ?, byteSize = ?, encryptedMeta = ?, updatedAt = ?, syncState = ? WHERE id = ?",
                arguments: [stored.ref, stored.size, sealed, now, (self.meta.backupEnabled ? SyncState.pending : SyncState.notBackedUp).rawValue, frameId]
            )
        }
        files.remove(vaultId: vaultId, ref: oldRef)
        onChange?(.itemsSaved([frameId]))
    }

    static func preview(_ body: String) -> String {
        String(body.trimmingCharacters(in: .whitespacesAndNewlines).prefix(140))
    }

    // MARK: Integrity

    public struct DamagedFrame: Sendable, Equatable {
        public var frameId: String
        public var reason: String
    }

    /// Quick check: each frame's file exists (or is waiting in iCloud).
    public func quickCheck() throws -> [DamagedFrame] {
        try frames(includeDeleted: true).compactMap { frame in
            if frame.syncState == .remoteOnly { return nil }
            return isOriginalAvailable(frame) ? nil : DamagedFrame(frameId: frame.id, reason: AppText.string("File missing"))
        }
    }

    /// Full check: every GCM tag of every file. Reports progress 0…1.
    public func fullCheck(progress: ((Double) -> Void)? = nil) throws -> [DamagedFrame] {
        let all = try frames(includeDeleted: true)
        var damaged: [DamagedFrame] = []
        for (index, frame) in all.enumerated() {
            progress?(Double(index) / Double(max(all.count, 1)))
            if frame.syncState == .remoteOnly { continue }
            do {
                let key = try fileKey(for: frame)
                try files.verify(vaultId: vaultId, ref: frame.fileRef, key: key)
                if let thumb = frame.thumbRef, files.exists(vaultId: vaultId, ref: thumb) {
                    try files.verify(vaultId: vaultId, ref: thumb, key: key.derived(info: "thumb"))
                }
            } catch VaultError.rollLocked {
                continue
            } catch {
                damaged.append(DamagedFrame(frameId: frame.id, reason: isOriginalAvailable(frame) ? AppText.string("Damaged") : AppText.string("File missing")))
            }
        }
        progress?(1)
        return damaged
    }

    // MARK: Storage

    public var bytesOnDevice: Int { files.bytesUsed(vaultId: vaultId) }

    /// Removes downloaded originals that are safely sealed in iCloud. Thumbnails stay.
    public func removeDownloadedOriginals() throws -> Int {
        let sealed = try frames(includeDeleted: false).filter { $0.syncState == .sealed && $0.kind != .note }
        for frame in sealed {
            files.remove(vaultId: vaultId, ref: frame.fileRef)
            if let paired = frame.meta.pairedFileRef { files.remove(vaultId: vaultId, ref: paired) }
        }
        try database.writer.write { db in
            try ItemRecord.filter(sealed.map(\.id).contains(Column("id"))).updateAll(db, Column("syncState").set(to: SyncState.remoteOnly.rawValue))
        }
        return sealed.count
    }

    /// Records a sync outcome without touching `updatedAt`.
    public func setSyncState(_ ids: [String], _ state: SyncState) throws {
        try database.writer.write { db in
            try ItemRecord.filter(ids.contains(Column("id"))).updateAll(db, Column("syncState").set(to: state.rawValue))
        }
    }
}

private func XWrapped(_ data: Data) throws -> WrappedKey {
    guard let wrapped = WrappedKey(combined: data) else { throw VaultCryptoError.unwrapFailed }
    return wrapped
}
