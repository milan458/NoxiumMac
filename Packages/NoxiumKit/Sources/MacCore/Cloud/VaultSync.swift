import Foundation
import GRDB
import VaultCrypto
import VaultStore

/// Keeps one vault the same on this Mac and in the person's own iCloud.
///
/// Sending and downloading only touch encrypted data, so they carry on after the vault is locked. Taking
/// in changes from another Mac waits until it's open, because merging two edits needs the key.
///
/// What was changed here is found by comparing each row's time with the last one agreed with iCloud, so
/// nothing is missed if the app quits at any point.
public final class VaultSync: @unchecked Sendable {
    public struct Waiting: Sendable, Equatable {
        public var toSend = 0
        public var toDownload = 0
        public var toDelete = 0
        /// Files this Mac should have but doesn't, so they can't be sent.
        public var missing = 0
        public init() {}
    }

    public let vaultId: String
    let zone: String
    let manager: VaultManager
    let state: CloudState
    let cloud: CloudDatabase
    var partSize = CloudFormat.partSize
    /// Items whose files or details changed here because of another Mac.
    public var onArrival: (@Sendable () -> Void)?
    public var onProgress: (@Sendable (Waiting) -> Void)?

    private let lock = NSLock()
    private var first: String?
    private var database: any DatabaseWriter { manager.database.writer }
    private var files: FileStore { manager.files }

    public init(vault: VaultRecord, manager: VaultManager, state: CloudState, cloud: CloudDatabase) {
        vaultId = vault.id
        zone = vault.cloudZoneName
        self.manager = manager
        self.state = state
        self.cloud = cloud
    }

    /// Downloads this item before the others.
    public func want(_ itemId: String) { lock.lock(); first = itemId; lock.unlock() }

    /// One full round. `session` returns nil once the vault is locked.
    public func run(session: @escaping @Sendable () -> VaultSession?) async throws {
        guard let known = try state.zone(zone) else { throw CloudError.copyGone }
        guard try await cloud.account() == known.account else { throw CloudError.differentAccount }
        do {
            try FileManager.default.createDirectory(at: state.workFolder, withIntermediateDirectories: true)
            if let session = session() { try await pull(session) }
            for _ in 0..<5 {
                if try await push(session()) { break }
                // Someone else got there first. Take their change, merge, and send again.
                guard let session = session() else { break }
                try await pull(session)
            }
            try await download()
            report()
        } catch CloudError.zoneGone {
            throw CloudError.copyGone
        }
    }

    /// Stops cleanly if the vault was erased or its iCloud was turned off part way through.
    private func check() throws {
        try Task.checkCancellation()
        guard try state.zone(zone) != nil, try database.read({ try VaultRecord.exists($0, key: vaultId) }) else { throw CancellationError() }
    }

    // MARK: Counting

    public func waiting() throws -> Waiting {
        var result = Waiting()
        result.toDelete = try tombstones().count
        let known = try state.known(zone)
        let rows = try itemRows()
        for row in rows {
            if row.syncState == .remoteOnly { result.toDownload += 1 }
            if isChanged(row.updatedAt, known[row.id]) {
                if row.syncState != .remoteOnly, !files.exists(vaultId: vaultId, ref: row.fileRef) { result.missing += 1 } else { result.toSend += 1 }
            }
        }
        return result
    }

    private func report() { if let onProgress, let waiting = try? waiting() { onProgress(waiting) } }

    private func itemRows() throws -> [ItemRecord] {
        try database.read { try ItemRecord.filter(Column("vaultId") == vaultId).order(Column("position").desc).fetchAll($0) }
    }

    private func isChanged(_ updated: Date, _ known: CloudState.Known?) -> Bool { known.map { $0.updated != updated.milliseconds } ?? true }

    // MARK: Taking changes in

