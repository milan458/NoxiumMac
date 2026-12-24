import CryptoKit
import Foundation
import GRDB
import VaultCrypto
import VaultStore

/// Turning iCloud on and off for a vault, and opening a vault that is only in iCloud.
public final class CloudVaults: @unchecked Sendable {
    let cloud: CloudDatabase
    let state: CloudState

    public init(cloud: CloudDatabase, state: CloudState) {
        self.cloud = cloud
        self.state = state
    }

    public func sync(for vault: VaultRecord, manager: VaultManager) -> VaultSync {
        VaultSync(vault: vault, manager: manager, state: state, cloud: cloud)
    }

    /// Vaults with something left to send or download, whether or not they're open.
    public func unfinished(in manager: VaultManager, state: CloudState) -> [VaultRecord] {
        let all = (try? manager.database.writer.read { try VaultRecord.fetchAll($0) }) ?? []
        return all.filter { vault in
            guard state.isSyncing(vault), let waiting = try? sync(for: vault, manager: manager).waiting() else { return false }
            return waiting.toSend + waiting.toDownload + waiting.toDelete > 0
        }
    }

    // MARK: On and off

    /// The only place an iCloud copy is ever made.
    public func turnOn(_ session: VaultSession, manager: VaultManager) async throws {
        let account = try await cloud.account()
        try await deleteWaitingCopies()
        let zone = session.record.cloudZoneName
        guard try !isDoomed(zone) else { throw CloudError.differentAccount }
        try await cloud.createZone(zone)
        // iCloud was on before and its copy was kept: join it instead of starting another.
        var copyId = SecureRandom.identifier()
        if let existing = try await header(in: zone), let remote = try CloudFormat.localVault(existing, zone: zone),
           CloudFormat.isGenuine(existing, remote, key: session.vaultKeyForKeychain), let id = existing.text("copyId") {
            copyId = id
        }
        try begin(CloudState.Zone(zone: zone, account: account, copyId: copyId))
        try session.updateMeta { $0.backupEnabled = true }
        try setSyncState(manager, session.vaultId, from: [.notBackedUp], to: .pending)
    }

    /// Stops syncing here. The iCloud copy stays unless `deletingCopy` is set.
    public func turnOff(_ session: VaultSession, manager: VaultManager, deletingCopy: Bool) throws {
        // Some files may only be in iCloud.
        guard try stillDownloading(manager, session.vaultId) == 0 else { throw CloudError.stillDownloading }
        try leave(session, manager: manager, deletingCopy: deletingCopy)
    }

    /// After the iCloud copy turned out to be deleted: keeps what is on this Mac.
    public func copyIsGone(_ session: VaultSession, manager: VaultManager) throws { try leave(session, manager: manager, deletingCopy: false) }

    private func leave(_ session: VaultSession, manager: VaultManager, deletingCopy: Bool) throws {
        try state.forget(zone: session.record.cloudZoneName, deletingCopy: deletingCopy)
        try session.updateMeta { $0.backupEnabled = false }
        try setSyncState(manager, session.vaultId, from: [.pending, .sealed, .failed], to: .notBackedUp)
        try manager.database.writer.write { try $0.execute(sql: "DELETE FROM tombstone WHERE vaultId = ?", arguments: [session.vaultId]) }
    }

    /// After a vault was erased from this Mac.
    public func erased(_ vault: ErasedVault) {
        try? state.forget(zone: vault.cloudZoneName, deletingCopy: vault.deleteFromICloud)
    }

    private func begin(_ zone: CloudState.Zone) throws {
        try state.forget(zone: zone.zone)
        try state.db.write { try zone.insert($0) }
    }

    private func setSyncState(_ manager: VaultManager, _ vaultId: String, from: [SyncState], to: SyncState) throws {
        try manager.database.writer.write { db in
            for old in from { try db.execute(sql: "UPDATE item SET syncState = ? WHERE vaultId = ? AND syncState = ?", arguments: [to.rawValue, vaultId, old.rawValue]) }
        }
    }

    private func stillDownloading(_ manager: VaultManager, _ vaultId: String) throws -> Int {
        try manager.database.writer.read { try ItemRecord.filter(Column("vaultId") == vaultId && Column("syncState") == SyncState.remoteOnly.rawValue).fetchCount($0) }
    }

    // MARK: Deleting copies

    private func isDoomed(_ zone: String) throws -> Bool { try state.db.read { try CloudState.Doomed.exists($0, key: zone) } }
    private func doomed() throws -> [CloudState.Doomed] { try state.db.read { try CloudState.Doomed.fetchAll($0) } }
    private func spare(_ zone: String) throws { _ = try state.db.write { try CloudState.Doomed.deleteOne($0, key: zone) } }

