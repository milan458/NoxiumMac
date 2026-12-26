import AppKit
import AVFoundation
import MacCore
import SwiftUI
import UniformTypeIdentifiers
import VaultCrypto
import VaultMedia
import VaultStore

/// Everything about one open vault. Thrown away on locking.
@MainActor
final class LibraryModel: ObservableObject {
    enum Kind: CaseIterable {
        case all, photos, videos, files
        var title: String {
            switch self {
            case .all: return "All items"
            case .photos: return "Photos"
            case .videos: return "Videos"
            case .files: return "Files"
            }
        }
        var shortTitle: String { self == .all ? "All" : title }
        var symbol: String {
            switch self {
            case .all: return "square.grid.2x2"
            case .photos: return "photo"
            case .videos: return "video"
            case .files: return "doc.text"
            }
        }
        func includes(_ frame: Frame) -> Bool {
            switch self {
            case .all: return true
            case .photos: return frame.kind == .photo || frame.kind == .livePhoto
            case .videos: return frame.kind == .video
            case .files: return frame.kind == .document || frame.kind == .note
            }
        }
    }

    enum Place: Equatable { case kind(Kind), favourites, album(String), deleted }

    /// An album as listed in the sidebar. Albums can hold other albums, like folders.
    struct AlbumRow: Identifiable {
        var album: Roll
        var depth: Int
        var holdsAlbums: Bool
        var id: String { album.id }
    }

    enum Prompt: Equatable {
        case newAlbum(adding: [String], inside: String? = nil)
        case renameAlbum(id: String, name: String)
        case renameItem(id: String, name: String)
    }

    enum PatternPurpose: Equatable { case change, decoy, emergency }

    enum Sheet: Equatable {
        case settings
        case imported
        case prompt(Prompt)
        case pattern(PatternPurpose)
        case words(String)
        case confirm(Confirmation)
    }

    struct Confirmation: Equatable {
        var title: String
        var text: String
        var button: String
        var action: @MainActor () -> Void
        static func == (a: Confirmation, b: Confirmation) -> Bool { a.title == b.title && a.text == b.text }
    }

    struct ImportedFile: Identifiable {
        let id = UUID()
        var name: String
        var kind: ItemKind
        var size: Int
        /// Two for a Live Photo, one for anything else, none when it wasn't added.
        var originals: [VerifiedOriginal] = []
        var isInICloud = false
        var hasTags = false
        var problem: String?
    }

    struct ImportProgress: Equatable { var number: Int; var total: Int; var fraction: Double }

    let session: VaultSession
    let app: AppModel
    /// The session only borrows its manager, so this keeps it alive while any work here is running.
    private let manager: VaultManager?
    let thumbnails: ThumbnailCache

    @Published private(set) var frames: [Frame] = []
    @Published private(set) var deleted: [Frame] = []
    @Published private(set) var albums: [Roll] = []
    @Published private(set) var closedAlbums: Set<String> = []
    @Published private(set) var visible: [Frame] = []
    @Published private(set) var place: Place = .kind(.all)
    @Published private(set) var albumKind: Kind = .all
    @Published var search = "" { didSet { refreshVisible() } }
    @Published private(set) var sort: FrameSort
    @Published var selection: Set<String> = []
    @Published var isSearching = false
    @Published var sheet: Sheet?
    @Published private(set) var importing: ImportProgress?
    @Published private(set) var imported: [ImportedFile] = []
    @Published private(set) var toast: String?
    @Published private(set) var viewer: ViewerModel?
    @Published private(set) var hasRecoveryWords: Bool
    /// Goes up when files arrive from iCloud, so thumbnails that weren't there yet are tried again.
    @Published private(set) var arrivals = 0

    /// Columns in the grid, for moving up and down with the arrow keys.
    var columns = 4
    private var anchor: String?
    private var isClosed = false
    private var arriving: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?

    init(session: VaultSession, app: AppModel) {
        self.session = session
        self.app = app
        manager = app.manager
        thumbnails = ThumbnailCache(session: session)
        sort = session.meta.sort
        hasRecoveryWords = session.record.altWrappedVaultKey != nil
    }

