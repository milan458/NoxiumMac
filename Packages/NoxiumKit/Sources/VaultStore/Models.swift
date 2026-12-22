import Foundation
import GRDB
import VaultCrypto

// MARK: - Encrypted metadata (never stored in plaintext)

public enum VaultRole: String, Codable, Sendable {
    case main, decoy, duress, shared
}

public enum DuressScope: String, Codable, Sendable, CaseIterable {
    /// Erase the other vaults on this iPhone only. Their iCloud backups stay.
    case thisDeviceOnly
    /// Also delete the other vaults' iCloud backups.
    case deviceAndICloud
}

public enum AutoLock: Int, Codable, Sendable, CaseIterable {
    case immediately = 0
    case oneMinute = 60
    case fiveMinutes = 300

    public var seconds: TimeInterval { TimeInterval(rawValue) }
}

public enum FrameSort: String, Codable, Sendable, CaseIterable {
    case dateTaken, dateAdded, name, size, custom
}

public enum LibraryFilter: String, Codable, Sendable, CaseIterable {
    case all, photos, videos, notes, favourites
}

public struct VaultMeta: Codable, Equatable, Sendable {
    public var name: String
    public var role: VaultRole
    public var duressScope: DuressScope
    public var faceIDEnabled: Bool
    public var autoLock: AutoLock
    public var sort: FrameSort
    public var filter: LibraryFilter
    public var coverItemId: String?
    public var createdAt: Date
    public var backupEnabled: Bool
    public var wifiOnlyVideos: Bool
    public var lockWhenFaceDown: Bool
    public var askToDeleteOriginals: Bool
    public var sharingDisabled: Bool
    public var gridColumns: Int
    public var layout: LibraryLayout
    /// 2 once the library has moved to day cards. Vaults saved before that were on film strips
    /// by default; they move to day cards once, and a later choice of film strips is kept.
    public var layoutVersion: Int

    /// Spec name for the duress flag.
    public var isDuress: Bool { role == .duress }

    public init(name: String, role: VaultRole, createdAt: Date = Date()) {
        self.name = name
        self.role = role
        duressScope = .thisDeviceOnly
        faceIDEnabled = false
        autoLock = .immediately
        sort = .dateTaken
        filter = .all
        coverItemId = nil
        self.createdAt = createdAt
        backupEnabled = true
        wifiOnlyVideos = true
        lockWhenFaceDown = false
        askToDeleteOriginals = true
        sharingDisabled = false
        gridColumns = 4
        layout = .grid
        layoutVersion = 2
    }

    // Tolerant decoding: fields added later get defaults, so old vaults keep opening.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let base = VaultMeta(name: try c.decode(String.self, forKey: .name), role: try c.decodeIfPresent(VaultRole.self, forKey: .role) ?? .main)
        self = base
        duressScope = try c.decodeIfPresent(DuressScope.self, forKey: .duressScope) ?? base.duressScope
        faceIDEnabled = try c.decodeIfPresent(Bool.self, forKey: .faceIDEnabled) ?? base.faceIDEnabled
        autoLock = try c.decodeIfPresent(AutoLock.self, forKey: .autoLock) ?? base.autoLock
        sort = try c.decodeIfPresent(FrameSort.self, forKey: .sort) ?? base.sort
        filter = try c.decodeIfPresent(LibraryFilter.self, forKey: .filter) ?? base.filter
        coverItemId = try c.decodeIfPresent(String.self, forKey: .coverItemId)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? base.createdAt
        backupEnabled = try c.decodeIfPresent(Bool.self, forKey: .backupEnabled) ?? base.backupEnabled
        wifiOnlyVideos = try c.decodeIfPresent(Bool.self, forKey: .wifiOnlyVideos) ?? base.wifiOnlyVideos
        lockWhenFaceDown = try c.decodeIfPresent(Bool.self, forKey: .lockWhenFaceDown) ?? base.lockWhenFaceDown
        askToDeleteOriginals = try c.decodeIfPresent(Bool.self, forKey: .askToDeleteOriginals) ?? base.askToDeleteOriginals
        sharingDisabled = try c.decodeIfPresent(Bool.self, forKey: .sharingDisabled) ?? base.sharingDisabled
        gridColumns = try c.decodeIfPresent(Int.self, forKey: .gridColumns) ?? 4 // Vaults saved before the key existed keep the old default.
        layout = try c.decodeIfPresent(LibraryLayout.self, forKey: .layout) ?? base.layout
        layoutVersion = try c.decodeIfPresent(Int.self, forKey: .layoutVersion) ?? 1
        if layoutVersion < 2 {
            if layout == .filmStrip { layout = .grid }
            layoutVersion = 2
        }
    }
}