    func pull(_ session: VaultSession) async throws {
        try check()
        // Anything a previous round didn't finish merging.
        _ = try session.mergeRemoteChanges()
        guard let start = try state.zone(zone) else { return }
        var token = start.token
        var records: [String: CloudRecord] = [:]
        var deleted = Set<String>()
        var isWhole = token == nil
        while true {
            do {
                let page = try await cloud.changes(in: zone, since: token)
                for record in page.records { records[record.name] = record; deleted.remove(record.name) }
                for name in page.deleted { records[name] = nil; deleted.insert(name) }
                token = page.token
                if !page.hasMore { break }
            } catch CloudError.tokenExpired {
                guard token != nil else { throw CloudError.tokenExpired }
                token = nil
                records = [:]
                deleted = []
                isWhole = true
            }
        }
        try check()
        let vault = records[CloudFormat.vaultName]
        // A copy that was deleted and made again isn't the one this Mac joined.
        if deleted.contains(CloudFormat.vaultName) || (isWhole && vault == nil && start.system != nil) { throw CloudError.copyGone }
        if let vault, vault.text("copyId") != start.copyId { throw CloudError.copyGone }
        if let vault { try takeVault(vault, session) }
        let touched = try take(Array(records.values), deleted: deleted, isWhole: isWhole)
        let merged = try session.mergeRemoteChanges()
        try state.update(zone) { $0.token = token }
        if touched || merged > 0 { onArrival?() }
    }

    private func takeVault(_ record: CloudRecord, _ session: VaultSession) throws {
        guard let known = try state.zone(zone), record.change != known.change else { return }
        guard let local = try database.read({ try VaultRecord.fetchOne($0, key: vaultId) }) else { return }
        guard let remote = try CloudFormat.localVault(record, zone: zone), CloudFormat.isGenuine(record, remote, key: session.vaultKeyForKeychain) else {
            // Not written by anyone holding this vault's key. Keep ours, and send it again.
            try state.update(zone) { $0.system = record.system; $0.change = record.change; $0.baseUpdated = nil }
            return
        }
        let base = known.base.flatMap { try? JSONDecoder().decode(VaultRecord.self, from: $0) }
        var result = remote
        if known.baseUpdated != local.updatedAt.milliseconds, local.updatedAt.milliseconds != remote.updatedAt.milliseconds {
            let isNewer = local.updatedAt > remote.updatedAt
            /// The side that changed it wins, or the later one if both did.
            func keepsLocal<T: Equatable>(_ field: (VaultRecord) -> T) -> Bool {
                guard let base else { return isNewer }
                return field(local) != field(base) && (field(remote) == field(base) || isNewer)
            }
            if keepsLocal({ $0.patternWrap }) { result.wrappedVaultKey = local.wrappedVaultKey; result.wrapNonce = local.wrapNonce }
            if keepsLocal({ $0.passphraseWrap }) { result.altWrappedVaultKey = local.altWrappedVaultKey; result.altWrapNonce = local.altWrapNonce }
            if keepsLocal({ $0.encryptedMeta }) { result.encryptedMeta = local.encryptedMeta }
            result.updatedAt = Date(timeIntervalSince1970: Double(max(manager.now().milliseconds, max(local.updatedAt, remote.updatedAt).milliseconds + 1)) / 1000)
        }
        try session.replaceRecord(result)
        try state.update(zone) {
            $0.base = try? JSONEncoder().encode(remote)
            $0.baseUpdated = remote.updatedAt.milliseconds
            $0.system = record.system
            $0.change = record.change
        }
    }