    var isMain: Bool { session.meta.role == .main }
    var isPlaying: Bool { viewer?.isPlaying == true }

    func start() {
        session.onChange = { [weak self] _ in Task { @MainActor in self?.app.backup.changed(); self?.app.cloud.changed() } }
        _ = try? session.purgeExpired()
        reload()
        app.backup.changed()
        app.cloud.opened(session, arrived: { [weak self] in self?.arrived() }, copyIsGone: { [weak self] in self?.copyIsGone() })
        collectSealedFiles()
    }

    /// Keys, thumbnails and decrypted copies go; anything still importing stops after its current file.
    func close() {
        isClosed = true
        session.onChange = nil
        app.cloud.closed()
        arriving?.cancel()
        viewer?.close()
        viewer = nil
        thumbnails.clear()
        frames = []
        deleted = []
        visible = []
        imported = []
        session.close()
    }

    // MARK: What is shown

    func reload() {
        guard !isClosed else { return }
        do {
            let all = try session.frames(includeDeleted: true)
            frames = all.filter { !$0.isDeleted }
            deleted = all.filter(\.isDeleted).sorted { ($0.deletedAt ?? .distantPast) > ($1.deletedAt ?? .distantPast) }
            albums = try session.rolls()
        } catch {
            say(AppModel.text(for: error))
        }
        if case .album(let id) = place, !albums.contains(where: { $0.id == id }) { place = .kind(.all) }
        refreshVisible()
    }

    private func refreshVisible() {
        var list: [Frame]
        switch place {
        case .kind(let kind): list = frames.filter(kind.includes)
        case .favourites: list = frames.filter { $0.meta.isFavourite && albumKind.includes($0) }
        case .album(let id):
            let ids = Set([id] + albumsInside(id).map(\.id))
            list = frames.filter { $0.rollId.map(ids.contains) == true && albumKind.includes($0) }
        case .deleted: list = deleted
        }
        let words = search.split(separator: " ")
        if !words.isEmpty { list = list.filter { frame in words.allSatisfy { frame.meta.originalFilename.localizedCaseInsensitiveContains($0) } } }
        if place != .deleted {
            switch sort {
            case .name: list.sort { $0.meta.originalFilename.localizedStandardCompare($1.meta.originalFilename) == .orderedAscending }
            case .size: list.sort { $0.byteSize > $1.byteSize }
            case .dateTaken: list.sort { $0.sortDate > $1.sortDate }
            case .dateAdded, .custom: list.sort { ($0.meta.importDate, $0.position) > ($1.meta.importDate, $1.position) }
            }
        }
        visible = list
        selection.formIntersection(Set(list.map(\.id)))
    }

    func show(_ place: Place) {
        self.place = place
        albumKind = .all
        selection = []
        closeViewer()
        refreshVisible()
    }

    /// The buttons along the top: a kind within the open album, or the same as the sidebar.
    func filter(_ kind: Kind) {
        switch place {
        case .album, .favourites: albumKind = kind; refreshVisible()
        default: show(.kind(kind))
        }
    }

    var activeKind: Kind? {
        switch place {
        case .kind(let kind): return kind
        case .album, .favourites: return albumKind
        case .deleted: return nil
        }
    }

    var title: String {
        switch place {
        case .kind(let kind): return kind.title
        case .favourites: return "Favourites"
        case .album(let id): return albums.first { $0.id == id }?.meta.name ?? "Album"
        case .deleted: return "Recently Deleted"
        }
    }

    func count(_ kind: Kind) -> Int { frames.lazy.filter(kind.includes).count }

    var favouriteCount: Int { frames.lazy.filter(\.meta.isFavourite).count }

    func setSort(_ sort: FrameSort) {
        self.sort = sort
        try? session.updateMeta { $0.sort = sort }
        refreshVisible()
    }

