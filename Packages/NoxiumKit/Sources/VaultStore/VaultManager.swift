import CryptoKit
import Foundation
import GRDB
import VaultCrypto

public enum VaultError: Error, Equatable, Sendable {
    case patternTooShort
    case patternInUse
    case wrongPattern
    case lockedOut(until: Date)
    case vaultNotFound
    case noDevice
    case passphraseTooShort
    case frameLimitReached(limit: Int)
    case videoLimitReached(limit: Int)
    case rollLocked
    case fileMissing
}

public enum UnlockSecret: Sendable {
    case pattern(BoltPattern)
    case passphrase(String)

    /// The string fed to Argon2id. Prefixes keep the two spaces apart.
    var kdfInput: String {
        switch self {
        case .pattern(let pattern): return pattern.encoded
        case .passphrase(let text): return RecoveryPhrase.kdfInput(text)
        }
    }

    var isPassphrase: Bool { if case .passphrase = self { return true } else { return false } }
}

/// Describes a vault that was erased, so the app can clean up the Keychain and, if asked, iCloud.
public struct ErasedVault: Sendable, Equatable {
    public var vaultId: String
    public var cloudZoneName: String
    public var deleteFromICloud: Bool
}

/// Creates, unlocks and erases vaults. Never lists vaults to the UI.
public final class VaultManager: @unchecked Sendable {
    public let database: AppDatabase
    public let files: FileStore
    public var kdfParams: KDFParams
    public var now: @Sendable () -> Date = { Date() }
    /// Called after a vault has been erased locally (duress, delete).
    public var onVaultErased: (@Sendable (ErasedVault) -> Void)?

    private let lockout: LockoutStore

    public init(database: AppDatabase, files: FileStore, kdfParams: KDFParams = .standard) {
        self.database = database
        self.files = files
        self.kdfParams = kdfParams
        lockout = LockoutStore(database: database)
    }

    // MARK: Device

    public var hasAnyVault: Bool {
        ((try? database.writer.read { try VaultRecord.fetchCount($0) }) ?? 0) > 0
    }

    public func device() throws -> DeviceRecord? {
        try database.writer.read { try DeviceRecord.fetchOne($0) }
    }

    /// The per-install salt, created on first use.
    @discardableResult
    public func ensureDevice() throws -> DeviceRecord {
        if let existing = try device() { return existing }
        let record = DeviceRecord(id: SecureRandom.identifier(), salt: PatternKDF.randomSalt(), kdfParams: kdfParams.encoded(), createdAt: now())
        try database.writer.write { try record.insert($0) }
        return record
    }

    /// Restore: adopt the salt and parameters from the iCloud keyring.
    public func installDevice(salt: Data, params: KDFParams) throws {
        try database.writer.write { db in
            try DeviceRecord.deleteAll(db)
            try DeviceRecord(id: SecureRandom.identifier(), salt: salt, kdfParams: params.encoded(), createdAt: now()).insert(db)
        }
    }

    // MARK: Lockout

    public func lockoutStatus() -> LockoutStatus { lockout.status() }

    /// A wrong pattern somewhere other than the lock screen (restoring from iCloud) counts too.
    @discardableResult
    public func recordFailedAttempt() throws -> LockoutStatus { try lockout.recordFailure(now: now()) }

    // MARK: Create

    /// Creates a vault. Rejects a pattern that already opens a vault on this device.
    public func createVault(pattern: BoltPattern, name: String, role: VaultRole) throws -> VaultSession {
        guard pattern.isComplete else { throw VaultError.patternTooShort }
        let device = try ensureDevice()
        let secret = UnlockSecret.pattern(pattern)
        if try findVault(secret: secret, device: device) != nil { throw VaultError.patternInUse }
        let patternKey = try PatternKDF.deriveKey(secret: secret.kdfInput, salt: device.salt, params: kdfParams)
        let vaultKey = KeyWrap.newKey()
        let wrapped = try KeyWrap.wrap(vaultKey, with: patternKey, purpose: .vaultKey)
        var meta = VaultMeta(name: name, role: role, createdAt: now())
        if role != .main { meta.faceIDEnabled = false }
        let id = SecureRandom.identifier()
        let record = VaultRecord(
            id: id,
            wrappedVaultKey: wrapped.ciphertext,
            wrapNonce: wrapped.nonce,
            kdfParams: kdfParams.encoded(),
            encryptedMeta: try MetaBox.seal(json: meta, key: vaultKey, context: Contexts.vaultMeta),
            cloudZoneName: "z" + id,
            updatedAt: now()
        )
        try database.writer.write { try record.insert($0) }
        _ = try files.folder(forVault: record.id)
        return VaultSession(record: record, key: vaultKey, meta: meta, manager: self)
    }