    /// Puts what changed elsewhere into the database. Returns whether anything here changed.
    private func take(_ records: [CloudRecord], deleted: Set<String>, isWhole: Bool) throws -> Bool {
        var known = try state.known(zone)
        let albums = records.filter { $0.type == CloudFormat.album && known[$0.name].flatMap(\.change) != $0.change }
        let items = records.filter { $0.type == CloudFormat.item && known[$0.name].flatMap(\.change) != $0.change }
        var gone = deleted.filter { known[$0] != nil }
        if isWhole {
            let present = Set(records.map(\.name))
            gone.formUnion(known.values.filter { $0.system != nil && !present.contains($0.name) }.map(\.name))
        }
        guard !albums.isEmpty || !items.isEmpty || !gone.isEmpty else { return false }
        let now = manager.now()
        var forgotten: [String] = []

        try database.write { db in
            let erasedHere = Set(try String.fetchAll(db, sql: "SELECT recordName FROM tombstone WHERE vaultId = ?", arguments: [vaultId]))
            var parents: [String: String?] = [:]
            for record in albums where !erasedHere.contains(record.name) {
                let remote = try CloudFormat.localAlbum(record, vaultId: vaultId)
                var row = remote
                row.parentRollId = nil
                parents[row.id] = remote.parentRollId
                var parked: (Data, Date)?
                if let local = try RollRecord.fetchOne(db, key: row.id), isChanged(local.updatedAt, known[row.id]), !Self.same(local, remote) {
                    let base = CloudState.decode(known[row.id]?.base)
                    let isNewer = local.updatedAt > remote.updatedAt
                    let parent: String? = Self.pick(local.parentRollId, remote.parentRollId, base.map(\.container), isNewer)
                    parents.updateValue(parent, forKey: row.id)
                    row.position = Self.pick(local.position, remote.position, base?.position, isNewer)
                    row.encryptedMeta = local.encryptedMeta
                    row.updatedAt = Self.after(local.updatedAt, remote.updatedAt, now)
                    if local.encryptedMeta != remote.encryptedMeta { parked = (remote.encryptedMeta, remote.updatedAt) }
                }
                try row.save(db)
                if let parked { try db.execute(sql: "UPDATE roll SET remoteMeta = ?, remoteUpdatedAt = ? WHERE id = ?", arguments: [parked.0, parked.1, row.id]) }
                known[row.id] = CloudState.Known(zone: zone, name: row.id, isItem: false, updated: remote.updatedAt.milliseconds, system: record.system, change: record.change,
                                                 base: CloudState.encode(.init(container: remote.parentRollId, position: remote.position)))
            }
            // Parents once every album is in, because they arrive in any order.
            for (id, parent) in parents {
                guard let parent, try RollRecord.exists(db, key: parent) else { continue }
                try db.execute(sql: "UPDATE roll SET parentRollId = ? WHERE id = ?", arguments: [parent, id])
            }
            try Self.breakLoops(db, vaultId: vaultId, now: now)

            for record in items where !erasedHere.contains(record.name) {
                let (remote, remoteFiles) = try CloudFormat.localItem(record, vaultId: vaultId)
                var row = remote
                var parked = false
                if let local = try ItemRecord.fetchOne(db, key: row.id) {
                    if isChanged(local.updatedAt, known[row.id]), !Self.same(local, remote) {
                        let base = CloudState.decode(known[row.id]?.base)
                        let isNewer = local.updatedAt > remote.updatedAt
                        row = local
                        row.rollId = Self.pick(local.rollId, remote.rollId, base.map(\.container), isNewer)
                        row.position = Self.pick(local.position, remote.position, base?.position, isNewer)
                        let deletedAt: Int64? = Self.pick(local.deletedAt?.milliseconds, remote.deletedAt?.milliseconds, base.map(\.deletedAt), isNewer)
                        row.deletedAt = deletedAt.map { Date(timeIntervalSince1970: Double($0) / 1000) }
                        row.updatedAt = Self.after(local.updatedAt, remote.updatedAt, now)
                        parked = local.encryptedMeta != remote.encryptedMeta || local.fileRef != remote.fileRef
                    } else {
                        // A file that was replaced stays on disk until the next launch, in case the new one never arrives.
                        row.syncState = local.fileRef == remote.fileRef && local.thumbRef == remote.thumbRef ? local.syncState : .remoteOnly
                    }
                }
                if let album = row.rollId, try !RollRecord.exists(db, key: album) { row.rollId = nil }
                try row.save(db)
                if parked {
                    try db.execute(sql: "UPDATE item SET remoteMeta = ?, remoteFileRef = ?, remoteThumbRef = ?, remoteByteSize = ?, remoteUpdatedAt = ? WHERE id = ?",
                                   arguments: [remote.encryptedMeta, remote.fileRef, remote.thumbRef, remote.byteSize, remote.updatedAt, row.id])
                }
                known[row.id] = CloudState.Known(zone: zone, name: row.id, isItem: true, updated: remote.updatedAt.milliseconds, system: record.system, change: record.change,
                                                 base: CloudState.encode(.init(container: remote.rollId, position: remote.position, deletedAt: remote.deletedAt?.milliseconds, files: remoteFiles)))
            }

            for name in gone {
                guard let was = known[name] else { continue }
                if !was.isItem {
                    try RollRecord.deleteOne(db, key: name)
                } else if let local = try ItemRecord.fetchOne(db, key: name) {
                    if !files.exists(vaultId: vaultId, ref: local.fileRef) {
                        // Deleted for good elsewhere before this Mac had the file.
                        try ItemRecord.deleteOne(db, key: name)
                    } else if isChanged(local.updatedAt, was) {
                        // Edited here since. Keep it, and send it again in full.
                    } else {
                        // Never erase on another Mac's word: it goes to Recently Deleted, and isn't sent back.
                        try db.execute(sql: "UPDATE item SET deletedAt = COALESCE(deletedAt, ?), syncState = ? WHERE id = ?", arguments: [now, SyncState.sealed.rawValue, name])
                        known[name]?.system = nil
                        known[name]?.change = nil
                        known[name]?.base = nil
                        continue
                    }
                }
                forgotten.append(name)
            }
        }
        let changed = Set(albums.map(\.name) + items.map(\.name)).union(gone).subtracting(forgotten)
        try state.db.write { db in
            for name in changed { try known[name]?.save(db) }
            for name in forgotten { try db.execute(sql: "DELETE FROM known WHERE zone = ? AND name = ?", arguments: [zone, name]) }
        }
        return true
    }

