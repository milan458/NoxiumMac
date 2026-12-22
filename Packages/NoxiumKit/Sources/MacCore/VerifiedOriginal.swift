import CryptoKit
import Foundation
import VaultCrypto
import VaultStore

public enum OriginalError: Error, Equatable, Sendable {
    /// A folder, link, or anything else that isn't an ordinary file.
    case notARegularFile
    /// The vault's copy doesn't match the file on disk.
    case doesNotMatch
    /// The file was edited or replaced after it was checked.
    case changedSinceCheck
}

/// Enough about a file on disk to notice it was edited or replaced.
struct FileFingerprint: Equatable, Sendable {
    let device: Int
    let inode: Int
    let size: Int
    let modified: Date

    init(_ url: URL) throws {
        // `attributesOfItem` describes a link itself rather than following it.
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular else { throw OriginalError.notARegularFile }
        guard let device = (attributes[.systemNumber] as? NSNumber)?.intValue,
              let inode = (attributes[.systemFileNumber] as? NSNumber)?.intValue,
              let size = (attributes[.size] as? NSNumber)?.intValue,
              let modified = attributes[.modificationDate] as? Date else { throw OriginalError.notARegularFile }
        self.device = device
        self.inode = inode
        self.size = size
        self.modified = modified
    }
}

/// Proof that a vault holds an exact copy of a file. The only way to get one is `check`, and
/// moving an original to the Trash requires one, so an unchecked file can't be trashed by mistake.
///
/// `VaultSession.add` confirms the encrypted copy is intact, but not that it equals the source.
/// This decrypts the stored copy again and compares SHA-256 of both.
public struct VerifiedOriginal: Sendable {
    public let url: URL
    public let frameId: String
    private let fingerprint: FileFingerprint

    public static func check(_ url: URL, against frame: Frame, in session: VaultSession) throws -> VerifiedOriginal {
        try check(url, against: session.reader(for: frame), frame)
    }

    /// The same check for the video half of a Live Photo.
    public static func checkVideo(_ url: URL, against frame: Frame, in session: VaultSession) throws -> VerifiedOriginal {
        guard let reader = try session.pairedReader(for: frame) else { throw OriginalError.doesNotMatch }
        return try check(url, against: reader, frame)
    }

    private static func check(_ url: URL, against reader: ChunkedReader, _ frame: Frame) throws -> VerifiedOriginal {
        let before = try FileFingerprint(url)
        let original = try digest(ofFileAt: url)
        let stored = try digest(of: reader)
        guard original == stored else { throw OriginalError.doesNotMatch }
        guard try FileFingerprint(url) == before else { throw OriginalError.changedSinceCheck }
        return VerifiedOriginal(url: url, frameId: frame.id, fingerprint: before)
    }

    /// Call immediately before moving the original.
    public func confirmUnchanged() throws {
        guard try FileFingerprint(url) == fingerprint else { throw OriginalError.changedSinceCheck }
    }

    /// Checks an ordinary file can be imported at all, before any work is done.
    public static func requireRegularFile(_ url: URL) throws { _ = try FileFingerprint(url) }

    static func digest(ofFileAt url: URL) throws -> SHA256.Digest {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while try autoreleasepool(invoking: {
            guard let block = try handle.read(upToCount: 1 << 20), !block.isEmpty else { return false }
            hasher.update(data: block)
            return true
        }) {}
        return hasher.finalize()
    }

    static func digest(of reader: ChunkedReader) throws -> SHA256.Digest {
        var hasher = SHA256()
        for index in 0..<reader.chunkCount {
            try autoreleasepool { hasher.update(data: try reader.chunk(at: index)) }
        }
        return hasher.finalize()
    }
}