public enum LibraryLayout: String, Codable, Sendable, CaseIterable {
    case filmStrip, grid, list
}

public enum RollColour: String, Codable, Sendable, CaseIterable {
    case safelight, amber, ok, slate, violet, sky
}

public struct RollMeta: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var colour: RollColour
    public var coverItemId: String?
    public var hasOwnPattern: Bool
    /// Roll key wrapped by the roll's own pattern key, when `hasOwnPattern`.
    public var ownWrappedKey: Data?
    /// The roll key wrapped by the vault key is never stored: that would defeat the roll lock.
    public var createdAt: Date
    /// When each field last changed, for per-field merging across devices.
    public var fieldTimes: [String: Date]?

    public init(name: String, colour: RollColour = .amber, createdAt: Date = Date()) {
        self.name = name
        self.colour = colour
        coverItemId = nil
        hasOwnPattern = false
        ownWrappedKey = nil
        self.createdAt = createdAt
    }
}

public enum ItemKind: String, Codable, Sendable, CaseIterable, DatabaseValueConvertible {
    case photo, video, note, livePhoto, document
}

public struct GeoPoint: Codable, Equatable, Hashable, Sendable {
    public var latitude: Double
    public var longitude: Double
    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }
}

public struct ItemMeta: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var originalFilename: String
    public var uti: String
    public var width: Int?
    public var height: Int?
    public var duration: Double?
    public var captureDate: Date?
    public var importDate: Date
    public var location: GeoPoint?
    public var rotation: Int
    public var isFavourite: Bool
    public var resumePosition: Double?
    public var wrappedFileKey: Data
    public var notePreview: String?
    /// Live Photos: the paired video file and its key.
    public var pairedFileRef: String?
    public var wrappedPairedKey: Data?
    /// Local identifier of the source asset in Photos, kept so originals can be deleted after import.
    public var sourceAssetId: String?
    /// When each field last changed, for per-field merging across devices.
    public var fieldTimes: [String: Date]?

    public init(name: String, originalFilename: String, uti: String, importDate: Date = Date(), wrappedFileKey: Data) {
        self.name = name
        self.originalFilename = originalFilename
        self.uti = uti
        self.importDate = importDate
        self.wrappedFileKey = wrappedFileKey
        rotation = 0
        isFavourite = false
    }
}

// MARK: - Database records

public struct DeviceRecord: Codable, FetchableRecord, PersistableRecord, Sendable {
    public static let databaseTableName = "device"
    public var id: String
    public var salt: Data
    public var kdfParams: Data
    public var createdAt: Date
}

public struct VaultRecord: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable {
    public static let databaseTableName = "vault"
    public var id: String
    public var wrappedVaultKey: Data
    public var wrapNonce: Data
    public var kdfParams: Data
    public var encryptedMeta: Data
    public var cloudZoneName: String
    public var updatedAt: Date
    // v2: passphrase alternative (spec 3.8), wrapped exactly like the pattern.
    public var altWrappedVaultKey: Data?
    public var altWrapNonce: Data?
    // v3
    public var cloudScope: String = "private"
    public var cloudZoneOwner: String?

    public init(
        id: String,
        wrappedVaultKey: Data,
        wrapNonce: Data,
        kdfParams: Data,
        encryptedMeta: Data,
        cloudZoneName: String,
        updatedAt: Date,
        altWrappedVaultKey: Data? = nil,
        altWrapNonce: Data? = nil,
        cloudScope: String = "private",
        cloudZoneOwner: String? = nil
    ) {
        self.id = id
        self.wrappedVaultKey = wrappedVaultKey
        self.wrapNonce = wrapNonce
        self.kdfParams = kdfParams
        self.encryptedMeta = encryptedMeta
        self.cloudZoneName = cloudZoneName
        self.updatedAt = updatedAt
        self.altWrappedVaultKey = altWrappedVaultKey
        self.altWrapNonce = altWrapNonce
        self.cloudScope = cloudScope
        self.cloudZoneOwner = cloudZoneOwner
    }

    public var isShared: Bool { cloudScope == "shared" }

    public var patternWrap: WrappedKey { WrappedKey(nonce: wrapNonce, ciphertext: wrappedVaultKey) }
    public var passphraseWrap: WrappedKey? {
        guard let altWrappedVaultKey, let altWrapNonce else { return nil }
        return WrappedKey(nonce: altWrapNonce, ciphertext: altWrappedVaultKey)
    }
    public var params: KDFParams { KDFParams.decode(kdfParams) ?? .standard }
}