    /// `base` is the last agreed value, or nil when there wasn't one.
    private static func pick<T: Equatable>(_ local: T, _ remote: T, _ base: T?, _ localIsNewer: Bool) -> T {
        guard let base else { return localIsNewer ? local : remote }
        if local == base { return remote }
        if remote == base { return local }
        return localIsNewer ? local : remote
    }

    /// Now, but always later than both sides, so the merged version counts as a new change.
    private static func after(_ a: Date, _ b: Date, _ now: Date) -> Date {
        Date(timeIntervalSince1970: Double(max(now.milliseconds, max(a.milliseconds, b.milliseconds) + 1)) / 1000)
    }

    private static func same(_ a: RollRecord, _ b: RollRecord) -> Bool {
        a.encryptedMeta == b.encryptedMeta && a.position == b.position && a.parentRollId == b.parentRollId && a.updatedAt.milliseconds == b.updatedAt.milliseconds
    }

    private static func same(_ a: ItemRecord, _ b: ItemRecord) -> Bool {
        a.encryptedMeta == b.encryptedMeta && a.position == b.position && a.rollId == b.rollId && a.fileRef == b.fileRef
            && a.deletedAt?.milliseconds == b.deletedAt?.milliseconds && a.updatedAt.milliseconds == b.updatedAt.milliseconds
    }

    /// Two Macs can each move an album into the other's. Nothing would show either one, so one comes out.
    private static func breakLoops(_ db: Database, vaultId: String, now: Date) throws {
        let rows = try RollRecord.filter(Column("vaultId") == vaultId).fetchAll(db)
        var parents: [String: String] = [:]
        for row in rows { parents[row.id] = row.parentRollId }
        for id in rows.map(\.id).sorted() {
            var seen: Set<String> = [id]
            var cursor = parents[id]
            while let current = cursor, seen.insert(current).inserted { cursor = parents[current] }
            guard cursor == id else { continue }
            parents[id] = nil
            let updated = rows.first { $0.id == id }?.updatedAt ?? now
            try db.execute(sql: "UPDATE roll SET parentRollId = NULL, updatedAt = ? WHERE id = ?", arguments: [after(updated, updated, now), id])
        }
    }

    // MARK: Sending

    /// Returns false when another Mac changed something first.
    func push(_ session: VaultSession?) async throws -> Bool {
        try check()
        var isClean = true
        if let session, try await !pushVault(session) { isClean = false }
        if try await !pushAlbums() { isClean = false }
        if try await !pushItems() { isClean = false }
        try await pushDeletions()
        return isClean
    }

    private func pushVault(_ session: VaultSession) async throws -> Bool {
        guard let known = try state.zone(zone), let local = try localVault(), known.baseUpdated != local.updatedAt.milliseconds else { return true }
        let salt = try manager.ensureDevice().salt
        let record = try CloudFormat.vaultRecord(local, copyId: known.copyId, deviceSalt: salt, key: session.vaultKeyForKeychain, system: known.system)
        guard case .saved(let system, let change)? = try await cloud.save([record], in: zone)[record.name] else { return false }
        try state.update(zone) {
            $0.base = try? JSONEncoder().encode(local)
            $0.baseUpdated = local.updatedAt.milliseconds
            $0.system = system
            $0.change = change
        }
        return true
    }

    private func localVault() throws -> VaultRecord? { try database.read { try VaultRecord.fetchOne($0, key: vaultId) } }

