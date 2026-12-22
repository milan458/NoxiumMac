import CryptoKit
import Foundation
import VaultCrypto
import VaultStore

/// The video half of a Live Photo, which the shared code stores beside the picture.
public extension VaultSession {
    func pairedReader(for frame: Frame) throws -> ChunkedReader? {
        guard let ref = frame.meta.pairedFileRef, let key = try pairedKey(for: frame) else { return nil }
        guard files.exists(vaultId: vaultId, ref: ref) else { throw VaultError.fileMissing }
        return try files.reader(vaultId: vaultId, ref: ref, key: key)
    }

    /// How many items are damaged or missing. The shared `fullCheck` doesn't look at Live Photo videos.
    func damagedCount() throws -> Int {
        var damaged = Set(try fullCheck().map(\.frameId))
        for frame in try frames(includeDeleted: true) where frame.meta.pairedFileRef != nil {
            do {
                if let reader = try pairedReader(for: frame) { _ = try VerifiedOriginal.digest(of: reader) }
            } catch { damaged.insert(frame.id) }
        }
        return damaged.count
    }
}
