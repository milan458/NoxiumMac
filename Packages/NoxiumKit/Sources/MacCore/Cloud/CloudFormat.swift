import CryptoKit
import Foundation
import VaultCrypto
import VaultStore

/// How a vault is laid out in iCloud: one zone per vault, holding four record types.
///
/// | Type  | Name             | Holds                                                       |
/// |-------|------------------|-------------------------------------------------------------|
/// | Vault | `vault`          | the wrapped vault key and encrypted settings                |
/// | Album | the album's ID   | encrypted name, parent, position                            |
/// | Item  | the item's ID    | encrypted details, and the names and sizes of its files     |
/// | Part  | `<file ID>-<n>`  | a piece of an encrypted file                                |
///
/// Names, dates, places and contents are encrypted before they leave the Mac. What iCloud can see is
/// random IDs, sizes, times of change and whether an item is a photo, video or file.
/// Never change a field that has shipped. Add a new one, or raise `version`.
enum CloudFormat {
    static let version = 1
    static let vault = "Vault", album = "Album", item = "Item", part = "Part"
    static let vaultName = "vault"
    static let proofContext = "noxium.cloud-vault.v1"
    /// Under iCloud's limit for one file, and small enough that a dropped connection loses little.
    static let partSize = 40 * 1024 * 1024

    static func zone(_ record: VaultRecord) -> String { record.cloudZoneName }
    static func vaultId(_ zone: String) -> String? { zone.hasPrefix("z") && zone.count > 1 ? String(zone.dropFirst()) : nil }

    // MARK: Vault

    /// Sealed with the vault key, so nobody without it can swap in keys that lock the owner out.
    private struct Proof: Codable, Equatable {
        var wrapped: Data
        var nonce: Data
        var altWrapped: Data?
        var altNonce: Data?
        var kdf: Data
    }

    private static func proof(_ record: VaultRecord) -> Proof {
        Proof(wrapped: record.wrappedVaultKey, nonce: record.wrapNonce, altWrapped: record.altWrappedVaultKey, altNonce: record.altWrapNonce, kdf: record.kdfParams)
    }

    static func vaultRecord(_ local: VaultRecord, copyId: String, deviceSalt: Data, key: SymmetricKey, system: Data?) throws -> CloudRecord {
        var record = local
        // Spelled out, because another Mac has a salt of its own.
        var params = local.params
        if params.salt == nil { params.salt = deviceSalt; record.kdfParams = params.encoded() }
        var fields: [String: CloudValue] = [
            "wrapped": .data(record.wrappedVaultKey), "nonce": .data(record.wrapNonce), "kdf": .data(record.kdfParams),
            "meta": .data(record.encryptedMeta), "updatedAt": .date(record.updatedAt), "copyId": .text(copyId), "version": .int(version),
            "proof": .data(try MetaBox.seal(json: proof(record), key: key, context: proofContext)),
        ]
        if let wrapped = record.altWrappedVaultKey, let nonce = record.altWrapNonce {
            fields["altWrapped"] = .data(wrapped)
            fields["altNonce"] = .data(nonce)
        }
        return CloudRecord(type: vault, name: vaultName, fields: fields, system: system)
    }

    static func localVault(_ record: CloudRecord, zone: String) throws -> VaultRecord? {
        guard (record.int("version") ?? 1) <= version else { throw CloudError.newerVersion }
        guard let id = vaultId(zone), let wrapped = record.data("wrapped"), let nonce = record.data("nonce"), let kdf = record.data("kdf"),
              let params = KDFParams.decode(kdf), params.salt != nil, let meta = record.data("meta"), let updated = record.date("updatedAt") else { return nil }
        return VaultRecord(id: id, wrappedVaultKey: wrapped, wrapNonce: nonce, kdfParams: kdf, encryptedMeta: meta, cloudZoneName: zone, updatedAt: updated,
                           altWrappedVaultKey: record.data("altWrapped"), altWrapNonce: record.data("altNonce"))
    }

    static func isGenuine(_ record: CloudRecord, _ local: VaultRecord, key: SymmetricKey) -> Bool {
        guard let sealed = record.data("proof"), let found = try? MetaBox.open(Proof.self, from: sealed, key: key, context: proofContext) else { return false }
        return found == proof(local)
    }

    // MARK: Albums and items

