import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
#if canImport(QuickLookThumbnailing)
import QuickLookThumbnailing
#endif
import UniformTypeIdentifiers
import VaultStore

/// Reads dimensions, capture date, location and duration, and makes 512 px JPEG thumbnails.
public enum MediaInspector {
    public static let thumbnailMaxPixels = 512

    public struct Info: Sendable {
        public var kind: ItemKind
        public var uti: String
        public var width: Int?
        public var height: Int?
        public var duration: Double?
        public var captureDate: Date?
        public var location: GeoPoint?
        public var thumbnail: Data?
    }

    public static func kind(for type: UTType) -> ItemKind {
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        if type.conforms(to: .image) { return .photo }
        if type.conforms(to: .plainText) { return .note }
        return .document
    }

    public static func inspect(_ url: URL, typeHint: UTType? = nil) async -> Info {
        let type = typeHint ?? UTType(filenameExtension: url.pathExtension) ?? .data
        let kind = kind(for: type)
        var info = Info(kind: kind, uti: type.identifier)
        switch kind {
        case .photo, .livePhoto:
            inspectImage(url, into: &info)
        case .video:
            await inspectVideo(url, into: &info)
        case .document:
            info.thumbnail = await documentThumbnail(url)
        default:
            break
        }
        return info
    }

    /// First-page previews for PDFs, Office and iWork files, and text. Made on this iPhone by
    /// Quick Look; nothing leaves the device. Files without a real preview (audio, archives)
    /// get none and keep their badge.
    public static func documentThumbnail(_ url: URL) async -> Data? {
        #if canImport(QuickLookThumbnailing)
        let size = CGFloat(thumbnailMaxPixels) / 2
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: size, height: size), scale: 2, representationTypes: .thumbnail)
        guard let representation = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) else { return nil }
        return jpeg(representation.cgImage)
        #else
        return nil
        #endif
    }

    static func inspectImage(_ url: URL, into info: inout Info) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return }
        if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            let width = properties[kCGImagePropertyPixelWidth] as? Int
            let height = properties[kCGImagePropertyPixelHeight] as? Int
            let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
            // Orientations 5–8 rotate by 90°, so width and height swap for display.
            if orientation >= 5 { info.width = height; info.height = width } else { info.width = width; info.height = height }
            if let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any],
               let original = exif[kCGImagePropertyExifDateTimeOriginal] as? String {
                info.captureDate = exifDate(original, offset: exif[kCGImagePropertyExifOffsetTimeOriginal] as? String)
            } else if let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any], let date = tiff[kCGImagePropertyTIFFDateTime] as? String {
                info.captureDate = exifDate(date, offset: nil)
            }
            if let gps = properties[kCGImagePropertyGPSDictionary] as? [CFString: Any],
               var lat = gps[kCGImagePropertyGPSLatitude] as? Double, var lon = gps[kCGImagePropertyGPSLongitude] as? Double {
                if (gps[kCGImagePropertyGPSLatitudeRef] as? String) == "S" { lat = -lat }
                if (gps[kCGImagePropertyGPSLongitudeRef] as? String) == "W" { lon = -lon }
                info.location = GeoPoint(latitude: lat, longitude: lon)
            }
        }
        info.thumbnail = imageThumbnail(source: source)
    }

    public static func imageThumbnail(data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return imageThumbnail(source: source)
    }

    static func imageThumbnail(source: CGImageSource) -> Data? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: thumbnailMaxPixels,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return jpeg(image)
    }

    static func inspectVideo(_ url: URL, into info: inout Info) async {
        let asset = AVURLAsset(url: url)
        if let duration = try? await asset.load(.duration) { info.duration = duration.seconds.isFinite ? duration.seconds : nil }
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let (size, transform) = try? await track.load(.naturalSize, .preferredTransform) {
            let rect = CGRect(origin: .zero, size: size).applying(transform)
            info.width = Int(abs(rect.width))
            info.height = Int(abs(rect.height))
        }
        if let date = try? await asset.load(.creationDate), let value = try? await date.load(.dateValue) {
            info.captureDate = value
        }
        info.thumbnail = await videoThumbnail(asset: asset, duration: info.duration)
    }

    public static func videoThumbnail(asset: AVAsset, duration: Double?) async -> Data? {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: thumbnailMaxPixels, height: thumbnailMaxPixels)
        let time = CMTime(seconds: min(1, (duration ?? 0) / 2), preferredTimescale: 600)
        guard let (image, _) = try? await generator.image(at: time) else { return nil }
        return jpeg(image)
    }

    static func jpeg(_ image: CGImage, quality: Double = 0.78) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    static func exifDate(_ string: String, offset: String?) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        if let offset {
            formatter.dateFormat = "yyyy:MM:dd HH:mm:ssxxx"
            if let date = formatter.date(from: string + offset) { return date }
        }
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        formatter.timeZone = .current
        return formatter.date(from: string)
    }
}
