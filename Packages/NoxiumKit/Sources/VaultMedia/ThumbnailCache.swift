import CoreGraphics
import Foundation
import ImageIO
import VaultStore

/// Decrypted thumbnail cache with prefetching, for smooth scrolling through 10,000+ frames.
/// Memory only: cleared on lock.
public final class ThumbnailCache: @unchecked Sendable {
    private let cache = NSCache<NSString, CGImageBox>()
    private let queue = OperationQueue()
    private let lock = NSLock()
    private var inFlight: [String: [(CGImage?) -> Void]] = [:]
    private weak var session: VaultSession?

    public init(session: VaultSession) {
        self.session = session
        cache.countLimit = 1500
        cache.totalCostLimit = 200 * 1024 * 1024
        queue.maxConcurrentOperationCount = 4
        queue.qualityOfService = .userInitiated
    }

    public func cached(_ frameId: String) -> CGImage? {
        cache.object(forKey: frameId as NSString)?.image
    }

    public func image(for frame: Frame) async -> CGImage? {
        if let hit = cached(frame.id) { return hit }
        return await withCheckedContinuation { continuation in
            load(frame) { continuation.resume(returning: $0) }
        }
    }

    public func prefetch(_ frames: [Frame]) {
        for frame in frames where cached(frame.id) == nil { load(frame) { _ in } }
    }

    public func clear() {
        queue.cancelAllOperations()
        cache.removeAllObjects()
    }

    public func invalidate(_ frameId: String) {
        cache.removeObject(forKey: frameId as NSString)
    }

    private func load(_ frame: Frame, completion: @escaping (CGImage?) -> Void) {
        lock.lock()
        if inFlight[frame.id] != nil {
            inFlight[frame.id]?.append(completion)
            lock.unlock()
            return
        }
        inFlight[frame.id] = [completion]
        lock.unlock()
        queue.addOperation { [weak self] in
            guard let self else { return }
            var image: CGImage?
            if let data = try? self.session?.thumbnailData(for: frame),
               let source = CGImageSourceCreateWithData(data as CFData, nil) {
                image = CGImageSourceCreateImageAtIndex(source, 0, nil)
            }
            if let image {
                self.cache.setObject(CGImageBox(image), forKey: frame.id as NSString, cost: image.bytesPerRow * image.height)
            }
            self.lock.lock()
            let waiters = self.inFlight.removeValue(forKey: frame.id) ?? []
            self.lock.unlock()
            for waiter in waiters { waiter(image) }
        }
    }
}

final class CGImageBox {
    let image: CGImage
    init(_ image: CGImage) { self.image = image }
}
