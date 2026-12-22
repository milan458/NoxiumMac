import Foundation
import VaultCrypto
@testable import VaultStore

final class TestEnvironment {
    let directory: URL
    let database: AppDatabase
    let files: FileStore
    let manager: VaultManager
    var clock = Date(timeIntervalSince1970: 1_750_000_000)

    init(onDisk: Bool = false) throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("darkroom-tests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        database = onDisk ? try AppDatabase.open(at: directory.appendingPathComponent("db.sqlite")) : try AppDatabase.inMemory()
        files = try FileStore(root: directory.appendingPathComponent("Vaults"), tempRoot: directory.appendingPathComponent("Temp"))
        manager = VaultManager(database: database, files: files, kdfParams: .fastForTesting)
        let box = ClockBox(self)
        manager.now = { box.env?.clock ?? Date() }
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    func writeTempFile(_ data: Data, name: String = "file.bin") throws -> URL {
        let url = directory.appendingPathComponent(UUID().uuidString + "-" + name)
        try data.write(to: url)
        return url
    }
}

final class ClockBox: @unchecked Sendable {
    weak var env: TestEnvironment?
    init(_ env: TestEnvironment) { self.env = env }
}

enum Patterns {
    static let main = BoltPattern(drawing: [20, 16, 11, 7, 8, 4])
    static let decoy = BoltPattern(drawing: [0, 1, 2, 7, 12, 17])
    static let duress = BoltPattern(drawing: [24, 23, 22, 17, 12, 7])
    static let wrong = BoltPattern(drawing: [5, 6, 7, 8, 9, 14])
    static let roll = BoltPattern(drawing: [10, 11, 12, 13, 14, 19])
}