    /// Adds a vault received from elsewhere (restore, shared vault) whose key is already known.
    public func adoptVault(_ record: VaultRecord, key: SymmetricKey) throws -> VaultSession {
        let meta = try MetaBox.open(VaultMeta.self, from: record.encryptedMeta, key: key, context: Contexts.vaultMeta)
        try database.writer.write { try record.save($0) }
        _ = try files.folder(forVault: record.id)
        return VaultSession(record: record, key: key, meta: meta, manager: self)
    }

    // MARK: Unlock

    /// Derives the key once per parameter set and tries every vault header.
    /// A wrong pattern opens nothing and reveals nothing about how many vaults exist.
    public func unlock(_ secret: UnlockSecret) throws -> VaultSession {
        let current = now()
        if let until = lockout.status().lockedUntil, until > current { throw VaultError.lockedOut(until: until) }
        guard let device = try device() else { throw VaultError.wrongPattern }
        guard let (record, key) = try findVault(secret: secret, device: device) else {
            let status = try lockout.recordFailure(now: current)
            if let until = status.lockedUntil { throw VaultError.lockedOut(until: until) }
            throw VaultError.wrongPattern
        }
        try lockout.reset()
        var session = try openSession(record: record, key: key)
        if session.meta.role == .duress {
            session = try triggerDuress(session)
        }
        return session
    }

    /// Opens a vault from a key held in the Keychain (Face ID). Only the main vault.
    public func unlock(vaultId: String, key: SymmetricKey) throws -> VaultSession {
        guard let record = try database.writer.read({ try VaultRecord.fetchOne($0, key: vaultId) }) else { throw VaultError.vaultNotFound }
        let session = try openSession(record: record, key: key)
        guard session.meta.role == .main else { throw VaultError.wrongPattern }
        try lockout.reset()
        return session
    }

    /// True when the secret opens any vault on this device (used to reject reused patterns).
    public func secretOpensAnyVault(_ secret: UnlockSecret) throws -> Bool {
        guard let device = try device() else { return false }
        return try findVault(secret: secret, device: device) != nil
    }

    func findVault(secret: UnlockSecret, device: DeviceRecord) throws -> (VaultRecord, SymmetricKey)? {
        let records = try database.writer.read { try VaultRecord.fetchAll($0) }
        var derived: [KDFParams: SymmetricKey] = [:]
        var match: (VaultRecord, SymmetricKey)?
        // Try every header, even after a match, so timing doesn't reveal the vault count position.
        for record in records {
            let params = record.params
            let salt = params.salt ?? device.salt
            var lookup = params.withoutSalt()
            lookup.salt = salt
            let wrappingKey: SymmetricKey
            if let cached = derived[lookup] {
                wrappingKey = cached
            } else {
                wrappingKey = try PatternKDF.deriveKey(secret: secret.kdfInput, salt: salt, params: params)
                derived[lookup] = wrappingKey
            }
            guard let wrap = secret.isPassphrase ? record.passphraseWrap : record.patternWrap else { continue }
            if let key = try? KeyWrap.unwrap(wrap, with: wrappingKey, purpose: .vaultKey), match == nil {
                match = (record, key)
            }
        }
        return match
    }

    func openSession(record: VaultRecord, key: SymmetricKey) throws -> VaultSession {
        let meta = try MetaBox.open(VaultMeta.self, from: record.encryptedMeta, key: key, context: Contexts.vaultMeta)
        return VaultSession(record: record, key: key, meta: meta, manager: self)
    }

    // MARK: Pattern and passphrase changes

    /// Rewraps the vault key under a new pattern. Files and file keys are untouched.
    public func changePattern(of session: VaultSession, to pattern: BoltPattern) throws {
        guard pattern.isComplete else { throw VaultError.patternTooShort }
        let device = try ensureDevice()
        if let (other, _) = try findVault(secret: .pattern(pattern), device: device), other.id != session.vaultId {
            throw VaultError.patternInUse
        }
        let params = session.record.params
        let patternKey = try PatternKDF.deriveKey(secret: UnlockSecret.pattern(pattern).kdfInput, salt: params.salt ?? device.salt, params: params)
        let wrapped = try KeyWrap.wrap(session.key, with: patternKey, purpose: .vaultKey)
        try session.updateRecord { record in
            record.wrappedVaultKey = wrapped.ciphertext
            record.wrapNonce = wrapped.nonce
        }
    }

