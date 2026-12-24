import Foundation

/// The few things sync needs from iCloud. `CloudKitDatabase` is the real one; tests use one in memory.
public protocol CloudDatabase: Sendable {
    /// Identifies the signed-in Apple Account without saying whose it is.
    func account() async throws -> String
    func zones() async throws -> [String]
    /// Does nothing if the zone exists.
    func createZone(_ zone: String) async throws
    /// Does nothing if it's already gone.
    func deleteZone(_ zone: String) async throws
    /// One page of what changed since `token`, without the files themselves.
    func changes(in zone: String, since token: Data?) async throws -> CloudChanges
    /// Records with their files copied into `folder`. Any that don't exist are left out.
    func records(_ names: [String], in zone: String, filesTo folder: URL) async throws -> [CloudRecord]
    /// Saves each record only if nobody else changed it since `system` was read.
    func save(_ records: [CloudRecord], in zone: String) async throws -> [String: CloudSave]
    /// Names that don't exist are ignored.
    func delete(_ names: [String], in zone: String) async throws
}

public enum CloudValue: Equatable, Sendable {
    case data(Data), text(String), int(Int), double(Double), date(Date)
}

public struct CloudRecord: Sendable {
    public var type: String
    public var name: String
    public var fields: [String: CloudValue]
    public var file: URL?
    /// iCloud's own bookkeeping for the record, kept to spot changes made elsewhere.
    public var system: Data?
    public var change: String?

    public init(type: String, name: String, fields: [String: CloudValue], file: URL? = nil, system: Data? = nil, change: String? = nil) {
        self.type = type
        self.name = name
        self.fields = fields
        self.file = file
        self.system = system
        self.change = change
    }

    func data(_ key: String) -> Data? { if case .data(let value)? = fields[key] { return value } else { return nil } }
    func text(_ key: String) -> String? { if case .text(let value)? = fields[key] { return value } else { return nil } }
    func int(_ key: String) -> Int? { if case .int(let value)? = fields[key] { return value } else { return nil } }
    func double(_ key: String) -> Double? { if case .double(let value)? = fields[key] { return value } else { return nil } }
    func date(_ key: String) -> Date? { if case .date(let value)? = fields[key] { return value } else { return nil } }
}

public struct CloudChanges: Sendable {
    public var records: [CloudRecord]
    public var deleted: [String]
    public var token: Data
    public var hasMore: Bool

    public init(records: [CloudRecord], deleted: [String], token: Data, hasMore: Bool) {
        self.records = records
        self.deleted = deleted
        self.token = token
        self.hasMore = hasMore
    }
}

public enum CloudSave: Sendable {
    case saved(system: Data, change: String)
    /// Changed or deleted elsewhere: fetch first, then try again.
    case conflict
}

public enum CloudError: Error, Equatable, Sendable {
    case noAccount
    case restricted
    case offline
    case busy
    case full
    /// The zone isn't there.
    case zoneGone
    /// The saved place in the list of changes is too old: read everything again.
    case tokenExpired
    /// This vault's iCloud copy was deleted, here or on another Mac. Never recreated automatically.
    case copyGone
    case differentAccount
    /// Something in iCloud was written by a version of Noxium that knows more than this one.
    case newerVersion
    case stillDownloading
    case other(String)
}
