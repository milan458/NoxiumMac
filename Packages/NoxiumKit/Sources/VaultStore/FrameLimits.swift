import Foundation
import GRDB

/// The free plan's limits: photos and videos are counted separately; notes are always free.
public struct FrameLimits: Sendable, Equatable {
    public var photos: Int
    public var videos: Int

    public init(photos: Int, videos: Int) {
        self.photos = photos
        self.videos = videos
    }

    /// Throws when one more item of `kind` would go past its limit.
    func check(adding kind: ItemKind, to session: VaultSession) throws {
        switch kind {
        case .note:
            return
        case .video:
            if session.videoCount >= videos { throw VaultError.videoLimitReached(limit: videos) }
        case .photo, .livePhoto, .document:
            if session.photoCount >= photos { throw VaultError.frameLimitReached(limit: photos) }
        }
    }
}

public extension VaultSession {
    /// Videos in this vault (fixer tray included).
    var videoCount: Int {
        (try? database.writer.read { try ItemRecord.filter(Column("vaultId") == vaultId && Column("kind") == ItemKind.video.rawValue).fetchCount($0) }) ?? 0
    }

    /// Photos, Live Photos and documents: everything but videos and notes.
    var photoCount: Int { frameCount - videoCount }
}
