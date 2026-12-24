import Foundation
import MacCore

/// iCloud, as far as sync can tell: change tags, change lists, conflicts and failures. Used by both test suites.
final class MemoryCloud: CloudDatabase, @unchecked Sendable {
    private struct Stored { var record: CloudRecord; var content: Data?; var change: Int }
    private struct Zone { var id = UUID().uuidString; var records: [String: Stored] = [:]; var log: [(Int, String)] = [] }

    private let lock = NSRecursiveLock()
    private var all: [String: Zone] = [:]
    private var clock = 0
    var signedIn: String? = "me"
    /// Thrown by the next calls, in order. Nil lets one through.
    var failures: [CloudError?] = []
    var savedParts = 0
    var downloads = 0
    var pageSize = 1000
    /// Runs just before a save, to act as another Mac getting in first.
    var beforeSave: (() -> Void)?

    private func locked<T>(_ work: () throws -> T) rethrows -> T { lock.lock(); defer { lock.unlock() }; return try work() }
    private func begin() throws {
        guard !failures.isEmpty, let failure = failures.removeFirst() else { return }
        throw failure
    }
    private func zone(_ name: String) throws -> Zone {
        guard let zone = all[name] else { throw CloudError.zoneGone }
        return zone
    }

    func account() async throws -> String { try locked { guard let signedIn else { throw CloudError.noAccount }; return signedIn } }
    func zones() async throws -> [String] { try locked { try begin(); return Array(all.keys) } }
    func createZone(_ name: String) async throws { try locked { try begin(); if all[name] == nil { all[name] = Zone() } } }
    func deleteZone(_ name: String) async throws { try locked { try begin(); all[name] = nil } }

    func changes(in name: String, since token: Data?) async throws -> CloudChanges {
        try locked {
            try begin()
            let zone = try zone(name)
            var from = 0
            if let token {
                let parts = String(decoding: token, as: UTF8.self).split(separator: "/")
                guard parts[0] == zone.id else { throw CloudError.tokenExpired }
                from = Int(parts[1])!
            }
            let page = zone.log.filter { $0.0 > from }.prefix(pageSize)
            let end = page.last?.0 ?? from
            let names = Set(page.map(\.1))
            return CloudChanges(records: names.compactMap { zone.records[$0]?.record }, deleted: names.filter { zone.records[$0] == nil },
                                token: Data("\(zone.id)/\(end)".utf8), hasMore: (zone.log.last?.0 ?? 0) > end)
        }
    }

    func records(_ names: [String], in name: String, filesTo folder: URL) async throws -> [CloudRecord] {
        try locked {
            try begin()
            let zone = try zone(name)
            return try names.compactMap { name in
                guard let stored = zone.records[name] else { return nil }
                var record = stored.record
                if let content = stored.content {
                    let url = folder.appendingPathComponent(name)
                    try content.write(to: url)
                    record.file = url
                    downloads += 1
                }
                return record
            }
        }
    }

    func save(_ records: [CloudRecord], in name: String) async throws -> [String: CloudSave] {
        if let act = locked({ () -> (() -> Void)? in defer { beforeSave = nil }; return beforeSave }) { act() }
        return try locked {
            try begin()
            var zone = try zone(name)
            var results: [String: CloudSave] = [:]
            for record in records {
                let current = zone.records[record.name]?.change
                let known = record.system.map { Int(String(decoding: $0, as: UTF8.self))! }
                guard current == known else { results[record.name] = .conflict; continue }
                clock += 1
                let system = Data("\(clock)".utf8)
                var kept = record
                kept.file = nil
                kept.system = system
                kept.change = "\(clock)"
                if record.type == "Part" { savedParts += 1 }
                zone.records[record.name] = Stored(record: kept, content: try record.file.map { try Data(contentsOf: $0) } ?? zone.records[record.name]?.content, change: clock)
                zone.log.removeAll { $0.1 == record.name }
                zone.log.append((clock, record.name))
                results[record.name] = .saved(system: system, change: "\(clock)")
            }
            all[name] = zone
            return results
        }
    }

    func delete(_ names: [String], in name: String) async throws {
        try locked {
            try begin()
            var zone = try zone(name)
            for name in names where zone.records.removeValue(forKey: name) != nil {
                clock += 1
                zone.log.removeAll { $0.1 == name }
                zone.log.append((clock, name))
            }
            all[self.name(of: zone)!] = zone
        }
    }

    private func name(of zone: Zone) -> String? { all.first { $0.value.id == zone.id }?.key }

    // MARK: Looking inside

    var zoneNames: [String] { locked { Array(all.keys) } }
    func names(_ type: String) -> [String] { locked { all.values.flatMap { $0.records.values.filter { $0.record.type == type }.map(\.record.name) } } }
    /// Everything iCloud can see, as bytes.
    var everything: Data {
        locked {
            all.values.flatMap(\.records.values).reduce(into: Data()) { result, stored in
                result += Data(stored.record.name.utf8) + (stored.content ?? Data())
                for value in stored.record.fields.values {
                    if case .data(let data) = value { result += data }
                    if case .text(let text) = value { result += Data(text.utf8) }
                }
            }
        }
    }
    func tamper(_ type: String, _ change: (inout CloudRecord) -> Void) {
        locked {
            for zone in all.keys {
                for (name, stored) in all[zone]!.records where stored.record.type == type {
                    clock += 1
                    var stored = stored
                    change(&stored.record)
                    stored.record.system = Data("\(clock)".utf8)
                    stored.record.change = "\(clock)"
                    stored.change = clock
                    all[zone]!.records[name] = stored
                    all[zone]!.log.append((clock, name))
                }
            }
        }
    }
    /// As when iCloud drops old history: the same content, but every saved place in it is lost.
    func forgetHistory() { locked { for zone in all.keys { all[zone]!.id = UUID().uuidString } } }
}
