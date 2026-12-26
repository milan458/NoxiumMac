import Foundation
import GRDB
import VaultCrypto
import VaultStore

public enum BackupError: Error, Equatable, Sendable {
    case notABackup
    case madeByNewerVersion
    case nothingToBackUp
    case libraryNotEmpty
    case incomplete
}

/// An encrypted copy of the whole library in a folder the person picks.
///
/// Files are copied exactly as stored, already encrypted, and never change once written. A run adds
/// the new files first, then swaps in the new database, then removes files nothing refers to. So a
/// run that stops at any point leaves the previous backup complete.
public enum VaultBackup {
    public static let folderName = "NoxiumVault Backup"
    /// What the folder was called before the app was renamed. Those backups carry on where they are.
    static let oldFolderName = "Noxium Backup"
    static let infoName = "backup.json"
    static let format = 1

    struct Info: Codable {
        var format: Int
        var libraryId: String
        var date: Date
    }

    public struct Summary: Sendable, Equatable {
        public var date: Date
        public var copied: Int
        /// Files the library itself is missing.
        public var missing: Int
    }

    static func info(in folder: URL) -> Info? {
        (try? Data(contentsOf: folder.appendingPathComponent(infoName))).flatMap { try? JSONDecoder().decode(Info.self, from: $0) }
    }

    /// The folder inside `parent` this library backs up to: its own from before, or a new name.
    /// Never a folder holding another library's backup.
    static func folder(in parent: URL, libraryId: String) -> URL {
        func url(_ name: String, _ number: Int) -> URL {
            parent.appendingPathComponent(number == 1 ? name : "\(name) \(number)", isDirectory: true)
        }
        for number in 1... {
            let old = url(oldFolderName, number)
            if info(in: old)?.libraryId == libraryId { return old }
            if !FileManager.default.fileExists(atPath: old.path) { break }
        }
        for number in 1... {
            let new = url(folderName, number)
            if !FileManager.default.fileExists(atPath: new.path) || info(in: new)?.libraryId == libraryId { return new }
        }
        fatalError("unreachable")
    }

    @discardableResult
    public static func run(_ manager: VaultManager, into parent: URL, now: Date = Date(), progress: ((Double) -> Void)? = nil) throws -> Summary {
        let fm = FileManager.default
        guard manager.hasAnyVault, let device = try manager.device() else { throw BackupError.nothingToBackUp }
        let folder = folder(in: parent, libraryId: device.id)
        let filesFolder = folder.appendingPathComponent(MacVault.filesName, isDirectory: true)
        try fm.createDirectory(at: filesFolder, withIntermediateDirectories: true)
        // Claims a new folder for this library, so a first run that stops can carry on later.
        if info(in: folder) == nil { try write(Info(format: format, libraryId: device.id, date: .distantPast), to: folder) }

        // One consistent moment of the database; everything it refers to is copied before it is used.
        let snapshot = try manager.files.makeTempURL(filename: MacVault.databaseName)
        defer { try? fm.removeItem(at: snapshot.deletingLastPathComponent()) }
        try manager.database.writer.writeWithoutTransaction { try $0.execute(sql: "VACUUM INTO ?", arguments: [snapshot.path]) }
        let refs = try references(inDatabaseAt: snapshot)

        var copied = 0
        var missing = 0
        for (index, ref) in refs.enumerated() {
            progress?(Double(index) / Double(max(refs.count, 1)))
            let source = manager.files.root.appendingPathComponent(ref.name)
            guard let size = fileSize(source) else {
                if ref.required { missing += 1 }
                continue
            }
            let destination = filesFolder.appendingPathComponent(ref.name)
            if fileSize(destination) == size { continue }
            try copy(source, to: destination, size: size)
            copied += 1
        }

        try copy(snapshot, to: folder.appendingPathComponent(MacVault.databaseName), size: fileSize(snapshot) ?? -1)
        try write(Info(format: format, libraryId: device.id, date: now), to: folder)

        let keep = Set(refs.map(\.name))
        for name in try fm.contentsOfDirectory(atPath: filesFolder.path) where !keep.contains(name) {
            try? fm.removeItem(at: filesFolder.appendingPathComponent(name))
        }
        progress?(1)
        return Summary(date: now, copied: copied, missing: missing)
    }

    // MARK: Pieces shared with restoring

