import Foundation
import UniformTypeIdentifiers
import VaultStore

/// One file in the develop (import) queue.
public struct DevelopJob: Identifiable, Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case waiting
        case encrypting(Double)
        case sealed
        case failed(String)
    }

    public var id: String
    public var name: String
    public var state: State
    public var frameId: String?
    public var sourceAssetId: String?

    public init(id: String = UUID().uuidString, name: String, state: State = .waiting, sourceAssetId: String? = nil) {
        self.id = id
        self.name = name
        self.state = state
        self.sourceAssetId = sourceAssetId
    }
}

/// A file to import. The URL must stay readable until the job finishes.
public struct ImportSource: Sendable {
    public var url: URL
    public var filename: String
    public var type: UTType?
    public var pairedVideo: URL?
    public var sourceAssetId: String?
    /// Delete `url` (and `pairedVideo`) when done — for temp copies we made.
    public var removeAfterImport: Bool

    public init(url: URL, filename: String? = nil, type: UTType? = nil, pairedVideo: URL? = nil, sourceAssetId: String? = nil, removeAfterImport: Bool = false) {
        self.url = url
        self.filename = filename ?? url.lastPathComponent
        self.type = type
        self.pairedVideo = pairedVideo
        self.sourceAssetId = sourceAssetId
        self.removeAfterImport = removeAfterImport
    }
}

/// Encrypts files into a vault one by one, reporting per-file progress.
public enum ImportService {
    /// Expands folders (Files import) into their files, skipping hidden ones.
    public static func expand(_ urls: [URL]) -> [URL] {
        urls.flatMap { url -> [URL] in
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return [] }
            guard isDirectory.boolValue else { return [url] }
            let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles, .skipsPackageDescendants])
            return (enumerator?.allObjects as? [URL] ?? []).filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
        }
    }

    /// Imports one source. Throws on failure; the source file is never touched unless `removeAfterImport`.
    public static func importFile(_ source: ImportSource, into session: VaultSession, rollId: String?, limits: FrameLimits?, progress: @escaping @Sendable (Double) -> Void) async throws -> Frame {
        defer {
            if source.removeAfterImport {
                try? FileManager.default.removeItem(at: source.url)
                if let paired = source.pairedVideo { try? FileManager.default.removeItem(at: paired) }
            }
        }
        let type = source.type ?? UTType(filenameExtension: (source.filename as NSString).pathExtension)
        let info = await MediaInspector.inspect(source.url, typeHint: type)
        var input = NewFrame(kind: source.pairedVideo != nil ? .livePhoto : info.kind, source: .file(source.url), originalFilename: source.filename, uti: info.uti)
        input.thumbnail = info.thumbnail
        input.width = info.width
        input.height = info.height
        input.duration = info.duration
        input.captureDate = info.captureDate ?? Self.fileDate(source.url)
        input.location = info.location
        input.pairedVideo = source.pairedVideo
        input.sourceAssetId = source.sourceAssetId
        input.rollId = rollId
        let task = Task.detached(priority: .userInitiated) {
            try session.add(input, limits: limits, progress: progress)
        }
        return try await task.value
    }

    static func fileDate(_ url: URL) -> Date? {
        let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        return values?.creationDate ?? values?.contentModificationDate
    }
}
