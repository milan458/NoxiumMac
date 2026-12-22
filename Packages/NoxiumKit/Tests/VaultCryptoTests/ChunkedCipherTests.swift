import CryptoKit
import Foundation
import Testing
@testable import VaultCrypto

@Suite("DRK1 chunked format")
struct ChunkedCipherTests {
    let key = SymmetricKey(data: Data(repeating: 0x42, count: 32))
    let fixedHeader = ChunkedHeader(chunkSize: 16, noncePrefix: Data((0..<16).map { UInt8($0) }))

    @Test func headerLayoutIs32Bytes() throws {
        let encoded = fixedHeader.encoded
        #expect(encoded.count == 32)
        #expect(encoded.prefix(4) == Data("DRK1".utf8))
        #expect(encoded[4] == 1)
        #expect(Array(encoded[5..<9]) == [0, 0, 0, 16])
        #expect(try ChunkedHeader(parsing: encoded) == fixedHeader)
    }

    /// Published known-answer vector: key = 0x42 × 32, prefix = 00…0f, chunk size 16,
    /// plaintext = "Darkroom test vector!" (21 bytes, two chunks).
    @Test func knownAnswerVector() throws {
        let plaintext = Data("Darkroom test vector!".utf8)
        let encrypted = try ChunkedCipher.encrypt(plaintext, key: key, header: fixedHeader)
        #expect(encrypted.count == 32 + (16 + 16) + (5 + 16))
        // Encryption is deterministic for a fixed key and prefix; pin the digest so any
        // format change is caught. Regenerate only with a format version bump.
        let digest = SHA256.hash(data: encrypted).map { String(format: "%02x", $0) }.joined()
        #expect(digest == KnownAnswers.twoChunkDigest, "DRK1 vector changed: \(digest)")
        #expect(try ChunkedCipher.decrypt(encrypted, key: key) == plaintext)
    }

    @Test(arguments: [0, 1, 15, 16, 17, 32, 33, 100])
    func roundTrip(length: Int) throws {
        let plaintext = SecureRandom.bytes(length)
        let encrypted = try ChunkedCipher.encrypt(plaintext, key: key, header: ChunkedHeader(chunkSize: 16))
        #expect(try ChunkedCipher.decrypt(encrypted, key: key) == plaintext)
    }

    @Test func rangeReadsDecryptOnlyNeededChunks() throws {
        let plaintext = SecureRandom.bytes(1000)
        let encrypted = try ChunkedCipher.encrypt(plaintext, key: key, header: ChunkedHeader(chunkSize: 64))
        let reader = try ChunkedReader(source: DataChunkSource(encrypted), key: key)
        #expect(reader.plaintextLength == 1000)
        for range in [0..<1, 63..<65, 100..<900, 999..<1000, 0..<1000, 990..<2000] {
            let clipped = range.clamped(to: 0..<1000)
            #expect(try reader.read(range: range) == plaintext[clipped])
        }
    }