    func say(_ text: String) {
        toast = text
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { toast = nil }
        }
    }

    private func attempt(_ work: () throws -> Void) {
        do { try work() } catch { say(AppModel.text(for: error)) }
        reload()
    }

    // MARK: Selecting

    func click(_ frame: Frame, flags: NSEvent.ModifierFlags) {
        isSearching = false
        if flags.contains(.command) {
            if selection.remove(frame.id) == nil { selection.insert(frame.id) }
        } else if flags.contains(.shift), let start = visible.firstIndex(where: { $0.id == anchor }), let end = visible.firstIndex(of: frame) {
            selection = Set(visible[min(start, end)...max(start, end)].map(\.id))
            return
        } else {
            selection = [frame.id]
        }
        anchor = frame.id
    }

    /// What a menu command on `frame` applies to: the selection when it's part of it.
    func targets(_ frame: Frame) -> [Frame] {
        selection.contains(frame.id) ? visible.filter { selection.contains($0.id) } : [frame]
    }

    private var selected: [Frame] { viewer.map { [$0.frame] } ?? visible.filter { selection.contains($0.id) } }

    private func moveSelection(by step: Int) {
        guard !visible.isEmpty else { return }
        let current = visible.firstIndex { $0.id == anchor && selection.contains($0.id) }
        let next = current.map { min(max($0 + step, 0), visible.count - 1) } ?? 0
        selection = [visible[next].id]
        anchor = visible[next].id
    }

    /// Returns true when the key was used.
    func handleKey(_ event: NSEvent, isTyping: Bool) -> Bool {
        let command = event.modifierFlags.contains(.command)
        let key = event.charactersIgnoringModifiers?.lowercased()
        if event.keyCode == 53 { // Escape
            if sheet != nil { closeSheet(); return true }
            if isSearching || !search.isEmpty { search = ""; isSearching = false; return true }
            if viewer != nil { closeViewer(); return true }
            return false
        }
        guard sheet == nil else { return false }
        if command, key == "k" { closeViewer(); isSearching = true; return true }
        guard !isTyping else { return false }
        if command, key == "a", viewer == nil { selection = Set(visible.map(\.id)); return true }
        switch event.keyCode {
        case 51 where command: moveToDeleted(selected); return true // Command-Delete
        case 123: step(-1); return true
        case 124: step(1); return true
        case 125 where viewer == nil: moveSelection(by: columns); return true
        case 126 where viewer == nil: moveSelection(by: -columns); return true
        case 49, 36: // Space, Return
            if let viewer {
                if viewer.togglePlay() { return true }
                if event.keyCode == 49 { closeViewer() }
            } else if let frame = selected.first {
                open(frame)
            }
            return true
        default: return false
        }
    }

    private func step(_ by: Int) {
        if let viewer { open(neighbour(of: viewer.frame, by: by) ?? viewer.frame) } else { moveSelection(by: by) }
    }

    func neighbour(of frame: Frame, by step: Int) -> Frame? {
        guard let index = visible.firstIndex(where: { $0.id == frame.id }), visible.indices.contains(index + step) else { return nil }
        return visible[index + step]
    }

    func closeSheet() {
        if sheet == .imported { imported = [] }
        sheet = nil
    }

    // MARK: Viewer

    func open(_ frame: Frame) {
        guard viewer?.frame.id != frame.id else { return }
        let showsDetails = viewer?.showsDetails ?? false
        viewer?.close()
        selection = [frame.id]
        anchor = frame.id
        let viewer = ViewerModel(frame: frame, session: session)
        viewer.showsDetails = showsDetails
        self.viewer = viewer
        if viewer.isWaiting { app.cloud.want(frame.id) }
        viewer.load { [weak self] in
            if self?.app.preferences.shouldExplain("quickLook") == true {
                self?.say("macOS needs a temporary decrypted copy to show this kind of file. NoxiumVault deletes it when you close it or lock.")
            }
        }
    }

    func closeViewer() {
        viewer?.close()
        viewer = nil
    }

    // MARK: Adding

    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        add(panel.urls)
    }

    func add(_ urls: [URL]) {
        guard !urls.isEmpty, importing == nil else { return }
        closeViewer()
        importing = ImportProgress(number: 1, total: 1, fraction: 0)
        var album: String?
        if case .album(let id) = place { album = id }
        // New items aren't favourites, so show them where they'll appear.
        if place == .favourites { show(.kind(.all)) }
        Task {
            let files = await Task.detached { await LivePhotos.group(ImportService.expand(urls)) }.value
            var results: [ImportedFile] = []
            for (index, item) in files.enumerated() {
                guard !isClosed else { return }
                importing = ImportProgress(number: index + 1, total: files.count, fraction: 0)
                results.append(await importOne(item, album: album))
                if index % 20 == 19 { reload() }
            }
            guard !isClosed else { return }
            importing = nil
            reload()
            imported = results
            if results.isEmpty { say("There was nothing to add.") } else { sheet = .imported }
        }
    }

    private func importOne(_ item: LivePhotos.Item, album: String?) async -> ImportedFile {
        let url = item.url
        let both = [url, item.video].compactMap { $0 }
        let size = both.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        var result = ImportedFile(name: url.lastPathComponent, kind: .document, size: size)
        let session = session
        let limits = app.licence.limits
        let report: @Sendable (Double) -> Void = { value in
            Task { @MainActor [weak self] in self?.importing?.fraction = value }
        }
        do {
            for file in both { try VerifiedOriginal.requireRegularFile(file) }
            let frame = try await ImportService.importFile(ImportSource(url: url, pairedVideo: item.video), into: session, rollId: album, limits: limits, progress: report)
            result.kind = frame.kind
            result.originals = try await Task.detached(priority: .userInitiated) {
                do {
                    let picture = try VerifiedOriginal.check(url, against: frame, in: session)
                    guard let video = item.video else { return [picture] }
                    return [picture, try VerifiedOriginal.checkVideo(video, against: frame, in: session)]
                } catch {
                    // Don't keep a copy that can't be shown to match. The original is untouched.
                    try? session.eraseNow([frame.id])
                    throw error
                }
            }.value
            result.isInICloud = both.contains { (try? $0.resourceValues(forKeys: [.isUbiquitousItemKey]).isUbiquitousItem) == true }
            result.hasTags = both.contains(where: FinderTags.has)
        } catch {
            result.problem = AppModel.text(for: error)
        }
        return result
    }

    func moveOriginalsToTrash() {
        let items = imported.map(\.originals)
        closeSheet()
        var moved = 0
        for originals in items {
            // A Live Photo's two files go together or not at all if either has changed.
            guard (try? originals.forEach { try $0.confirmUnchanged() }) != nil else { continue }
            for original in originals where (try? FileManager.default.trashItem(at: original.url, resultingItemURL: nil)) != nil { moved += 1 }
        }
        let failed = items.joined().count - moved
        say(failed == 0 ? "\(moved) moved to the Trash" : "\(moved) moved to the Trash. \(failed) couldn't be moved and were left where they are.")
    }

    /// Files dropped on the menu bar while locked. Only the main vault can open them.
    func collectSealedFiles() {
        let inbox = app.inbox
        let session = session
        let limits = app.licence.limits
        Task {
            do {
                guard let key = try inbox.privateKey(for: session) else { return }
                var added = 0
                for item in inbox.waiting() {
                    guard !isClosed else { return }
                    try await Task.detached(priority: .userInitiated) {
                        var folder: URL?
                        defer { if let folder { try? FileManager.default.removeItem(at: folder) } }
                        let opened = try inbox.open(item, with: key) { name in
                            let url = try session.files.makeTempURL(filename: name)
                            folder = url.deletingLastPathComponent()
                            return url
                        }
                        let source = ImportSource(url: opened.url, filename: opened.manifest.originalFilename, type: UTType(opened.manifest.uti))
                        let frame = try await ImportService.importFile(source, into: session, rollId: nil, limits: limits) { _ in }
                        _ = try VerifiedOriginal.check(opened.url, against: frame, in: session)
                        inbox.remove(item)
                    }.value
                    added += 1
                }
                if added > 0 { reload(); say("Sealed files added") }
            } catch {
                guard !isClosed else { return }
                reload()
                say("Some sealed files are still waiting: \(AppModel.text(for: error))")
            }
        }
    }

    // MARK: Export

    func exportSelected() { export(selected) }

    func export(_ frames: [Frame]) {
        guard !frames.isEmpty else { return }
        if app.preferences.shouldExplain("export") {
            sheet = .confirm(Confirmation(title: "Exported files aren't encrypted",
                                          text: "Exporting makes an ordinary copy that anyone using this Mac can open. The encrypted one stays in your vault.",
                                          button: "Choose a folder") { [weak self] in self?.chooseExportFolder(frames) })
        } else {
            chooseExportFolder(frames)
        }
    }

    private func chooseExportFolder(_ frames: [Frame]) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Export Here"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let session = session
        Task {
            do {
                try await Task.detached(priority: .userInitiated) { for frame in frames { try Exporter.export(frame, from: session, to: folder) } }.value
                say("\(frames.count) exported, not encrypted")
            } catch {
                say("Export stopped: \(AppModel.text(for: error))")
            }
        }
    }

    /// Dragging out to Finder or another app. The copy is only decrypted when it's dropped.
    func dragProvider(for frame: Frame) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.suggestedName = (frame.meta.originalFilename as NSString).deletingPathExtension
        let session = session
        provider.registerFileRepresentation(forTypeIdentifier: UTType(frame.meta.uti)?.identifier ?? UTType.data.identifier, visibility: .all) { done in
            do { done(try session.decryptToTemp(frame), false, nil) } catch { done(nil, false, error) }
            return nil
        }
        if app.preferences.shouldExplain("drag") { say("Dragging a file out makes an ordinary copy that isn't encrypted.") }
        return provider
    }

    // MARK: Changing items and albums

    func moveToDeleted(_ frames: [Frame]) {
        guard !frames.isEmpty else { return }
        if place == .deleted { confirmErase(frames); return }
        closeViewer()
        attempt { try session.delete(frames.map(\.id)) }
        say("Moved to Recently Deleted for 30 days")
    }

    func recover(_ frames: [Frame]) {
        closeViewer()
        attempt { try session.restore(frames.map(\.id)) }
    }

    func confirmErase(_ frames: [Frame]) {
        sheet = .confirm(Confirmation(title: "Delete \(frames.count == 1 ? "this item" : "\(frames.count) items") for good?",
                                      text: "This can't be undone. They also leave your backup the next time it runs." + (app.cloud.isOn ? " On your other Macs they move to Recently Deleted." : ""),
                                      button: "Delete for good") { [weak self] in
            self?.closeViewer()
            self?.attempt { try self?.session.eraseNow(frames.map(\.id)) }
        })
    }

    func move(_ frames: [Frame], toAlbum album: String?) {
        attempt { try session.move(frames, toRoll: album) }
    }

    // MARK: Favourites and albums

    /// Adds them, or removes them when they are all favourites already.
    func toggleFavourite(_ frames: [Frame]) {
        guard !frames.isEmpty, place != .deleted else { return }
        let isOn = !frames.allSatisfy { isFavourite($0) }
        attempt { try session.setFavourite(frames.map(\.id), isOn) }
    }

    func toggleFavouriteSelected() { toggleFavourite(selected) }

    /// Looked up, because an open viewer holds the item as it was when opened.
    func isFavourite(_ frame: Frame) -> Bool { (frames.first { $0.id == frame.id } ?? frame).meta.isFavourite }

    private func children(of parent: String?) -> [Roll] {
        let ids = Set(albums.map(\.id))
        return albums.filter { album in album.parentRollId.flatMap { ids.contains($0) ? $0 : nil } == parent }
            .sorted { $0.meta.name.localizedStandardCompare($1.meta.name) == .orderedAscending }
    }

    /// Every album under `parent`, in order, each followed by its own.
    func outline(under parent: String? = nil, depth: Int = 0, isWhole: Bool = true) -> [AlbumRow] {
        children(of: parent).flatMap { album -> [AlbumRow] in
            let row = AlbumRow(album: album, depth: depth, holdsAlbums: !children(of: album.id).isEmpty)
            return [row] + (isWhole || !closedAlbums.contains(album.id) ? outline(under: album.id, depth: depth + 1, isWhole: isWhole) : [])
        }
    }

    func albumsInside(_ id: String) -> [Roll] { outline(under: id).map(\.album) }

    func toggleClosed(_ id: String) {
        if closedAlbums.remove(id) == nil { closedAlbums.insert(id) }
    }

    func moveAlbum(_ album: Roll, inside parent: String?) {
        attempt { try session.moveRoll(album.id, toParent: parent) }
        if let parent { closedAlbums.remove(parent) }
    }

    func deleteAlbum(_ album: Roll) {
        sheet = .confirm(Confirmation(title: "Delete the album “\(album.meta.name)”?", text: "Its items stay in your vault, and so do any albums inside it.", button: "Delete album") { [weak self] in
            guard let self else { return }
            attempt {
                // Moved out first: deleting an album also takes the items out of the albums inside it.
                for inner in self.children(of: album.id) { try self.session.moveRoll(inner.id, toParent: album.parentRollId) }
                try self.session.deleteRoll(album.id, keepFrames: true)
            }
        })
    }

    func answer(_ prompt: Prompt, with text: String) {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        sheet = nil
        guard !name.isEmpty else { return }
        attempt {
            switch prompt {
            case .newAlbum(let ids, let parent):
                let album = try session.createRoll(name: name, parentRollId: parent)
                if let parent { closedAlbums.remove(parent) }
                if !ids.isEmpty { try session.move(try session.frames(ids: ids), toRoll: album.id) }
            case .renameAlbum(let id, _):
                try session.updateRoll(id) { $0.name = name }
            case .renameItem(let id, let old):
                let ext = (old as NSString).pathExtension
                let full = ext.isEmpty || name.lowercased().hasSuffix("." + ext.lowercased()) ? name : "\(name).\(ext)"
                try session.update(id) { meta in
                    meta.originalFilename = full
                    meta.name = (full as NSString).deletingPathExtension
                }
            }
        }
    }

    // MARK: Settings

    /// Returns a message when the pattern can't be used.
    func setPattern(_ pattern: BoltPattern, for purpose: PatternPurpose, erasingICloud: Bool = false) async -> String? {
        guard let manager else { return nil }
        let session = session
        let isLimited = !app.licence.isLicensed
        do {
            try await Task.detached(priority: .userInitiated) {
                switch purpose {
                case .change:
                    try manager.changePattern(of: session, to: pattern)
                case .decoy:
                    if isLimited, manager.otherVaultCount(excluding: session.vaultId) >= FreeLimits.decoys { throw LimitReached() }
                    try MacVault.create(manager, pattern: pattern, role: .decoy).close()
                case .emergency:
                    let empty = try MacVault.create(manager, pattern: pattern, role: .duress)
                    if erasingICloud { try empty.updateMeta { $0.duressScope = .deviceAndICloud } }
                    empty.close()
                }
            }.value
            sheet = nil
            app.backup.changed()
            switch purpose {
            case .change: say("Your pattern is changed")
            case .decoy: say("Decoy vault ready. Lock, then draw its pattern to open it.")
            case .emergency: say("Emergency erase pattern set")
            }
            return nil
        } catch is LimitReached {
            return "The free version includes one decoy vault. A licence removes the limit: see Settings."
        } catch {
            return AppModel.text(for: error)
        }
    }

    private struct LimitReached: Error {}

    func setRecoveryWords(_ phrase: String) {
        guard let manager else { return }
        let session = session
        Task {
            do {
                try await Task.detached { try manager.setPassphrase(of: session, to: phrase) }.value
                hasRecoveryWords = true
                sheet = nil
                say("Your new recovery words are set. The old ones no longer work.")
            } catch {
                say(AppModel.text(for: error))
            }
        }
    }

    func confirmEraseVault() {
        sheet = .confirm(Confirmation(title: "Erase this vault?",
                                      text: "Everything in the vault you're in now is deleted from this Mac for good. A backup keeps its copy only until it next runs."
                                          + (app.cloud.isOn ? " The iCloud copy stays. To delete that too, cancel and choose Delete the iCloud copy first." : ""),
                                      button: "Erase this vault") { [weak self] in
            guard let self, let manager = self.manager else { return }
            let wasMain = self.isMain
            do {
                try manager.eraseVault(id: self.session.vaultId, deleteFromICloud: false)
                try manager.database.compact()
                self.app.vaultErased(self.session.vaultId, wasMain: wasMain)
            } catch {
                self.say(AppModel.text(for: error))
            }
        })
    }

    // MARK: iCloud

    func confirmICloud(_ on: Bool) {
        if on {
            sheet = .confirm(Confirmation(title: "Keep this vault in iCloud?",
                                          text: "An encrypted copy goes to your own iCloud and uses its storage. Open it on another Mac with the same pattern, and both stay the same. Apple and NoxiumVault can't open it, but Apple can tell how many items there are, whether each is a photo, video or file, how big they are and when they change.",
                                          button: "Turn on") { [weak self] in self?.turnOnICloud() })
        } else {
            sheet = .confirm(Confirmation(title: "Turn off iCloud for this vault?",
                                          text: "This Mac stops syncing and keeps everything it has. The iCloud copy stays as it is now, for your other Macs.",
                                          button: "Turn off") { [weak self] in self?.turnOffICloud(deletingCopy: false) })
        }
    }

    func confirmDeleteICloudCopy() {
        sheet = .confirm(Confirmation(title: "Delete the iCloud copy?",
                                      text: "This vault's encrypted copy is deleted from iCloud for good. This Mac keeps the vault. Your other Macs keep what they have and stop syncing.",
                                      button: "Delete the copy") { [weak self] in self?.turnOffICloud(deletingCopy: true) })
    }

    func turnOnICloud() {
        Task {
            let problem = await app.cloud.turnOn()
            if !isClosed { say(problem ?? "iCloud is on for this vault") }
        }
    }

    func turnOffICloud(deletingCopy: Bool) {
        Task {
            let problem = await app.cloud.turnOff(deletingCopy: deletingCopy)
            if !isClosed { say(problem ?? (deletingCopy ? "The iCloud copy will be deleted as soon as this Mac is online" : "iCloud is off for this vault")) }
        }
    }

    /// Files and changes from another Mac. They come in bursts, so the list is refreshed every so often.
    private func arrived() {
        guard arriving == nil, !isClosed else { return }
        arriving = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !isClosed else { return }
            arriving = nil
            reload()
            arrivals += 1
            hasRecoveryWords = session.record.altWrappedVaultKey != nil
            if let viewer, viewer.isWaiting, let frame = frames.first(where: { $0.id == viewer.frame.id }), session.isOriginalAvailable(frame) {
                closeViewer()
                open(frame)
            }
        }
    }

    private func copyIsGone() {
        guard !isClosed else { return }
        reload()
        sheet = .confirm(Confirmation(title: "This vault's iCloud copy was deleted",
                                      text: "It was deleted on another Mac or in iCloud settings. This Mac still has its own copy, and iCloud is now off for this vault. Cancel to keep it here, or erase it from this Mac too.",
                                      button: "Erase from this Mac…") { [weak self] in self?.confirmEraseVault() })
    }

    func checkVault() {
        say("Checking every file…")
        let session = session
        Task {
            do {
                let damaged = try await Task.detached(priority: .userInitiated) { try session.damagedCount() }.value
                say(damaged == 0 ? "Every file in this vault is intact" : "\(damaged) files are damaged or missing")
            } catch {
                say(AppModel.text(for: error))
            }
        }
    }
}
