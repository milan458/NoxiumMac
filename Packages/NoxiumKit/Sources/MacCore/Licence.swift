import Foundation
import VaultStore

/// The free version's limits: the same as the iPhone app's.
public enum FreeLimits {
    public static let frames = FrameLimits(photos: 150, videos: 10)
    public static let decoys = 1
}

/// Licence keys sold on the website through Dodo Payments.
public enum LicenceProducts {
    public static let server = URL(string: "https://live.dodopayments.com")!
    /// Dodo product IDs that unlock this app. Empty until the product exists: without it there is no
    /// way to tell a Noxium key from a key for another app, so no key is accepted.
    public static let ids: Set<String> = []
    public static var areOnSale: Bool { !ids.isEmpty }
}

public struct LicenceRecord: Codable, Equatable, Sendable {
    public var key: String
    public var instanceId: String
    public var lastChecked: Date

    public init(key: String, instanceId: String, lastChecked: Date) {
        self.key = key
        self.instanceId = instanceId
        self.lastChecked = lastChecked
    }

    public var shortKey: String { "…" + key.suffix(4).uppercased() }
    /// Asked once a week. A licence that worked before keeps working while Dodo can't be reached.
    public func needsCheck(now: Date) -> Bool { abs(now.timeIntervalSince(lastChecked)) >= 7 * 24 * 3600 }
}

public enum LicenceKey {
    public static func normalise(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'“”‘’<>")))
    }

    /// Dodo keys look like a UUID: 8-4-4-4-12 letters and digits.
    public static func looksValid(_ text: String) -> Bool {
        let parts = normalise(text).split(separator: "-", omittingEmptySubsequences: false)
        return parts.map(\.count) == [8, 4, 4, 4, 12] && parts.allSatisfy { $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) } }
    }
}

/// Decrypting items to ordinary files.
public enum Exporter {
    /// `name`, or "name 2" and so on, so an export never replaces a file that is already there.
    public static func freeURL(for name: String, in folder: URL) -> URL {
        let safe = name.components(separatedBy: CharacterSet(charactersIn: "/:\0")).joined(separator: "_")
        let base = (safe as NSString).deletingPathExtension
        let ext = (safe as NSString).pathExtension
        for number in 1... {
            let candidate = (number == 1 ? base : "\(base) \(number)") + (ext.isEmpty ? "" : ".\(ext)")
            let url = folder.appendingPathComponent(candidate)
            if !FileManager.default.fileExists(atPath: url.path) { return url }
        }
        fatalError("unreachable")
    }

    @discardableResult
    public static func export(_ frame: Frame, from session: VaultSession, to folder: URL) throws -> URL {
        let url = freeURL(for: frame.meta.originalFilename, in: folder)
        let reader = try session.reader(for: frame)
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        do {
            let output = try FileHandle(forWritingTo: url)
            defer { try? output.close() }
            for index in 0..<reader.chunkCount { try autoreleasepool { try output.write(contentsOf: reader.chunk(at: index)) } }
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        return url
    }
}
