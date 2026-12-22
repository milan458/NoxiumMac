import Foundation
import GRDB
import VaultCrypto

// Merging versions that arrived from another device while this one had unsynced edits.
public extension VaultSession {
    /// Merges every waiting remote version field by field. Returns how many were merged.
    /// Frames in rolls that are still locked wait until the roll is opened.
    @discardableResult
    func mergeRemoteChanges() throws -> Int {
        struct Waiting: FetchableRecord, Decodable {
            var id: String
            var rollId: String?
            var encryptedMeta: Data
            var fileRef: String
            var thumbRef: String?
            var updatedAt: Date
            var remoteMeta: Data
            var remoteFileRef: String?
            var remoteThumbRef: String?
            var remoteByteSize: Int?
            var remoteUpdatedAt: Date?
        }
        let waiting = try database.writer.read { db in
            try Waiting.fetchAll(db, sql: """
                SELECT id, rollId, encryptedMeta, fileRef, thumbRef, updatedAt,
                       remoteMeta, remoteFileRef, remoteThumbRef, remoteByteSize, remoteUpdatedAt
                FROM item WHERE vaultId = ? AND remoteMeta IS NOT NULL
                """, arguments: [vaultId])
        }
        var merged: [String] = []
        for item in waiting {
            guard let metaKey = metaKey(forRoll: item.rollId),
                  let local = try? MetaBox.open(ItemMeta.self, from: item.encryptedMeta, key: metaKey, context: Contexts.itemMeta),
                  let remote = try? MetaBox.open(ItemMeta.self, from: item.remoteMeta, key: metaKey, context: Contexts.itemMeta),
                  let result = FieldMerge.merge(local: .init(local, times: local.fieldTimes, updated: item.updatedAt),
                                                remote: .init(remote, times: remote.fieldTimes, updated: item.remoteUpdatedAt ?? item.updatedAt))
            else { continue }
            var meta = result.value
            meta.fieldTimes = result.times
            let sealed = try MetaBox.seal(json: meta, key: metaKey, context: Contexts.itemMeta)
            let useRemoteFile = result.remoteFileWins && item.remoteFileRef != nil
            let fileRef = useRemoteFile ? item.remoteFileRef ?? item.fileRef : item.fileRef
            let thumbRef = useRemoteFile ? item.remoteThumbRef : item.thumbRef
            let hasFile = files.exists(vaultId: vaultId, ref: fileRef)
            let state: SyncState = !hasFile ? .remoteOnly : (self.meta.backupEnabled ? .pending : .notBackedUp)
            try database.writer.write { db in
                try db.execute(sql: """
                    UPDATE item SET encryptedMeta = ?, fileRef = ?, thumbRef = ?, byteSize = COALESCE(CASE WHEN ? THEN remoteByteSize END, byteSize),
                        updatedAt = ?, syncState = ?, remoteMeta = NULL, remoteFileRef = NULL, remoteThumbRef = NULL,
                        remoteByteSize = NULL, remoteUpdatedAt = NULL
                    WHERE id = ?
                    """, arguments: [sealed, fileRef, thumbRef, useRemoteFile, now, state.rawValue, item.id])
            }
            // The replaced file goes only after the row points at the one that won.
            if useRemoteFile, fileRef != item.fileRef {
                files.remove(vaultId: vaultId, ref: item.fileRef)
                if let oldThumb = item.thumbRef, oldThumb != thumbRef { files.remove(vaultId: vaultId, ref: oldThumb) }
            } else if let remoteRef = item.remoteFileRef, remoteRef != item.fileRef {
                files.remove(vaultId: vaultId, ref: remoteRef)
                if let remoteThumb = item.remoteThumbRef, remoteThumb != item.thumbRef { files.remove(vaultId: vaultId, ref: remoteThumb) }
            }
            merged.append(item.id)
        }
        let rolls = try mergeRemoteRolls()
        if !merged.isEmpty { onChange?(.itemsSaved(merged)) }
        if !rolls.isEmpty { onChange?(.rollsSaved(rolls)) }
        return merged.count + rolls.count
    }

    private func mergeRemoteRolls() throws -> [String] {
        let rows = try database.writer.read { db in
            try Row.fetchAll(db, sql: "SELECT id, encryptedMeta, updatedAt, remoteMeta, remoteUpdatedAt FROM roll WHERE vaultId = ? AND remoteMeta IS NOT NULL", arguments: [vaultId])
        }
        var merged: [String] = []
        for row in rows {
            let id: String = row["id"]
            let localData: Data = row["encryptedMeta"]
            let remoteData: Data = row["remoteMeta"]
            let localUpdated: Date = row["updatedAt"]
            let remoteUpdated: Date = row["remoteUpdatedAt"] ?? localUpdated
            guard let local = try? MetaBox.open(RollMeta.self, from: localData, key: key, context: Contexts.rollMeta),
                  let remote = try? MetaBox.open(RollMeta.self, from: remoteData, key: key, context: Contexts.rollMeta),
                  let result = FieldMerge.merge(local: .init(local, times: local.fieldTimes, updated: localUpdated),
                                                remote: .init(remote, times: remote.fieldTimes, updated: remoteUpdated))
            else { continue }
            var meta = result.value
            meta.fieldTimes = result.times
            let sealed = try MetaBox.seal(json: meta, key: key, context: Contexts.rollMeta)
            try database.writer.write { db in
                try db.execute(sql: "UPDATE roll SET encryptedMeta = ?, updatedAt = ?, remoteMeta = NULL, remoteUpdatedAt = NULL WHERE id = ?", arguments: [sealed, now, id])
            }
            merged.append(id)
        }
        return merged
    }
}