    static func albumRecord(_ roll: RollRecord, system: Data?) -> CloudRecord {
        var fields: [String: CloudValue] = ["meta": .data(roll.encryptedMeta), "position": .double(roll.position), "updatedAt": .date(roll.updatedAt)]
        fields["parent"] = roll.parentRollId.map { .text($0) }
        return CloudRecord(type: album, name: roll.id, fields: fields, system: system)
    }

    static func localAlbum(_ record: CloudRecord, vaultId: String) throws -> RollRecord {
        guard let meta = record.data("meta"), let updated = record.date("updatedAt") else { throw CloudError.newerVersion }
        return RollRecord(id: record.name, vaultId: vaultId, parentRollId: record.text("parent"), encryptedMeta: meta, position: record.double("position") ?? 0, updatedAt: updated)
    }

    static func itemRecord(_ row: ItemRecord, files: ItemFiles, system: Data?) -> CloudRecord {
        var fields: [String: CloudValue] = [
            "kind": .text(row.kind.rawValue), "position": .double(row.position), "meta": .data(row.encryptedMeta), "updatedAt": .date(row.updatedAt),
            "fileRef": .text(files.fileRef), "fileBytes": .int(files.fileBytes), "thumbBytes": .int(files.thumbBytes),
            "pairedBytes": .int(files.pairedBytes), "partSize": .int(files.partSize), "byteSize": .int(row.byteSize),
        ]
        fields["thumbRef"] = files.thumbRef.map { .text($0) }
        fields["album"] = row.rollId.map { .text($0) }
        fields["deletedAt"] = row.deletedAt.map { .date($0) }
        return CloudRecord(type: item, name: row.id, fields: fields, system: system)
    }

    static func localItem(_ record: CloudRecord, vaultId: String) throws -> (ItemRecord, ItemFiles) {
        guard let kind = record.text("kind").flatMap(ItemKind.init(rawValue:)), let meta = record.data("meta"), let updated = record.date("updatedAt"),
              let fileRef = record.text("fileRef"), let fileBytes = record.int("fileBytes"), let partSize = record.int("partSize"), partSize > 0
        else { throw CloudError.newerVersion }
        let files = ItemFiles(fileRef: fileRef, fileBytes: fileBytes, thumbRef: record.text("thumbRef"), thumbBytes: record.int("thumbBytes") ?? 0,
                              pairedBytes: record.int("pairedBytes") ?? 0, partSize: partSize)
        // File names become paths on this Mac, so only ones Noxium could have made are allowed.
        guard ([fileRef] + [files.thumbRef].compactMap { $0 }).allSatisfy(isSafeName) else { throw CloudError.newerVersion }
        let row = ItemRecord(id: record.name, vaultId: vaultId, rollId: record.text("album"), kind: kind, position: record.double("position") ?? 0,
                             deletedAt: record.date("deletedAt"), encryptedMeta: meta, fileRef: fileRef, thumbRef: files.thumbRef,
                             byteSize: record.int("byteSize") ?? fileBytes, syncState: .remoteOnly, updatedAt: updated)
        return (row, files)
    }

    static func isSafeName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 128 && name.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" }
    }
}

/// An item's encrypted files as they are in iCloud.
struct ItemFiles: Codable, Equatable {
    struct File: Equatable {
        var ref: String
        var bytes: Int
        var partSize: Int
        var parts: Int { max(1, (bytes + partSize - 1) / partSize) }
        func name(_ part: Int) -> String { "\(ref)-\(part)" }
        var names: [String] { (0..<parts).map(name) }
    }

    var fileRef: String
    var fileBytes: Int
    var thumbRef: String?
    /// 0 when there is none.
    var thumbBytes: Int
    var pairedBytes: Int
    var partSize: Int

    var thumb: File? { thumbRef.flatMap { thumbBytes > 0 ? File(ref: $0, bytes: thumbBytes, partSize: partSize) : nil } }
    var all: [File] {
        [thumb, File(ref: fileRef, bytes: fileBytes, partSize: partSize),
         pairedBytes > 0 ? File(ref: VaultSession.pairedRef(for: fileRef), bytes: pairedBytes, partSize: partSize) : nil].compactMap { $0 }
    }
    var partNames: [String] { all.flatMap(\.names) }
}

extension Date {
    /// The database keeps milliseconds, so that is how closely two times can be compared.
    var milliseconds: Int64 { Int64((timeIntervalSince1970 * 1000).rounded()) }
}
