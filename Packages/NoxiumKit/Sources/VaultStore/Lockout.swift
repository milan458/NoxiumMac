import Foundation
import GRDB

/// Wrong-pattern back-off: after 5 failures 30 s, after 10 five minutes, after 15 thirty minutes.
public enum LockoutPolicy {
    public static func delay(afterFailures count: Int) -> TimeInterval? {
        switch count {
        case 15...: return 30 * 60
        case 10...: return 5 * 60
        case 5...: return 30
        default: return nil
        }
    }
}

public struct LockoutStatus: Equatable, Sendable {
    public var failures: Int
    public var lockedUntil: Date?

    public init(failures: Int, lockedUntil: Date?) {
        self.failures = failures
        self.lockedUntil = lockedUntil
    }

    public func remaining(at now: Date) -> TimeInterval? {
        guard let lockedUntil, lockedUntil > now else { return nil }
        return lockedUntil.timeIntervalSince(now)
    }
}

struct LockoutStore {
    let database: AppDatabase

    func status() -> LockoutStatus {
        let record = try? database.writer.read { try FailedLoginRecord.fetchOne($0, key: 1) }
        return LockoutStatus(failures: record?.count ?? 0, lockedUntil: record?.lockedUntil)
    }

    @discardableResult
    func recordFailure(now: Date) throws -> LockoutStatus {
        try database.writer.write { db in
            var record = try FailedLoginRecord.fetchOne(db, key: 1) ?? FailedLoginRecord(count: 0, lockedUntil: nil)
            record.count += 1
            record.lockedUntil = LockoutPolicy.delay(afterFailures: record.count).map { now.addingTimeInterval($0) }
            try record.save(db)
            return LockoutStatus(failures: record.count, lockedUntil: record.lockedUntil)
        }
    }

    func reset() throws {
        _ = try database.writer.write { try FailedLoginRecord.deleteAll($0) }
    }
}