    static func references(inDatabaseAt url: URL) throws -> [(name: String, required: Bool)] {
        let queue = try DatabaseQueue(path: url.path)
        defer { try? queue.close() }
        return try queue.read { db in
            try ItemRecord.fetchAll(db).flatMap { item -> [(name: String, required: Bool)] in
                // Still downloading from iCloud isn't missing.
                [(item.fileRef, item.syncState != .remoteOnly), (VaultSession.pairedRef(for: item.fileRef), false)] + (item.thumbRef.map { [($0, item.syncState != .remoteOnly)] } ?? [])
            }
        }
    }

    static func fileSize(_ url: URL) -> Int? {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue
    }

    /// Copies beside the destination, checks the size, flushes to disk, then swaps it in.
    static func copy(_ source: URL, to destination: URL, size: Int) throws {
        let fm = FileManager.default
        let partial = destination.appendingPathExtension("partial")
        try? fm.removeItem(at: partial)
        do {
            try fm.copyItem(at: source, to: partial)
            guard fileSize(partial) == size else { throw BackupError.incomplete }
            let handle = try FileHandle(forUpdating: partial)
            try handle.synchronize()
            try handle.close()
            guard rename(partial.path, destination.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        } catch {
            try? fm.removeItem(at: partial)
            throw error
        }
    }

    private static func write(_ info: Info, to folder: URL) throws {
        try JSONEncoder().encode(info).write(to: folder.appendingPathComponent(infoName), options: .atomic)
    }
}

/// Opening a backup on a Mac with no vaults yet. Nothing is installed until a pattern or recovery
/// phrase opens something in it. The backup itself is only read.
public final class BackupRestore {
    private let backup: URL
    private let staging: URL
    private let manager: VaultManager

    /// `chosen` may be the backup folder itself or the folder that holds it.
    public init(from chosen: URL, staging: URL) throws {
        let fm = FileManager.default
        let candidates = [chosen] + [VaultBackup.folderName, VaultBackup.oldFolderName].map { chosen.appendingPathComponent($0, isDirectory: true) }
        guard let backup = candidates.first(where: { fm.fileExists(atPath: $0.appendingPathComponent(MacVault.databaseName).path) }) else {
            throw BackupError.notABackup
        }
        if let info = VaultBackup.info(in: backup), info.format > VaultBackup.format { throw BackupError.madeByNewerVersion }
        self.backup = backup
        self.staging = staging
        try? fm.removeItem(at: staging)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        try fm.copyItem(at: backup.appendingPathComponent(MacVault.databaseName), to: staging.appendingPathComponent(MacVault.databaseName))
        let files = try FileStore(root: staging.appendingPathComponent(MacVault.filesName, isDirectory: true), layout: .flat)
        manager = VaultManager(database: try AppDatabase.open(at: staging.appendingPathComponent(MacVault.databaseName)), files: files)
    }

    /// Only checks: drawing an emergency pattern here erases nothing.
    public func opens(_ secret: UnlockSecret) throws -> Bool { try manager.secretOpensAnyVault(secret) }

    /// Copies every file, then puts the finished library at `root`. Returns how many files the backup lacks.
    /// The caller must have closed any library open at `root`.
    public func install(at root: URL, progress: ((Double) -> Void)? = nil) throws -> Int {
        let fm = FileManager.default
        try MacVault.renewIdentity(manager)
        try manager.database.writer.write { try $0.execute(sql: "DELETE FROM failedLogin") }
        try manager.database.writer.close()
        let refs = try VaultBackup.references(inDatabaseAt: staging.appendingPathComponent(MacVault.databaseName))
        var missing = 0
        for (index, ref) in refs.enumerated() {
            progress?(Double(index) / Double(max(refs.count, 1)))
            let source = backup.appendingPathComponent(MacVault.filesName).appendingPathComponent(ref.name)
            guard let size = VaultBackup.fileSize(source) else {
                if ref.required { missing += 1 }
                continue
            }
            try VaultBackup.copy(source, to: staging.appendingPathComponent(MacVault.filesName).appendingPathComponent(ref.name), size: size)
        }
        if fm.fileExists(atPath: root.path) {
            // Never replace a library that has vaults in it.
            let existing = try MacVault.manager(in: root)
            let hasVaults = existing.hasAnyVault
            try existing.database.writer.close()
            guard !hasVaults else { throw BackupError.libraryNotEmpty }
            try fm.removeItem(at: root)
        }
        try fm.moveItem(at: staging, to: root)
        progress?(1)
        return missing
    }

    public func cancel() {
        try? manager.database.writer.close()
        try? FileManager.default.removeItem(at: staging)
    }
}
