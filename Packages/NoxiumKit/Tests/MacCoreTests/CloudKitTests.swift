#if canImport(CloudKit)
import CloudKit
import Foundation
import Testing
@testable import MacCore

@Suite("Turning records into iCloud's own")
struct CloudKitTests {
    private let zone = CloudKitDatabase.id("z123")

    @Test func fieldsComeBackTheSame() throws {
        let fields: [String: CloudValue] = [
            "meta": .data(Data([1, 2, 3])), "kind": .text("photo"), "fileBytes": .int(5_000_000_000), "position": .double(3),
            "updatedAt": .date(Date(timeIntervalSince1970: 1_780_000_000.123)), "album": .text("a"),
        ]
        let ck = CloudKitDatabase.ckRecord(from: CloudRecord(type: "Item", name: "one", fields: fields), zone: zone)
        #expect(ck.recordID.zoneID == zone && ck.recordType == "Item")
        let back = CloudKitDatabase.record(from: ck)
        #expect(back.name == "one" && back.type == "Item")
        for (key, value) in fields { #expect(back.fields[key] == value, "\(key)") }
        #expect(back.fields.count == fields.count)
    }

    @Test func anEmptiedFieldIsSentAsEmpty() throws {
        let first = CloudKitDatabase.ckRecord(from: CloudRecord(type: "Item", name: "one", fields: ["album": .text("a"), "kind": .text("photo")]), zone: zone)
        let next = CloudKitDatabase.ckRecord(from: CloudRecord(type: "Item", name: "one", fields: ["kind": .text("photo")], system: CloudKitDatabase.system(of: first)), zone: zone)
        #expect(next.recordID == first.recordID)
        #expect(next["album"] == nil)
        // CloudKit only sends what it knows was changed.
        #expect(next.changedKeys().contains("album"))
    }

    @Test func filesAreSentButNotListed() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("x".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let ck = CloudKitDatabase.ckRecord(from: CloudRecord(type: "Part", name: "f-0", fields: ["bytes": .int(1)], file: url), zone: zone)
        #expect((ck["file"] as? CKAsset)?.fileURL == url)
        #expect(!CloudKitDatabase.detailKeys.contains("file"))
    }

    @Test func errorsSayWhatHappened() {
        func translated(_ code: CKError.Code) -> CloudError? { CloudKitDatabase.translate(CKError(code)) as? CloudError }
        #expect(translated(.networkUnavailable) == .offline)
        #expect(translated(.quotaExceeded) == .full)
        #expect(translated(.userDeletedZone) == .zoneGone)
        #expect(translated(.changeTokenExpired) == .tokenExpired)
        #expect(translated(.notAuthenticated) == .noAccount)
    }
}
#endif