    @Test func wrongKeyFails() throws {
        let encrypted = try ChunkedCipher.encrypt(Data("secret".utf8), key: key)
        #expect(throws: VaultCryptoError.self) {
            try ChunkedCipher.decrypt(encrypted, key: SymmetricKey(size: .bits256))
        }
    }

    @Test func truncationAtChunkBoundaryFails() throws {
        let plaintext = SecureRandom.bytes(48)
        let encrypted = try ChunkedCipher.encrypt(plaintext, key: key, header: ChunkedHeader(chunkSize: 16))
        // Drop the whole last chunk: the new final chunk was sealed with isLast = false.
        let truncated = encrypted.prefix(32 + 2 * 32)
        #expect(throws: VaultCryptoError.self) { try ChunkedCipher.decrypt(Data(truncated), key: key) }
        // Header only.
        #expect(throws: VaultCryptoError.truncated) { try ChunkedCipher.decrypt(Data(encrypted.prefix(32)), key: key) }
    }

    @Test func truncationMidChunkFails() throws {
        let encrypted = try ChunkedCipher.encrypt(SecureRandom.bytes(40), key: key, header: ChunkedHeader(chunkSize: 16))
        for cut in [1, 5, 17, 31] {
            #expect(throws: VaultCryptoError.self) { try ChunkedCipher.decrypt(Data(encrypted.dropLast(cut)), key: key) }
        }
    }

    @Test func reorderedChunksFail() throws {
        let encrypted = try ChunkedCipher.encrypt(SecureRandom.bytes(48), key: key, header: ChunkedHeader(chunkSize: 16))
        var swapped = Data(encrypted.prefix(32))
        swapped.append(encrypted[64..<96])
        swapped.append(encrypted[32..<64])
        swapped.append(encrypted[96...])
        #expect(throws: VaultCryptoError.self) { try ChunkedCipher.decrypt(swapped, key: key) }
    }

    @Test func headerTamperingFails() throws {
        let encrypted = try ChunkedCipher.encrypt(SecureRandom.bytes(40), key: key, header: ChunkedHeader(chunkSize: 16))
        for position in [9, 20, 24] {
            var tampered = encrypted
            tampered[position] ^= 0x01
            #expect(throws: VaultCryptoError.self) { try ChunkedCipher.decrypt(tampered, key: key) }
        }
        var badMagic = encrypted
        badMagic[0] = 0x00
        #expect(throws: VaultCryptoError.invalidHeader) { try ChunkedCipher.decrypt(badMagic, key: key) }
    }

    /// Fuzz: flip a random bit anywhere after the header, 500 times. Every one must fail.
    @Test func bitFlipFuzz() throws {
        let encrypted = try ChunkedCipher.encrypt(SecureRandom.bytes(300), key: key, header: ChunkedHeader(chunkSize: 64))
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<500 {
            var tampered = encrypted
            let position = Int.random(in: 0..<tampered.count, using: &generator)
            tampered[position] ^= UInt8(1 << Int.random(in: 0..<8, using: &generator))
            #expect(throws: (any Error).self) { try ChunkedCipher.decrypt(tampered, key: key) }
        }
    }

    /// Fuzz: random truncation lengths must never decrypt.
    @Test func truncationFuzz() throws {
        let encrypted = try ChunkedCipher.encrypt(SecureRandom.bytes(500), key: key, header: ChunkedHeader(chunkSize: 32))
        for length in 0..<encrypted.count {
            #expect(throws: (any Error).self) { try ChunkedCipher.decrypt(Data(encrypted.prefix(length)), key: key) }
        }
    }

    @Test func streamingFileRoundTrip() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let plain = directory.appendingPathComponent("plain")
        let sealed = directory.appendingPathComponent("sealed")
        let restored = directory.appendingPathComponent("restored")
        let payload = SecureRandom.bytes(3 * 1024 + 7)
        try payload.write(to: plain)
        try ChunkedCipher.encryptFile(at: plain, to: sealed, key: key, chunkSize: 1024)
        try ChunkedCipher.verifyFile(at: sealed, key: key)
        try ChunkedCipher.decryptFile(at: sealed, to: restored, key: key)
        #expect(try Data(contentsOf: restored) == payload)
        #expect(try Data(contentsOf: sealed) != payload)
    }

    @Test func writerMatchesBufferEncryption() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let payload = SecureRandom.bytes(100)
        let writer = try ChunkedFileWriter(url: url, key: key, header: fixedHeader)
        for start in stride(from: 0, to: 100, by: 7) { try writer.write(payload[start..<min(start + 7, 100)]) }
        try writer.finish()
        #expect(try Data(contentsOf: url) == ChunkedCipher.encrypt(payload, key: key, header: fixedHeader))
    }
}

enum KnownAnswers {
    static let twoChunkDigest = "31cc5f5622bd75833760d1f1b59d6b9ab0db2eaa89c08b48f8e7b985de1fb1d9" // cross-checked with OpenSSL EVP
}