    private func pushAlbums() async throws -> Bool {
        let known = try state.known(zone)
        let rows = try albumRows().filter { isChanged($0.updatedAt, known[$0.id]) }
        var isClean = true
        for chunk in rows.chunks(of: 100) {
            try check()
            let results = try await cloud.save(chunk.map { CloudFormat.albumRecord($0, system: known[$0.id]?.system) }, in: zone)
            let saved = chunk.compactMap { row -> CloudState.Known? in
                guard case .saved(let system, let change)? = results[row.id] else { return nil }
                return CloudState.Known(zone: zone, name: row.id, isItem: false, updated: row.updatedAt.milliseconds, system: system, change: change,
                                        base: CloudState.encode(.init(container: row.parentRollId, position: row.position)))
            }
            try remember(saved)
            if saved.count < chunk.count { isClean = false }
        }
        return isClean
    }

    private func albumRows() throws -> [RollRecord] {
        try database.read { try RollRecord.fetchAll($0, sql: "SELECT * FROM roll WHERE vaultId = ? AND remoteMeta IS NULL", arguments: [vaultId]) }
    }

    private func remember(_ known: [CloudState.Known]) throws { try state.db.write { db in for one in known { try one.save(db) } } }

    private func pushItems() async throws -> Bool {
        let known = try state.known(zone)
        let changed = try itemRows().filter { isChanged($0.updatedAt, known[$0.id]) }
        var isClean = true
        for chunk in changed.chunks(of: 25) {
            try check()
            // Files first, so an item only appears elsewhere once all of it is there.
            var plans: [String: ItemFiles] = [:]
            for row in chunk {
                guard let plan = plan(for: row, known[row.id]) else { continue }
                plans[row.id] = plan
            }
            try await sendParts(chunk.compactMap { row in
                guard let plan = plans[row.id], CloudState.decode(known[row.id]?.base)?.files != plan || known[row.id]?.system == nil else { return nil }
                return (row.id, plan)
            })
            // Read again: something may have been edited or erased while its file was going up.
            let rows = try unparkedItems(chunk.map(\.id)).filter { plans[$0.id]?.fileRef == $0.fileRef }
            let results = try await cloud.save(rows.compactMap { row in plans[row.id].map { CloudFormat.itemRecord(row, files: $0, system: known[row.id]?.system) } }, in: zone)
            var saved: [CloudState.Known] = []
            var replaced: [String] = []
            for row in rows {
                guard case .saved(let system, let change)? = results[row.id], let plan = plans[row.id] else { isClean = false; continue }
                if let old = CloudState.decode(known[row.id]?.base)?.files, old.fileRef != plan.fileRef { replaced += old.partNames.filter { !plan.partNames.contains($0) } }
                saved.append(CloudState.Known(zone: zone, name: row.id, isItem: true, updated: row.updatedAt.milliseconds, system: system, change: change,
                                              base: CloudState.encode(.init(container: row.rollId, position: row.position, deletedAt: row.deletedAt?.milliseconds, files: plan))))
            }
            try finishSending(saved, rows)
            for names in replaced.chunks(of: 200) { try await cloud.delete(names, in: zone) }
            report()
        }
        return isClean
    }

    private func unparkedItems(_ ids: [String]) throws -> [ItemRecord] {
        try database.read { try ItemRecord.filter(ids.contains(Column("id"))).filter(sql: "remoteMeta IS NULL").fetchAll($0) }
    }

    private func finishSending(_ saved: [CloudState.Known], _ rows: [ItemRecord]) throws {
        try remember(saved)
        try state.db.write { db in for one in saved { try db.execute(sql: "DELETE FROM part WHERE zone = ? AND item = ?", arguments: [zone, one.name]) } }
        try database.write { db in
            for one in saved {
                guard let row = try ItemRecord.fetchOne(db, key: one.name), row.updatedAt.milliseconds == one.updated, row.syncState != .remoteOnly else { continue }
                try db.execute(sql: "UPDATE item SET syncState = ? WHERE id = ?", arguments: [SyncState.sealed.rawValue, one.name])
            }
        }
    }

    /// The files to send for an item, or nil when this Mac doesn't have them.
    private func plan(for row: ItemRecord, _ known: CloudState.Known?) -> ItemFiles? {
        if known?.system != nil, let files = CloudState.decode(known?.base)?.files, files.fileRef == row.fileRef { return files }
        func size(_ ref: String) -> Int? { (try? files.url(vaultId: vaultId, ref: ref)).flatMap(VaultBackup.fileSize) }
        guard let bytes = size(row.fileRef) else { return nil }
        return ItemFiles(fileRef: row.fileRef, fileBytes: bytes, thumbRef: row.thumbRef, thumbBytes: row.thumbRef.flatMap(size) ?? 0,
                         pairedBytes: size(VaultSession.pairedRef(for: row.fileRef)) ?? 0, partSize: partSize)
    }

