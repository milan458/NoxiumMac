import Foundation

/// Per-field last-writer-wins for encrypted metadata (spec 5, multi-device sync).
///
/// Every edit stamps the fields it changed with the time of the change. When two devices
/// edited the same frame, each field takes the value from whichever side changed it last,
/// so renaming on the iPad and favouriting on the iPhone both survive.
///
/// Fields that describe the encrypted file (its wrapped key, the paired video, the note
/// preview) travel together under the synthetic stamp `fileKey`: files are immutable, so the
/// newer file wins as a whole.
public enum FieldMerge {
    /// Synthetic stamp for the file-bound fields.
    public static let fileStamp = "file"
    static let fileBoundKeys: Set<String> = ["wrappedFileKey", "pairedFileRef", "wrappedPairedKey", "notePreview"]
    static let timesKey = "fieldTimes"

    /// Stamps the fields that differ between `old` and `new` with `now`.
    public static func stamp<T: Codable>(old: T, new: T, times: [String: Date]?, now: Date) -> [String: Date] {
        var times = times ?? [:]
        guard let before = object(old), let after = object(new) else { return times }
        for key in Set(before.keys).union(after.keys) where key != timesKey {
            if !same(before[key], after[key]) {
                times[fileBoundKeys.contains(key) ? fileStamp : key] = now
            }
        }
        return times
    }

    public struct Result<T> {
        public var value: T
        public var times: [String: Date]
        /// True when the remote side's file (fileRef) should replace the local one.
        public var remoteFileWins: Bool
    }

    /// One side of a merge: the decrypted metadata, its field stamps and the record's `updatedAt`.
    public struct Version<T> {
        public var value: T
        public var times: [String: Date]?
        public var updated: Date
        public init(_ value: T, times: [String: Date]?, updated: Date) {
            self.value = value
            self.times = times
            self.updated = updated
        }
    }

    /// Merges two versions field by field. Ties go to the local side.
    public static func merge<T: Codable>(local localVersion: Version<T>, remote remoteVersion: Version<T>) -> Result<T>? {
        let (local, localTimes, localUpdated) = (localVersion.value, localVersion.times, localVersion.updated)
        let (remote, remoteTimes, remoteUpdated) = (remoteVersion.value, remoteVersion.times, remoteVersion.updated)
        guard var localObject = object(local), let remoteObject = object(remote) else { return nil }
        let lt = localTimes ?? [:], rt = remoteTimes ?? [:]
        // A version with stamps only changed the stamped fields; everything else is older than
        // any edit. A version from before stamps existed counts as changed at its updatedAt.
        func localTime(_ key: String) -> Date { lt[key] ?? (localTimes == nil ? localUpdated : .distantPast) }
        func remoteTime(_ key: String) -> Date { rt[key] ?? (remoteTimes == nil ? remoteUpdated : .distantPast) }

        let remoteFileWins = remoteTime(fileStamp) > localTime(fileStamp)
        var merged: [String: Date] = [:]
        for key in Set(localObject.keys).union(remoteObject.keys) where key != timesKey {
            let stampKey = fileBoundKeys.contains(key) ? fileStamp : key
            let takeRemote = stampKey == fileStamp ? remoteFileWins : remoteTime(stampKey) > localTime(stampKey)
            if takeRemote { localObject[key] = remoteObject[key] }
            merged[stampKey] = max(localTime(stampKey), remoteTime(stampKey))
        }
        for (key, date) in rt where merged[key] == nil { merged[key] = max(date, lt[key] ?? .distantPast) }
        for (key, date) in lt where merged[key] == nil { merged[key] = date }
        localObject.removeValue(forKey: timesKey)
        guard let value: T = decode(localObject) else { return nil }
        return Result(value: value, times: merged, remoteFileWins: remoteFileWins)
    }

    // MARK: JSON helpers (same encoding as MetaBox)

    static func object<T: Encodable>(_ value: T) -> [String: Any]? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(value) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func decode<T: Decodable>(_ object: [String: Any]) -> T? {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return try? decoder.decode(T.self, from: data)
    }

    static func same(_ a: Any?, _ b: Any?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case (nil, _), (_, nil): return a is NSNull || b is NSNull
        case let (a?, b?): return (a as? NSObject)?.isEqual(b) ?? false
        }
    }
}
