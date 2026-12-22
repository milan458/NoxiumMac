import Foundation
import Testing
import VaultCrypto
import VaultStore
@testable import MacCore

@Suite("Mac vault and original checks")
struct MacCoreTests {
    final class Env {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("maccore-" + UUID().uuidString, isDirectory: true)
        let pattern = BoltPattern(drawing: [20, 16, 11, 7, 8, 4])
        var vaultRoot: URL { root.appendingPathComponent("app", isDirectory: true) }

        init() throws { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
        deinit { try? FileManager.default.removeItem(at: root) }

        func manager() throws -> VaultManager { try MacVault.manager(in: vaultRoot, kdfParams: .fastForTesting) }

        func file(_ data: Data, _ name: String = "photo.jpg") throws -> URL {
            let url = root.appendingPathComponent(name)
            try data.write(to: url)
            return url
        }
    }

    func add(_ url: URL, to session: VaultSession) throws -> Frame {
        try session.add(NewFrame(kind: .photo, source: .file(url), originalFilename: url.lastPathComponent, uti: "public.jpeg"))
    }

    /// The first thing that must work: make a vault, add a file, lock, relaunch, open it again.
    @Test func addLockAndReopen() throws {
        let env = try Env()
        let data = SecureRandom.bytes(2 * 1024 * 1024 + 17)
        let url = try env.file(data)
        do {
            let manager = try env.manager()
            let session = try MacVault.create(manager, pattern: env.pattern, name: "Main", role: .main)
            _ = try VerifiedOriginal.check(url, against: add(url, to: session), in: session)
            session.close()
        }
        try FileManager.default.removeItem(at: url)

        let manager = try env.manager()
        #expect(throws: VaultError.wrongPattern) { try manager.unlock(.pattern(BoltPattern(drawing: [5, 6, 7, 8, 9, 14]))) }
        let session = try manager.unlock(.pattern(env.pattern))
        let frame = try #require(try session.frames().first)
        #expect(try session.data(for: frame) == data)
        #expect(frame.meta.originalFilename == "photo.jpg")
    }

    @Test func nothingWaitsForICloud() throws {
        let env = try Env()
        let manager = try env.manager()
        let session = try MacVault.create(manager, pattern: env.pattern, name: "Main", role: .main)
        #expect(try add(env.file(Data([1, 2, 3])), to: session).syncState == .notBackedUp)
        #expect(try manager.unlock(.pattern(env.pattern)).meta.backupEnabled == false)
    }

    @Test func decryptedLeftoversAreClearedAtLaunch() throws {
        let env = try Env()
        let manager = try env.manager()
        let session = try MacVault.create(manager, pattern: env.pattern, name: "Main", role: .main)
        let temp = try session.decryptToTemp(add(env.file(Data([1, 2, 3])), to: session))
        #expect(FileManager.default.fileExists(atPath: temp.path))
        _ = try env.manager()
        #expect(!FileManager.default.fileExists(atPath: temp.path))
    }

    @Test(arguments: [0, 1, 1 << 20, (1 << 20) + 1])
    func matchingCopyPasses(size: Int) throws {
        let env = try Env()
        let manager = try env.manager()
        let session = try MacVault.create(manager, pattern: env.pattern, name: "Main", role: .main)
        let url = try env.file(SecureRandom.bytes(size))
        try VerifiedOriginal.check(url, against: add(url, to: session), in: session).confirmUnchanged()
    }

    @Test func differentCopyFails() throws {
        let env = try Env()
        let manager = try env.manager()
        let session = try MacVault.create(manager, pattern: env.pattern, name: "Main", role: .main)
        let url = try env.file(Data("one".utf8))
        let frame = try add(url, to: session)
        try Data("two".utf8).write(to: url)
        #expect(throws: OriginalError.doesNotMatch) { try VerifiedOriginal.check(url, against: frame, in: session) }
    }

    @Test func editAfterCheckIsNoticed() throws {
        let env = try Env()
        let manager = try env.manager()
        let session = try MacVault.create(manager, pattern: env.pattern, name: "Main", role: .main)
        let url = try env.file(Data("one".utf8))
        let verified = try VerifiedOriginal.check(url, against: add(url, to: session), in: session)
        // Same length, written in place, as an editor might.
        let handle = try FileHandle(forWritingTo: url)
        try handle.write(contentsOf: Data("two".utf8))
        try handle.close()
        #expect(throws: OriginalError.changedSinceCheck) { try verified.confirmUnchanged() }
    }

    @Test func foldersAndLinksAreRefused() throws {
        let env = try Env()
        let link = env.root.appendingPathComponent("link.jpg")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: env.file(Data([1])))
        #expect(throws: OriginalError.notARegularFile) { try VerifiedOriginal.requireRegularFile(link) }
        #expect(throws: OriginalError.notARegularFile) { try VerifiedOriginal.requireRegularFile(env.root) }
    }
}