    private func sendParts(_ items: [(String, ItemFiles)]) async throws {
        let sent = try sentParts()
        var batch: [(CloudRecord, String)] = []
        var bytes = 0
        for (item, plan) in items {
            for file in plan.all {
                for part in 0..<file.parts where !sent.contains(file.name(part)) {
                    let length = min(file.partSize, file.bytes - part * file.partSize)
                    batch.append((CloudRecord(type: CloudFormat.part, name: file.name(part), fields: ["bytes": .int(length)], file: try piece(part, of: file, length: length)), item))
                    bytes += length
                    if batch.count >= 40 || bytes >= partSize { try await send(batch); batch = []; bytes = 0 }
                }
            }
        }
        if !batch.isEmpty { try await send(batch) }
    }

    private func sentParts() throws -> Set<String> {
        try state.db.read { Set(try String.fetchAll($0, sql: "SELECT name FROM part WHERE zone = ?", arguments: [zone])) }
    }

    private func send(_ batch: [(CloudRecord, String)]) async throws {
        try check()
        defer { for (record, _) in batch { if let url = record.file, url.path.hasPrefix(state.workFolder.path) { try? FileManager.default.removeItem(at: url) } } }
        // A conflict means it's already there, and a part never changes.
        _ = try await cloud.save(batch.map(\.0), in: zone)
        try noteSent(batch.map { ($0.0.name, $0.1) })
    }

    private func noteSent(_ parts: [(String, String)]) throws {
        try state.db.write { db in for (name, item) in parts { try CloudState.Part(zone: zone, name: name, item: item).save(db) } }
    }