public struct RollRecord: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable {
    public static let databaseTableName = "roll"
    public var id: String
    public var vaultId: String
    public var parentRollId: String?
    public var encryptedMeta: Data
    public var position: Double
    public var updatedAt: Date

    public init(id: String, vaultId: String, parentRollId: String?, encryptedMeta: Data, position: Double, updatedAt: Date) {
        self.id = id
        self.vaultId = vaultId
        self.parentRollId = parentRollId
        self.encryptedMeta = encryptedMeta
        self.position = position
        self.updatedAt = updatedAt
    }
}

public enum SyncState: Int, Codable, Sendable, DatabaseValueConvertible {
    /// Local change not yet in iCloud.
    case pending = 0
    /// Sealed: in iCloud and unchanged since.
    case sealed = 1
    case failed = 2
    /// Metadata restored from iCloud; the original isn't downloaded yet.
    case remoteOnly = 3
    /// Backup is off for this vault.
    case notBackedUp = 4
}

public struct ItemRecord: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable {
    public static let databaseTableName = "item"
    public var id: String
    public var vaultId: String
    public var rollId: String?
    public var kind: ItemKind
    public var position: Double
    public var deletedAt: Date?
    public var encryptedMeta: Data
    public var fileRef: String
    public var thumbRef: String?
    public var byteSize: Int
    public var syncState: SyncState
    public var updatedAt: Date

    public init(id: String, vaultId: String, rollId: String?, kind: ItemKind, position: Double, deletedAt: Date?, encryptedMeta: Data, fileRef: String, thumbRef: String?, byteSize: Int, syncState: SyncState, updatedAt: Date) {
        self.id = id
        self.vaultId = vaultId
        self.rollId = rollId
        self.kind = kind
        self.position = position
        self.deletedAt = deletedAt
        self.encryptedMeta = encryptedMeta
        self.fileRef = fileRef
        self.thumbRef = thumbRef
        self.byteSize = byteSize
        self.syncState = syncState
        self.updatedAt = updatedAt
    }
}

public struct TombstoneRecord: Codable, FetchableRecord, PersistableRecord, Sendable {
    public static let databaseTableName = "tombstone"
    public var id: String
    public var vaultId: String
    public var recordName: String
    public var deletedAt: Date
}

public struct FailedLoginRecord: Codable, FetchableRecord, PersistableRecord, Sendable {
    public static let databaseTableName = "failedLogin"
    public var id: Int = 1
    public var count: Int
    public var lockedUntil: Date?
}

/// Serialized CKSyncEngine state, one row per engine (private / shared database).
public struct SyncEngineStateRecord: Codable, FetchableRecord, PersistableRecord, Sendable {
    public static let databaseTableName = "syncEngineState"
    public var id: String
    public var data: Data
    public init(id: String, data: Data) {
        self.id = id
        self.data = data
    }
}

/// Last-known CloudKit system fields (change tag) of a record.
public struct RecordSystemFieldsRecord: Codable, FetchableRecord, PersistableRecord, Sendable {
    public static let databaseTableName = "recordSystemFields"
    public var zoneName: String
    public var recordName: String
    public var data: Data
    public var assetRef: String?
    public init(zoneName: String, recordName: String, data: Data, assetRef: String? = nil) {
        self.zoneName = zoneName
        self.recordName = recordName
        self.data = data
        self.assetRef = assetRef
    }
}

// MARK: - Decrypted in-memory models

public struct Frame: Identifiable, Hashable, Sendable {
    public var id: String
    public var vaultId: String
    public var rollId: String?
    public var kind: ItemKind
    public var position: Double
    public var deletedAt: Date?
    public var fileRef: String
    public var thumbRef: String?
    public var byteSize: Int
    public var syncState: SyncState
    public var updatedAt: Date
    public var meta: ItemMeta

    public var sortDate: Date { meta.captureDate ?? meta.importDate }
    public var isVideo: Bool { kind == .video }
    public var isNote: Bool { kind == .note }
    public var isDeleted: Bool { deletedAt != nil }
}

public struct Roll: Identifiable, Hashable, Sendable {
    public var id: String
    public var vaultId: String
    public var parentRollId: String?
    public var position: Double
    public var updatedAt: Date
    public var meta: RollMeta
    /// True while a roll with its own pattern hasn't been opened in this session.
    public var isLocked: Bool
}

public enum Contexts {
    public static let vaultMeta = "darkroom.vault-meta.v1"
    public static let rollMeta = "darkroom.roll-meta.v1"
    public static let itemMeta = "darkroom.item-meta.v1"
}
