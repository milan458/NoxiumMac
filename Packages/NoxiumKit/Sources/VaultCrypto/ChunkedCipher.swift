import CryptoKit
import Foundation

/// DRK1 chunked file format.
///
/// ```
/// Header (plaintext, 32 bytes): "DRK1" | version (1) | chunk size (UInt32 BE) | nonce prefix (16) | reserved (7)
/// Chunk i: AES-GCM(file key, nonce = prefix[0..<8] + UInt32 BE i, AAD = header + UInt32 BE i + isLast)
///          stored as ciphertext ‖ 16-byte tag
/// ```
/// An empty plaintext is stored as one empty final chunk, so a file is never just a header.
public struct ChunkedHeader: Equatable, Sendable {
    public static let magic = Data("DRK1".utf8)
    public static let length = 32
    public static let currentVersion: UInt8 = 1
    public static let defaultChunkSize = 1 << 20 // 1 MiB
    public static let tagLength = 16

    public var version: UInt8
    public var chunkSize: Int
    public var noncePrefix: Data

    public init(chunkSize: Int = ChunkedHeader.defaultChunkSize, noncePrefix: Data = SecureRandom.bytes(16)) {
        precondition(chunkSize > 0 && chunkSize <= Int(UInt32.max))
        precondition(noncePrefix.count == 16)
        version = Self.currentVersion
        self.chunkSize = chunkSize
        self.noncePrefix = noncePrefix
    }

    public init(parsing data: Data) throws {
        guard data.count >= Self.length else { throw VaultCryptoError.invalidHeader }
        let bytes = Array(data.prefix(Self.length))
        guard Data(bytes[0..<4]) == Self.magic else { throw VaultCryptoError.invalidHeader }
        guard bytes[4] == Self.currentVersion else { throw VaultCryptoError.unsupportedVersion(bytes[4]) }
        let size = bytes[5..<9].reduce(0) { ($0 << 8) | Int($1) }
        guard size > 0 else { throw VaultCryptoError.invalidHeader }
        guard bytes[25..<32].allSatisfy({ $0 == 0 }) else { throw VaultCryptoError.invalidHeader }
        version = bytes[4]
        chunkSize = size
        noncePrefix = Data(bytes[9..<25])
    }

    public var encoded: Data {
        var out = Self.magic
        out.append(version)
        out.append(contentsOf: UInt32(chunkSize).bigEndianBytes)
        out.append(noncePrefix)
        out.append(contentsOf: [UInt8](repeating: 0, count: 7))
        return out
    }

    var encryptedChunkSize: Int { chunkSize + Self.tagLength }

    func nonce(for index: Int) throws -> AES.GCM.Nonce {
        try AES.GCM.Nonce(data: noncePrefix.prefix(8) + UInt32(index).bigEndianBytes)
    }

    func aad(for index: Int, isLast: Bool) -> Data {
        var aad = encoded
        aad.append(contentsOf: UInt32(index).bigEndianBytes)
        aad.append(isLast ? 1 : 0)
        return aad
    }

    /// Number of chunks and plaintext length for an encrypted file of `fileLength` bytes.
    func layout(fileLength: Int) throws -> (chunkCount: Int, plaintextLength: Int) {
        let body = fileLength - Self.length
        guard body >= Self.tagLength else { throw VaultCryptoError.truncated }
        let count = (body + encryptedChunkSize - 1) / encryptedChunkSize
        let lastLength = body - (count - 1) * encryptedChunkSize
        guard lastLength >= Self.tagLength else { throw VaultCryptoError.truncated }
        return (count, (count - 1) * chunkSize + lastLength - Self.tagLength)
    }
}

public enum ChunkedCipher {
    static func sealChunk(_ plaintext: Data, index: Int, isLast: Bool, header: ChunkedHeader, key: SymmetricKey) throws -> Data {
        let box = try AES.GCM.seal(plaintext, using: key, nonce: header.nonce(for: index), authenticating: header.aad(for: index, isLast: isLast))
        return box.ciphertext + box.tag
    }

