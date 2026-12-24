#if canImport(CloudKit)
import CloudKit
import CryptoKit
import Foundation

/// The person's own private iCloud database, in the Mac app's own container.
public final class CloudKitDatabase: CloudDatabase {
    public static let container = "iCloud.com.milansharma.noxium.mac"

    private let container: CKContainer
    private var database: CKDatabase { container.privateCloudDatabase }

    /// Only call when the app is signed for this container, or CloudKit stops the app.
    public init() { container = CKContainer(identifier: Self.container) }

    public func account() async throws -> String {
        try await translating {
            switch try await container.accountStatus() {
            case .available: break
            case .noAccount: throw CloudError.noAccount
            case .restricted: throw CloudError.restricted
            default: throw CloudError.busy
            }
            // Hashed: it's only ever compared with an earlier one.
            let id = try await container.userRecordID().recordName
            return SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
        }
    }

    public func zones() async throws -> [String] {
        try await translating { try await database.allRecordZones().map(\.zoneID.zoneName) }
    }

    public func createZone(_ zone: String) async throws {
        try await translating { _ = try await database.save(CKRecordZone(zoneID: Self.id(zone))) }
    }

    public func deleteZone(_ zone: String) async throws {
        do {
            try await translating { _ = try await database.deleteRecordZone(withID: Self.id(zone)) }
        } catch CloudError.zoneGone {}
    }

