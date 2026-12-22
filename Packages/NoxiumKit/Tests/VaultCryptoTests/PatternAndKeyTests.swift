import CryptoKit
import Foundation
import Testing
@testable import VaultCrypto

@Suite("Bolt pattern rules")
struct BoltPatternTests {
    @Test func encodingMatchesSpec() {
        let pattern = BoltPattern(drawing: [20, 16, 11, 7, 8, 4])
        #expect(pattern.encoded == "v1:20-16-11-7-8-4")
        #expect(BoltPattern(encoded: "v1:20-16-11-7-8-4") == pattern)
        #expect(pattern.isComplete)
    }

    @Test func minimumSixBolts() {
        #expect(!BoltPattern(drawing: [0, 1, 6, 7, 12]).isComplete)
        #expect(BoltPattern(drawing: [0, 1, 6, 7, 12, 13]).isComplete)
    }

    @Test func noBoltTwice() {
        var pattern = BoltPattern(drawing: [0, 1, 2])
        #expect(pattern.append(1).isEmpty)
        #expect(pattern.bolts == [0, 1, 2])
    }

    @Test func inBetweenBoltsAreAdded() {
        // Row: 0 → 4 passes 1, 2, 3.
        #expect(BoltPattern(drawing: [0, 4]).bolts == [0, 1, 2, 3, 4])
        // Column: 2 → 22 passes 7, 12, 17.
        #expect(BoltPattern(drawing: [2, 22]).bolts == [2, 7, 12, 17, 22])
        // Diagonal: 0 → 24 passes 6, 12, 18.
        #expect(BoltPattern(drawing: [0, 24]).bolts == [0, 6, 12, 18, 24])
        // Knight-like jump: no lattice point in between.
        #expect(BoltPattern(drawing: [0, 7]).bolts == [0, 7])
        // (0,0) → (2,4): passes (1,2) = 7.
        #expect(BoltPattern(drawing: [0, 14]).bolts == [0, 7, 14])
        // Already-used bolts in between are skipped, not repeated.
        #expect(BoltPattern(drawing: [2, 0, 4]).bolts == [2, 1, 0, 3, 4])
    }

    @Test func rejectsMalformedEncodings() {
        for bad in ["", "v2:1-2", "v1:", "v1:1-1", "v1:25", "v1:-1", "v1:1--2", "1-2-3"] {
            #expect(BoltPattern(encoded: bad) == nil, "\(bad)")
        }
    }
}

@Suite("Key derivation and wrapping")
struct KeyTests {
    let salt = Data((0..<16).map { UInt8($0) })

    @Test func argon2idIsDeterministicAndSaltBound() throws {
        let params = KDFParams.fastForTesting
        let a = try PatternKDF.deriveKey(secret: "v1:0-1-2-3-4-9", salt: salt, params: params)
        let b = try PatternKDF.deriveKey(secret: "v1:0-1-2-3-4-9", salt: salt, params: params)
        let c = try PatternKDF.deriveKey(secret: "v1:0-1-2-3-4-9", salt: PatternKDF.randomSalt(), params: params)
        let d = try PatternKDF.deriveKey(secret: "v1:0-1-2-3-4-8", salt: salt, params: params)
        #expect(a.rawData == b.rawData)
        #expect(a.rawData != c.rawData)
        #expect(a.rawData != d.rawData)
        #expect(a.rawData.count == 32)
    }

    /// Argon2id known answer (libsodium, ops 1, mem 8 KiB, salt 00…0f). Pinned to catch
    /// accidental parameter or encoding changes.
    @Test func argon2idKnownAnswer() throws {
        let key = try PatternKDF.deriveKey(secret: "v1:20-16-11-7-8-4", salt: salt, params: .fastForTesting)
        let hex = key.rawData.map { String(format: "%02x", $0) }.joined()
        #expect(hex == KnownAnswers.argon2idHex, "Argon2id vector changed: \(hex)")
    }

    @Test func rejectsShortSalt() {
        #expect(throws: VaultCryptoError.invalidSalt) {
            try PatternKDF.deriveKey(secret: "x", salt: Data(count: 8), params: .fastForTesting)
        }
    }

    @Test func wrapUnwrap() throws {
        let wrapping = KeyWrap.newKey()
        let vaultKey = KeyWrap.newKey()
        let wrapped = try KeyWrap.wrap(vaultKey, with: wrapping, purpose: .vaultKey)
        #expect(try KeyWrap.unwrap(wrapped, with: wrapping, purpose: .vaultKey).rawData == vaultKey.rawData)
        #expect(throws: VaultCryptoError.unwrapFailed) { try KeyWrap.unwrap(wrapped, with: KeyWrap.newKey(), purpose: .vaultKey) }
        #expect(throws: VaultCryptoError.unwrapFailed) { try KeyWrap.unwrap(wrapped, with: wrapping, purpose: .fileKey) }
        #expect(WrappedKey(combined: wrapped.combined) == wrapped)
    }

    @Test func metaBoxRoundTripAndContextBinding() throws {
        struct Meta: Codable, Equatable { var name: String; var date: Date }
        let key = KeyWrap.newKey()
        let meta = Meta(name: "Roll 1", date: Date(timeIntervalSince1970: 1_700_000_000))
        let sealed = try MetaBox.seal(json: meta, key: key, context: "item")
        #expect(try MetaBox.open(Meta.self, from: sealed, key: key, context: "item") == meta)
        #expect(throws: (any Error).self) { try MetaBox.open(Meta.self, from: sealed, key: key, context: "roll") }
    }

    @Test func importEnvelopeRoundTrip() throws {
        let appKey = ImportSeal.makeKeyPair()
        let fileKey = KeyWrap.newKey()
        let manifest = ImportManifest(originalFilename: "IMG_0001.HEIC", uti: "public.heic", byteSize: 1234, sharedAt: Date(timeIntervalSince1970: 1_700_000_000))
        let envelope = try ImportSeal.seal(fileKey: fileKey, manifest: manifest, to: appKey.publicKey)
        let opened = try ImportSeal.open(envelope, with: appKey)
        #expect(opened.fileKey.rawData == fileKey.rawData)
        #expect(opened.manifest == manifest)
        #expect(throws: VaultCryptoError.invalidEnvelope) { try ImportSeal.open(envelope, with: ImportSeal.makeKeyPair()) }
    }
}

extension KnownAnswers {
    static let argon2idHex = "d73f970451b7094959da119f804dd4fee271a643105c8f062e17096fac410743" // cross-checked with `openssl kdf ARGON2ID`
}
