import AVFoundation
import Foundation
import Testing
import VaultCrypto
@testable import VaultMedia
@testable import VaultStore

@Suite("Media")
struct MediaTests {
    @Test func sampleVaultPopulates() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("media-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let manager = VaultManager(database: try AppDatabase.inMemory(), files: try FileStore(root: dir), kdfParams: .fastForTesting)
        let session = try manager.createVault(pattern: BoltPattern(drawing: [0, 1, 2, 3, 4, 9]), name: "Sample", role: .main)
        let frames = try SampleVault.populate(session, pictures: 4)
        #expect(frames.count == 5)
        for frame in frames where frame.kind == .photo {
            let thumb = try #require(try session.thumbnailData(for: frame))
            #expect(thumb.prefix(2) == Data([0xFF, 0xD8]), "thumbnail is a JPEG")
        }
        #expect(try session.rolls().map(\.meta.name) == ["Sample roll"])
    }

    @Test func imageInspectionMakesSmallThumbnail() async throws {
        let jpeg = try #require(SampleVault.makePicture(index: 1, size: CGSize(width: 2000, height: 1000)))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        try jpeg.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let info = await MediaInspector.inspect(url)
        #expect(info.kind == .photo)
        #expect(info.width == 2000 && info.height == 1000)
        let thumb = try #require(info.thumbnail)
        let source = try #require(CGImageSourceCreateWithData(thumb as CFData, nil))
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        #expect((props[kCGImagePropertyPixelWidth] as? Int ?? 0) <= 512)
    }

    /// The video loader serves arbitrary byte ranges straight from the encrypted file.
    @Test func videoLoaderServesRanges() throws {
        let key = KeyWrap.newKey()
        let plain = SecureRandom.bytes(5 * 1024 * 1024 + 123)
        let encrypted = try ChunkedCipher.encrypt(plain, key: key)
        let reader = try ChunkedReader(source: DataChunkSource(encrypted), key: key)
        #expect(reader.plaintextLength == plain.count)
        // Typical AVFoundation pattern: probe the head, the tail (moov atom), then stream.
        for range in [0..<2, 0..<65536, (plain.count - 4096)..<plain.count, 1_048_000..<3_200_000] {
            #expect(try reader.read(range: range) == plain[range])
        }
    }

    @Test func folderExpansionSkipsHidden() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("expand-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("sub"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data([1]).write(to: dir.appendingPathComponent("a.jpg"))
        try Data([1]).write(to: dir.appendingPathComponent("sub/b.mov"))
        try Data([1]).write(to: dir.appendingPathComponent(".hidden"))
        let names = Set(ImportService.expand([dir]).map(\.lastPathComponent))
        #expect(names == ["a.jpg", "b.mov"])
    }
}