    static func openChunk(_ sealed: Data, index: Int, isLast: Bool, header: ChunkedHeader, key: SymmetricKey) throws -> Data {
        guard sealed.count >= ChunkedHeader.tagLength else { throw VaultCryptoError.truncated }
        do {
            let box = try AES.GCM.SealedBox(
                nonce: header.nonce(for: index),
                ciphertext: sealed.dropLast(ChunkedHeader.tagLength),
                tag: sealed.suffix(ChunkedHeader.tagLength)
            )
            return try AES.GCM.open(box, using: key, authenticating: header.aad(for: index, isLast: isLast))
        } catch {
            throw VaultCryptoError.authenticationFailed(chunk: index)
        }
    }

    /// Encrypts a whole buffer in memory.
    public static func encrypt(_ plaintext: Data, key: SymmetricKey, header: ChunkedHeader = ChunkedHeader()) throws -> Data {
        var out = header.encoded
        let size = header.chunkSize
        let count = max(1, (plaintext.count + size - 1) / size)
        for index in 0..<count {
            let start = plaintext.startIndex + index * size
            let end = min(start + size, plaintext.endIndex)
            out.append(try sealChunk(plaintext[start..<end], index: index, isLast: index == count - 1, header: header, key: key))
        }
        return out
    }

    /// Decrypts a whole buffer in memory, verifying every chunk.
    public static func decrypt(_ encrypted: Data, key: SymmetricKey) throws -> Data {
        let reader = try ChunkedReader(source: DataChunkSource(encrypted), key: key)
        return try reader.readAll()
    }

    /// Streams `source` into an encrypted file at `destination`.
    /// `progress` receives the fraction of the source encrypted so far (0…1).
    public static func encryptFile(at source: URL, to destination: URL, key: SymmetricKey, chunkSize: Int = ChunkedHeader.defaultChunkSize, progress: ((Double) -> Void)? = nil) throws {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let total = max(1, Int((try? input.seekToEnd()) ?? 1))
        try input.seek(toOffset: 0)
        let writer = try ChunkedFileWriter(url: destination, key: key, header: ChunkedHeader(chunkSize: chunkSize))
        var done = 0
        do {
            while let block = try autoreleasepool(invoking: { try input.read(upToCount: chunkSize) }), !block.isEmpty {
                try writer.write(block)
                done += block.count
                progress?(min(1, Double(done) / Double(total)))
            }
            try writer.finish()
        } catch {
            writer.abandon()
            throw error
        }
    }

    /// Streams an encrypted file into a plaintext file.
    public static func decryptFile(at source: URL, to destination: URL, key: SymmetricKey) throws {
        let reader = try ChunkedReader(url: source, key: key)
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        for index in 0..<reader.chunkCount {
            try output.write(contentsOf: reader.chunk(at: index))
        }
    }

    /// Checks every GCM tag without keeping the plaintext.
    public static func verifyFile(at url: URL, key: SymmetricKey) throws {
        let reader = try ChunkedReader(url: url, key: key)
        for index in 0..<reader.chunkCount { _ = try reader.chunk(at: index) }
    }
}

/// Writes a DRK1 file incrementally. Holds at most one chunk of plaintext.
public final class ChunkedFileWriter {
    private let handle: FileHandle
    private let url: URL
    private let key: SymmetricKey
    private let header: ChunkedHeader
    private var buffer = Data()
    private var index = 0
    private var finished = false

    public init(url: URL, key: SymmetricKey, header: ChunkedHeader = ChunkedHeader()) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: header.encoded) else {
            throw CocoaError(.fileWriteUnknown)
        }
        self.url = url
        self.key = key
        self.header = header
        handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
    }

    public func write(_ data: Data) throws {
        buffer.append(data)
        // Keep at least one byte buffered so the final chunk is known at finish().
        while buffer.count > header.chunkSize {
            let chunk = buffer.prefix(header.chunkSize)
            try handle.write(contentsOf: ChunkedCipher.sealChunk(Data(chunk), index: index, isLast: false, header: header, key: key))
            buffer.removeFirst(header.chunkSize)
            index += 1
        }
    }

    public func finish() throws {
        guard !finished else { return }
        try handle.write(contentsOf: ChunkedCipher.sealChunk(buffer, index: index, isLast: true, header: header, key: key))
        buffer.removeAll()
        try handle.synchronize()
        try handle.close()
        finished = true
    }

    /// Closes and removes a partly written file.
    public func abandon() {
        try? handle.close()
        try? FileManager.default.removeItem(at: url)
        finished = true
    }
}