    /// Sets or removes the passphrase alternative (accessibility, spec 3.8).
    public func setPassphrase(of session: VaultSession, to passphrase: String?) throws {
        guard let passphrase else {
            try session.updateRecord { record in
                record.altWrappedVaultKey = nil
                record.altWrapNonce = nil
            }
            return
        }
        guard passphrase.count >= 8 else { throw VaultError.passphraseTooShort }
        let device = try ensureDevice()
        if let (other, _) = try findVault(secret: .passphrase(passphrase), device: device), other.id != session.vaultId {
            throw VaultError.patternInUse
        }
        let params = session.record.params
        let key = try PatternKDF.deriveKey(secret: UnlockSecret.passphrase(passphrase).kdfInput, salt: params.salt ?? device.salt, params: params)
        let wrapped = try KeyWrap.wrap(session.key, with: key, purpose: .vaultKey)
        try session.updateRecord { record in
            record.altWrappedVaultKey = wrapped.ciphertext
            record.altWrapNonce = wrapped.nonce
        }
    }

    // MARK: Erase

    /// Number of vaults other than `vaultId`, for free-tier limits. Never shown as a list.
    public func otherVaultCount(excluding vaultId: String) -> Int {
        (try? database.writer.read { try VaultRecord.filter(Column("id") != vaultId).fetchCount($0) }) ?? 0
    }

    /// Erases one vault: rows, files and folder. Irreversible.
    public func eraseVault(id vaultId: String, deleteFromICloud: Bool) throws {
        var flatRefs: Set<String> = []
        if files.layout == .flat { flatRefs = try fileRefs(vaultId: vaultId) }
        let zone = try database.writer.write { db -> String? in
            let zone = try VaultRecord.fetchOne(db, key: vaultId)?.cloudZoneName
            try ItemRecord.filter(Column("vaultId") == vaultId).deleteAll(db)
            try RollRecord.filter(Column("vaultId") == vaultId).deleteAll(db)
            try TombstoneRecord.filter(Column("vaultId") == vaultId).deleteAll(db)
            try VaultRecord.deleteOne(db, key: vaultId)
            return zone
        }
        try files.removeVaultFolder(vaultId)
        for ref in flatRefs { files.remove(vaultId: vaultId, ref: ref) }
        if let zone { onVaultErased?(ErasedVault(vaultId: vaultId, cloudZoneName: zone, deleteFromICloud: deleteFromICloud)) }
    }

    /// Every file name the database refers to, for one vault or all of them. A Live Photo's video
    /// is always named after its photo, so it's listed whether or not it exists.
    public func fileRefs(vaultId: String? = nil) throws -> Set<String> {
        let items = try database.writer.read { db in
            try vaultId.map { try ItemRecord.filter(Column("vaultId") == $0).fetchAll(db) } ?? ItemRecord.fetchAll(db)
        }
        return Set(items.flatMap { [$0.fileRef, VaultSession.pairedRef(for: $0.fileRef)] + [$0.thumbRef].compactMap { $0 } })
    }

    /// Duress: silently erases every other vault on this device, then the duress vault
    /// becomes an ordinary vault. Afterwards no trace of the others remains on disk or in the database.
    func triggerDuress(_ session: VaultSession) throws -> VaultSession {
        let scope = session.meta.duressScope
        let others = try database.writer.read { try VaultRecord.filter(Column("id") != session.vaultId).fetchAll($0) }
        for other in others {
            try eraseVault(id: other.id, deleteFromICloud: scope == .deviceAndICloud)
        }
        // Stray folders (for example from an interrupted import) go too.
        for folder in files.vaultFolderIds() where folder != session.vaultId {
            try? files.removeVaultFolder(folder)
        }
        files.removeUnreferenced(keeping: try fileRefs())
        try database.writer.write { db in
            try SyncEngineStateRecord.deleteAll(db)
        }
        try database.compact()
        files.clearTemp()
        try session.updateMeta { meta in
            meta.role = .main
            meta.duressScope = .thisDeviceOnly
            meta.faceIDEnabled = false
        }
        return session
    }
}
