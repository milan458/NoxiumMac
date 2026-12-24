import Foundation
import Testing
import VaultStore
@testable import MacCore

/// A field missing from the schema only fails once customers use it, so check every one.
@Test func everyFieldIsInTheSchema() throws {
    let here = URL(fileURLWithPath: #filePath)
    guard let repo = sequence(first: here, next: { $0.path == "/" ? nil : $0.deletingLastPathComponent() })
        .first(where: { FileManager.default.fileExists(atPath: $0.appendingPathComponent("Config/CloudKitSchema.ckdb").path) }) else { return }
    let schema = try String(contentsOf: repo.appendingPathComponent("Config/CloudKitSchema.ckdb"), encoding: .utf8)
    func fields(_ type: String) throws -> [String: String] {
        let start = try #require(schema.range(of: "RECORD TYPE \(type) ("))
        let end = try #require(schema.range(of: ");", range: start.upperBound..<schema.endIndex))
        var found: [String: String] = [:]
        for line in schema[start.upperBound..<end.lowerBound].split(separator: "\n") {
            let words = line.split(separator: " ")
            if words.count == 2 { found[String(words[0])] = words[1].replacingOccurrences(of: ",", with: "") }
        }
        return found
    }
    func check(_ record: CloudRecord) throws {
        let known = try fields(record.type)
        for (key, value) in record.fields {
            let kind = switch value { case .data: "BYTES"; case .text: "STRING"; case .int: "INT64"; case .double: "DOUBLE"; case .date: "TIMESTAMP" }
            #expect(known[key] == kind, "\(record.type).\(key)")
        }
        #expect(record.fields.count == known.count - (record.type == "Part" ? 1 : 0), "\(record.type)")
    }
    let now = Date()
    try check(CloudFormat.albumRecord(RollRecord(id: "a", vaultId: "v", parentRollId: "b", encryptedMeta: Data(), position: 1, updatedAt: now), system: nil))
    let row = ItemRecord(id: "i", vaultId: "v", rollId: "a", kind: .photo, position: 1, deletedAt: now, encryptedMeta: Data(), fileRef: "f", thumbRef: "t",
                         byteSize: 1, syncState: .sealed, updatedAt: now)
    try check(CloudFormat.itemRecord(row, files: ItemFiles(fileRef: "f", fileBytes: 1, thumbRef: "t", thumbBytes: 1, pairedBytes: 1, partSize: 1), system: nil))
    #expect(try fields("Vault").count == 10)
    #expect(try fields("Part") == ["file": "ASSET", "bytes": "INT64"])
}