    public func changes(in zone: String, since token: Data?) async throws -> CloudChanges {
        try await translating {
            let start = try token.flatMap { try NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: $0) }
            let result = try await database.recordZoneChanges(inZoneWith: Self.id(zone), since: start, desiredKeys: Self.detailKeys)
            // One record that can't be read stops here, so the place in the list isn't moved past it.
            let records = try result.modificationResultsByID.values.map { try Self.record(from: $0.get().record) }
            return CloudChanges(records: records, deleted: result.deletions.map(\.recordID.recordName),
                                token: try NSKeyedArchiver.archivedData(withRootObject: result.changeToken, requiringSecureCoding: true), hasMore: result.moreComing)
        }
    }

    public func records(_ names: [String], in zone: String, filesTo folder: URL) async throws -> [CloudRecord] {
        try await translating {
            let results = try await database.records(for: names.map { CKRecord.ID(recordName: $0, zoneID: Self.id(zone)) })
            return try results.values.compactMap { result in
                let found: CKRecord
                do { found = try result.get() } catch let error as CKError where error.code == .unknownItem { return nil }
                var record = Self.record(from: found)
                if let source = (found[Self.fileKey] as? CKAsset)?.fileURL {
                    // CloudKit deletes its copy when it likes.
                    let url = folder.appendingPathComponent(found.recordID.recordName)
                    try? FileManager.default.removeItem(at: url)
                    try FileManager.default.copyItem(at: source, to: url)
                    record.file = url
                }
                return record
            }
        }
    }

    public func save(_ records: [CloudRecord], in zone: String) async throws -> [String: CloudSave] {
        guard !records.isEmpty else { return [:] }
        return try await translating {
            let results = try await database.modifyRecords(saving: records.map { Self.ckRecord(from: $0, zone: Self.id(zone)) }, deleting: [], savePolicy: .ifServerRecordUnchanged, atomically: false).saveResults
            var saved: [String: CloudSave] = [:]
            for (id, result) in results {
                do {
                    let record = try result.get()
                    saved[id.recordName] = .saved(system: Self.system(of: record), change: record.recordChangeTag ?? "")
                } catch let error as CKError where error.code == .serverRecordChanged || error.code == .unknownItem {
                    saved[id.recordName] = .conflict
                }
            }
            return saved
        }
    }

    public func delete(_ names: [String], in zone: String) async throws {
        guard !names.isEmpty else { return }
        try await translating {
            let results = try await database.modifyRecords(saving: [], deleting: names.map { CKRecord.ID(recordName: $0, zoneID: Self.id(zone)) }, atomically: false).deleteResults
            for result in results.values {
                do { try result.get() } catch let error as CKError where error.code == .unknownItem {}
            }
        }
    }

    // MARK: Converting

    static let fileKey = "file"
    /// Every field but the file, so listing changes doesn't download anything.
    static let detailKeys = ["wrapped", "nonce", "altWrapped", "altNonce", "kdf", "meta", "proof", "copyId", "version", "updatedAt", "position", "parent",
                             "kind", "album", "deletedAt", "fileRef", "fileBytes", "thumbRef", "thumbBytes", "pairedBytes", "partSize", "byteSize"]
    private static let doubles: Set<String> = ["position"]

    static func id(_ zone: String) -> CKRecordZone.ID { CKRecordZone.ID(zoneName: zone, ownerName: CKCurrentUserDefaultName) }

    static func system(of record: CKRecord) -> Data {
        let coder = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: coder)
        coder.finishEncoding()
        return coder.encodedData
    }

    static func ckRecord(from record: CloudRecord, zone: CKRecordZone.ID) -> CKRecord {
        var result: CKRecord?
        if let system = record.system, let coder = try? NSKeyedUnarchiver(forReadingFrom: system) {
            coder.requiresSecureCoding = true
            result = CKRecord(coder: coder)
            coder.finishDecoding()
        }
        let ck = result ?? CKRecord(recordType: record.type, recordID: CKRecord.ID(recordName: record.name, zoneID: zone))
        // Only changed fields are sent, and a record read back from its system fields starts empty, so say what is now blank.
        if record.type != CloudFormat.part {
            for key in blankable[record.type] ?? [] where record.fields[key] == nil { ck[key] = nil }
        }
        for (key, value) in record.fields {
            switch value {
            case .data(let data): ck[key] = data as NSData
            case .text(let text): ck[key] = text as NSString
            case .int(let int): ck[key] = NSNumber(value: Int64(int))
            case .double(let double): ck[key] = NSNumber(value: double)
            case .date(let date): ck[key] = date as NSDate
            }
        }
        if let file = record.file { ck[fileKey] = CKAsset(fileURL: file) }
        return ck
    }

    private static let blankable = [CloudFormat.vault: ["altWrapped", "altNonce"], CloudFormat.album: ["parent"], CloudFormat.item: ["album", "deletedAt", "thumbRef"]]

    static func record(from ck: CKRecord) -> CloudRecord {
        var fields: [String: CloudValue] = [:]
        for key in ck.allKeys() where key != fileKey {
            switch ck[key] {
            case let data as Data: fields[key] = .data(data)
            case let text as String: fields[key] = .text(text)
            case let date as Date: fields[key] = .date(date)
            // iCloud gives whole numbers and decimals back as the same kind of object.
            case let number as NSNumber: fields[key] = doubles.contains(key) ? .double(number.doubleValue) : .int(number.intValue)
            default: break
            }
        }
        return CloudRecord(type: ck.recordType, name: ck.recordID.recordName, fields: fields, system: system(of: ck), change: ck.recordChangeTag)
    }

    // MARK: Errors

    private func translating<T>(_ work: () async throws -> T) async throws -> T {
        do { return try await work() } catch let error as CKError { throw Self.translate(error) }
    }

    static func translate(_ error: CKError) -> Error {
        switch error.code {
        case .notAuthenticated: return CloudError.noAccount
        case .managedAccountRestricted: return CloudError.restricted
        case .networkFailure, .networkUnavailable: return CloudError.offline
        case .serviceUnavailable, .requestRateLimited, .zoneBusy, .accountTemporarilyUnavailable, .serverResponseLost: return CloudError.busy
        case .quotaExceeded: return CloudError.full
        case .zoneNotFound, .userDeletedZone: return CloudError.zoneGone
        case .changeTokenExpired: return CloudError.tokenExpired
        case .operationCancelled: return CancellationError()
        case .partialFailure:
            let inner = (error.partialErrorsByItemID ?? [:]).values.compactMap { $0 as? CKError }.first { $0.code != .batchRequestFailed }
            return inner.map(translate) ?? CloudError.other(error.localizedDescription)
        default: return CloudError.other(error.localizedDescription)
        }
    }
}
#endif