    public var hasCopiesToDelete: Bool { ((try? doomed()) ?? []).isEmpty == false }

    /// Deletes iCloud copies that were asked for, now or while offline.
    public func deleteWaitingCopies() async throws {
        let waiting = try doomed()
        guard !waiting.isEmpty else { return }
        let account = try await cloud.account()
        for copy in waiting where copy.account == account {
            try await cloud.deleteZone(copy.zone)
            try spare(copy.zone)
        }
    }

    // MARK: Opening a vault from iCloud

    private func header(in zone: String) async throws -> CloudRecord? {
        try FileManager.default.createDirectory(at: state.workFolder, withIntermediateDirectories: true)
        return try await cloud.records([CloudFormat.vaultName], in: zone, filesTo: state.workFolder).first
    }

    /// Whether there is anything in iCloud to open. Never says how many.
    public func hasAny() async throws -> Bool { try await cloud.zones().contains { CloudFormat.vaultId($0) != nil } }

    /// Tries a pattern or recovery phrase on every vault in iCloud. If one opens, it's added to this Mac
    /// (or, when it's here already, its new pattern is), and `manager.unlock` will then open it.
    /// Returns false when nothing opened. Counting wrong tries is up to the caller.
    public func bring(_ secret: UnlockSecret, to manager: VaultManager) async throws -> Bool {
        let account = try await cloud.account()
        var headers: [(String, CloudRecord)] = []
        for zone in try await cloud.zones() where CloudFormat.vaultId(zone) != nil {
            guard try !isDoomed(zone) else { continue }
            do { if let record = try await header(in: zone) { headers.append((zone, record)) } } catch CloudError.zoneGone { continue }
        }
        return try adopt(headers, secret, account, manager)
    }

    private func adopt(_ headers: [(String, CloudRecord)], _ secret: UnlockSecret, _ account: String, _ manager: VaultManager) throws -> Bool {
        let input: String
        let isPhrase: Bool
        switch secret {
        case .pattern(let pattern): input = pattern.encoded; isPhrase = false
        case .passphrase(let text): input = RecoveryPhrase.kdfInput(text); isPhrase = true
        }
        var derived: [KDFParams: SymmetricKey] = [:]
        var found: (VaultRecord, SymmetricKey, CloudRecord)?
        var isNewer = false
        for (zone, record) in headers {
            let vault: VaultRecord
            do {
                guard let read = try CloudFormat.localVault(record, zone: zone) else { continue }
                vault = read
            } catch { isNewer = true; continue }
            let params = vault.params
            // Limits, so a damaged record can't tie up the Mac.
            guard let salt = params.salt, params.memLimit <= 512 * 1024 * 1024, params.opsLimit <= 16 else { continue }
            let key: SymmetricKey
            if let done = derived[params] { key = done } else { key = try PatternKDF.deriveKey(secret: input, salt: salt, params: params); derived[params] = key }
            guard found == nil, let wrap = isPhrase ? vault.passphraseWrap : vault.patternWrap, let vaultKey = try? KeyWrap.unwrap(wrap, with: key, purpose: .vaultKey),
                  CloudFormat.isGenuine(record, vault, key: vaultKey) else { continue }
            found = (vault, vaultKey, record)
        }
        guard let (vault, key, record) = found, let copyId = record.text("copyId") else {
            if isNewer { throw CloudError.newerVersion }
            return false
        }
        if let local = try manager.database.writer.read({ try VaultRecord.fetchOne($0, key: vault.id) }) {
            // Here already, with a pattern since changed on another Mac. Only if this Mac still syncs that copy.
            guard let zone = try state.zone(local.cloudZoneName), zone.copyId == copyId, zone.account == account else { return false }
            try manager.database.writer.write { db in
                try db.execute(sql: "UPDATE vault SET wrappedVaultKey = ?, wrapNonce = ?, altWrappedVaultKey = ?, altWrapNonce = ?, kdfParams = ? WHERE id = ?",
                               arguments: [vault.wrappedVaultKey, vault.wrapNonce, vault.altWrappedVaultKey, vault.altWrapNonce, vault.kdfParams, vault.id])
            }
            return true
        }
        try manager.ensureDevice()
        try begin(CloudState.Zone(zone: vault.cloudZoneName, account: account, copyId: copyId))
        try manager.adoptVault(vault, key: key).close()
        return true
    }
}