public protocol ChunkSource: AnyObject {
    var length: Int { get }
    func read(offset: Int, count: Int) throws -> Data
}

public final class DataChunkSource: ChunkSource {
    private let data: Data
    public init(_ data: Data) { self.data = data }
    public var length: Int { data.count }
    public func read(offset: Int, count: Int) throws -> Data {
        let start = data.startIndex + offset
        guard offset >= 0, offset + count <= data.count else { throw VaultCryptoError.truncated }
        return data[start..<(start + count)]
    }
}

public final class FileChunkSource: ChunkSource {
    private let handle: FileHandle
    public let length: Int
    private let lock = NSLock()

    public init(url: URL) throws {
        handle = try FileHandle(forReadingFrom: url)
        length = Int(try handle.seekToEnd())
    }

    deinit { try? handle.close() }

    public func read(offset: Int, count: Int) throws -> Data {
        lock.lock(); defer { lock.unlock() }
        try handle.seek(toOffset: UInt64(offset))
        let data = try handle.read(upToCount: count) ?? Data()
        guard data.count == count else { throw VaultCryptoError.truncated }
        return data
    }
}

/// Random-access reader for DRK1 data. Thread-safe; caches the most recent chunk.
public final class ChunkedReader: @unchecked Sendable {
    public let header: ChunkedHeader
    public let chunkCount: Int
    public let plaintextLength: Int
    private let source: ChunkSource
    private let key: SymmetricKey
    private let lock = NSLock()
    private var cachedIndex = -1
    private var cachedChunk = Data()

    public init(source: ChunkSource, key: SymmetricKey) throws {
        self.source = source
        self.key = key
        header = try ChunkedHeader(parsing: source.read(offset: 0, count: min(ChunkedHeader.length, source.length)))
        (chunkCount, plaintextLength) = try header.layout(fileLength: source.length)
    }

    public convenience init(url: URL, key: SymmetricKey) throws {
        try self.init(source: FileChunkSource(url: url), key: key)
    }

    public func chunk(at index: Int) throws -> Data {
        guard index >= 0, index < chunkCount else { throw VaultCryptoError.chunkOutOfRange }
        lock.lock(); defer { lock.unlock() }
        if index == cachedIndex { return cachedChunk }
        let offset = ChunkedHeader.length + index * header.encryptedChunkSize
        let isLast = index == chunkCount - 1
        let count = isLast ? source.length - offset : header.encryptedChunkSize
        let plain = try ChunkedCipher.openChunk(source.read(offset: offset, count: count), index: index, isLast: isLast, header: header, key: key)
        if !isLast && plain.count != header.chunkSize { throw VaultCryptoError.authenticationFailed(chunk: index) }
        cachedIndex = index
        cachedChunk = plain
        return plain
    }

    /// Plaintext bytes in `range`, decrypting only the chunks it touches.
    public func read(range: Range<Int>) throws -> Data {
        let lower = max(0, range.lowerBound)
        let upper = min(plaintextLength, range.upperBound)
        guard lower < upper else { return Data() }
        var out = Data(capacity: upper - lower)
        var position = lower
        while position < upper {
            let index = position / header.chunkSize
            let chunk = try self.chunk(at: index)
            let inChunk = position - index * header.chunkSize
            let take = min(chunk.count - inChunk, upper - position)
            guard take > 0 else { throw VaultCryptoError.truncated }
            out.append(chunk[chunk.startIndex + inChunk ..< chunk.startIndex + inChunk + take])
            position += take
        }
        return out
    }

    public func readAll() throws -> Data {
        var out = Data(capacity: plaintextLength)
        for index in 0..<chunkCount { out.append(try chunk(at: index)) }
        return out
    }
}

extension UInt32 {
    var bigEndianBytes: [UInt8] {
        [UInt8(self >> 24 & 0xFF), UInt8(self >> 16 & 0xFF), UInt8(self >> 8 & 0xFF), UInt8(self & 0xFF)]
    }
}
