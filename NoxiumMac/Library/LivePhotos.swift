import AVFoundation
import ImageIO
import UniformTypeIdentifiers

/// Puts a Live Photo's picture and video back together. Finder shows them as two files.
enum LivePhotos {
    struct Item: Sendable {
        var url: URL
        var video: URL?
    }

    /// Two files are joined only when they sit side by side with the same name and carry the same
    /// identifier from the camera. Everything else stays as it is, in the same order.
    static func group(_ urls: [URL]) async -> [Item] {
        var byName: [String: [URL]] = [:]
        for url in urls { byName[url.deletingPathExtension().path.lowercased(), default: []].append(url) }
        var videoFor: [URL: URL] = [:]
        for files in byName.values where files.count > 1 {
            let pictures = files.filter { type($0)?.conforms(to: .image) == true }
            let videos = files.filter { type($0)?.conforms(to: .movie) == true }
            guard pictures.count == 1, videos.count == 1, let id = identifier(ofPicture: pictures[0]) else { continue }
            if await identifier(ofVideo: videos[0]) == id { videoFor[pictures[0]] = videos[0] }
        }
        let joined = Set(videoFor.values)
        return urls.filter { !joined.contains($0) }.map { Item(url: $0, video: videoFor[$0]) }
    }

    private static func type(_ url: URL) -> UTType? { UTType(filenameExtension: url.pathExtension) }

    private static func identifier(ofPicture url: URL) -> String? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let apple = properties[kCGImagePropertyMakerAppleDictionary] as? [String: Any] else { return nil }
        return apple["17"] as? String
    }

    private static func identifier(ofVideo url: URL) async -> String? {
        guard let metadata = try? await AVURLAsset(url: url).load(.metadata),
              let item = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: .quickTimeMetadataContentIdentifier).first else { return nil }
        return try? await item.load(.stringValue)
    }
}