    /// The file itself when it fits in one part, or a copy of just that piece.
    private func piece(_ part: Int, of file: ItemFiles.File, length: Int) throws -> URL {
        let source = try files.url(vaultId: vaultId, ref: file.ref)
        guard VaultBackup.fileSize(source) == file.bytes else { throw VaultError.fileMissing }
        if file.parts == 1 { return source }
        let handle = try FileHandle(forReadingFrom: source)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(part) * UInt64(file.partSize))
        guard let data = try handle.read(upToCount: length), data.count == length else { throw VaultError.fileMissing }
        let url = state.workFolder.appendingPathComponent("out-" + file.name(part))
        try data.write(to: url)
        return url
    }

    /// Items and albums erased for good here, and pieces of items that were erased before they finished.
    private func pushDeletions() async throws {
        let known = try state.known(zone)
        for chunk in try tombstones().chunks(of: 50) {
            try check()
            let parts = try chunk.flatMap { name in (CloudState.decode(known[name]?.base)?.files?.partNames ?? []) + (try unfinishedParts(of: name)) }
            // Items before their files, so another Mac never sees an item without them.
            try await cloud.delete(chunk, in: zone)
            for names in Array(Set(parts)).chunks(of: 200) { try await cloud.delete(names, in: zone) }
            try finishDeleting(chunk)
        }
    }

    private func finishDeleting(_ names: [String]) throws {
        try state.db.write { db in
            for name in names {
                try db.execute(sql: "DELETE FROM known WHERE zone = ? AND name = ?", arguments: [zone, name])
                try db.execute(sql: "DELETE FROM part WHERE zone = ? AND item = ?", arguments: [zone, name])
            }
        }
        try database.write { db in
            for name in names { try db.execute(sql: "DELETE FROM tombstone WHERE vaultId = ? AND recordName = ?", arguments: [vaultId, name]) }
        }
    }

    private func tombstones() throws -> [String] {
        try database.read { try String.fetchAll($0, sql: "SELECT DISTINCT recordName FROM tombstone WHERE vaultId = ?", arguments: [vaultId]) }
    }

    private func unfinishedParts(of item: String) throws -> [String] {
        try state.db.read { try String.fetchAll($0, sql: "SELECT name FROM part WHERE zone = ? AND item = ?", arguments: [zone, item]) }
    }

    // MARK: Downloading

    func download() async throws {
        let known = try state.known(zone)
        let rows = try itemRows().filter { $0.syncState == .remoteOnly }
        guard !rows.isEmpty else { return }
        let wanted = rows.compactMap { row -> (String, ItemFiles)? in
            guard let files = CloudState.decode(known[row.id]?.base)?.files, files.fileRef == row.fileRef else { return nil }
            return (row.id, files)
        }
        // Every thumbnail first, so the whole library can be browsed while the rest arrives.
        try await fetch(wanted.compactMap { id, files in files.thumb.map { (id, $0) } })
        var left = wanted
        while !left.isEmpty {
            let next = takeFirst().flatMap { id in left.firstIndex { $0.0 == id } } ?? 0
            var group = [left.remove(at: next)]
            // Small ones share a request.
            while let more = left.first, group.count < 20, (group + [more]).reduce(0, { $0 + $1.1.fileBytes + $1.1.pairedBytes }) <= partSize { group.append(left.removeFirst()) }
            try await fetch(group.flatMap { id, files in files.all.map { (id, $0) } })
            try finishDownloading(group)
            report()
        }
    }

    private func takeFirst() -> String? { lock.lock(); defer { first = nil; lock.unlock() }; return first }

    private func fetch(_ wanted: [(String, ItemFiles.File)]) async throws {
        let missing = wanted.map(\.1).filter { !files.exists(vaultId: vaultId, ref: $0.ref) }
        for chunk in missing.filter({ $0.parts == 1 }).chunks(of: 30) {
            try check()
            let folder = try newFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            let records = try await cloud.records(chunk.map { $0.name(0) }, in: zone, filesTo: folder)
            for file in chunk {
                guard let url = records.first(where: { $0.name == file.name(0) })?.file else { continue }
                try adopt(url, as: file)
            }
            onArrival?()
        }
        for file in missing where file.parts > 1 { try await fetchLarge(file) }
    }

    /// Joins the pieces in order. A half-finished file is picked up again where it stopped.
    private func fetchLarge(_ file: ItemFiles.File) async throws {
        let partial = state.workFolder.appendingPathComponent("in-" + file.ref)
        let have = VaultBackup.fileSize(partial) ?? 0
        var part = have / file.partSize
        if have % file.partSize != 0 || have > file.bytes { try? FileManager.default.removeItem(at: partial); part = 0 }
        if !FileManager.default.fileExists(atPath: partial.path) { try Data().write(to: partial); part = 0 }
        while part < file.parts {
            try check()
            let folder = try newFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            guard let url = try await cloud.records([file.name(part)], in: zone, filesTo: folder).first?.file else { return }
            guard VaultBackup.fileSize(url) == min(file.partSize, file.bytes - part * file.partSize) else { throw CloudError.other("A file in iCloud is incomplete.") }
            let handle = try FileHandle(forWritingTo: partial)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(contentsOf: url))
            try handle.close()
            part += 1
        }
        try adopt(partial, as: file)
        try? FileManager.default.removeItem(at: partial)
    }

    private func newFolder() throws -> URL {
        let url = state.workFolder.appendingPathComponent(SecureRandom.identifier(), isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// The encryption itself is checked when the file is opened, and by "Check this vault".
    private func adopt(_ url: URL, as file: ItemFiles.File) throws {
        guard VaultBackup.fileSize(url) == file.bytes else { throw CloudError.other("A file in iCloud is incomplete.") }
        try check()
        try files.adoptUnverified(at: url, vaultId: vaultId, ref: file.ref)
        // Erased in the moment between the two.
        if (try? check()) == nil { files.remove(vaultId: vaultId, ref: file.ref); throw CancellationError() }
    }

    private func finishDownloading(_ group: [(String, ItemFiles)]) throws {
        let known = try state.known(zone)
        try database.write { db in
            for (id, plan) in group where plan.all.allSatisfy({ files.exists(vaultId: vaultId, ref: $0.ref) }) {
                guard let row = try ItemRecord.fetchOne(db, key: id), row.fileRef == plan.fileRef else { continue }
                let done: SyncState = isChanged(row.updatedAt, known[id]) ? .pending : .sealed
                try db.execute(sql: "UPDATE item SET syncState = ? WHERE id = ?", arguments: [done.rawValue, id])
            }
        }
        onArrival?()
    }
}

extension Array {
    func chunks(of size: Int) -> [[Element]] { stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) } }
}
