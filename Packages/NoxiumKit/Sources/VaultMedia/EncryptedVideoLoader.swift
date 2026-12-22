import AVFoundation
import Foundation
import UniformTypeIdentifiers
import VaultCrypto
import VaultStore

/// Plays an encrypted video without decrypting the whole file: AVFoundation asks for byte
/// ranges and this delegate decrypts only the DRK1 chunks those ranges touch.
public final class EncryptedVideoLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    public static let scheme = "darkroom-video"
    /// Largest slice handed to AVFoundation per response, so playback starts quickly.
    static let maxResponseBytes = 2 * 1024 * 1024

    private let reader: ChunkedReader
    private let contentType: String
    private let queue = DispatchQueue(label: "darkroom.video-loader", qos: .userInitiated)
    private var cancelled = Set<ObjectIdentifier>()
    private let lock = NSLock()

    public init(reader: ChunkedReader, uti: String) {
        self.reader = reader
        contentType = uti
    }

    /// Builds an asset backed by this loader. Keep the loader alive as long as the asset.
    public func makeAsset(id: String) -> AVURLAsset {
        var components = URLComponents()
        components.scheme = Self.scheme
        components.host = "frame"
        components.path = "/" + id
        let asset = AVURLAsset(url: components.url ?? URL(fileURLWithPath: id))
        asset.resourceLoader.setDelegate(self, queue: queue)
        return asset
    }

    public func resourceLoader(_ resourceLoader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        if let info = loadingRequest.contentInformationRequest {
            info.contentType = contentType
            info.contentLength = Int64(reader.plaintextLength)
            info.isByteRangeAccessSupported = true
        }
        guard let dataRequest = loadingRequest.dataRequest else {
            loadingRequest.finishLoading()
            return true
        }
        queue.async { [weak self] in self?.serve(loadingRequest, dataRequest: dataRequest) }
        return true
    }

    public func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        lock.lock(); cancelled.insert(ObjectIdentifier(loadingRequest)); lock.unlock()
    }

    private func isCancelled(_ request: AVAssetResourceLoadingRequest) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled.contains(ObjectIdentifier(request))
    }

    private func serve(_ request: AVAssetResourceLoadingRequest, dataRequest: AVAssetResourceLoadingDataRequest) {
        let start = Int(dataRequest.currentOffset != 0 ? dataRequest.currentOffset : dataRequest.requestedOffset)
        let requestedEnd: Int
        if dataRequest.requestsAllDataToEndOfResource {
            requestedEnd = reader.plaintextLength
        } else {
            requestedEnd = min(reader.plaintextLength, Int(dataRequest.requestedOffset) + dataRequest.requestedLength)
        }
        var position = start
        do {
            while position < requestedEnd {
                if isCancelled(request) { return }
                let end = min(requestedEnd, position + Self.maxResponseBytes)
                let data = try reader.read(range: position..<end)
                dataRequest.respond(with: data)
                position = end
            }
            request.finishLoading()
        } catch {
            request.finishLoading(with: error)
        }
        lock.lock(); cancelled.remove(ObjectIdentifier(request)); lock.unlock()
    }
}

public extension VaultSession {
    /// A player item for a video frame, streaming from the encrypted file.
    func videoLoader(for frame: Frame) throws -> EncryptedVideoLoader {
        let uti = UTType(frame.meta.uti)?.identifier ?? UTType.quickTimeMovie.identifier
        return EncryptedVideoLoader(reader: try reader(for: frame), uti: uti)
    }

    func pairedVideoLoader(for frame: Frame) throws -> EncryptedVideoLoader? {
        guard let ref = frame.meta.pairedFileRef, let key = try pairedKey(for: frame) else { return nil }
        return EncryptedVideoLoader(reader: try files.reader(vaultId: vaultId, ref: ref, key: key), uti: UTType.quickTimeMovie.identifier)
    }
}
