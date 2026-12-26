import AVFoundation
import MacCore
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import VaultCrypto
import VaultStore
import XCTest
@testable import NoxiumMac

/// Uses the app the way a person would, in a throwaway folder, through the real window. When
/// `SHOTS` is set it also asks `scripts/app-tests.sh` for a screenshot of each screen.
@MainActor
final class AppFlowTests: XCTestCase {
    private var folder: URL!
    private var defaults: UserDefaults!
    private var windows: WindowController?
    private var backdrop: NSWindow?
    private let suite = "noxium-tests"

    private let main = BoltPattern(drawing: [16, 11, 6, 12, 18, 13, 8])
    private let decoy = BoltPattern(drawing: [0, 1, 2, 3, 4, 9])
    private let emergency = BoltPattern(drawing: [20, 21, 22, 23, 24, 19])
    private let other = BoltPattern(drawing: [0, 5, 10, 15, 20, 21])

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("NoxiumTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() async throws {
        windows?.window.orderOut(nil)
        backdrop?.orderOut(nil)
        try? FileManager.default.removeItem(at: folder)
    }

    private func makeModel(_ name: String = "Mac", iCloud: CloudDatabase? = nil) -> AppModel {
        AppModel(root: folder.appendingPathComponent(name), defaults: defaults, kdfParams: KDFParams(opsLimit: 1, memLimit: 8 * 1024 * 1024), iCloud: iCloud)
    }

    private func open(_ model: AppModel) {
        model.preferences.hidesFromCapture = false
        Glass.alwaysClear = true
        // Something colourful behind the glass.
        let screen = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1024, height: 768)
        let wall = NSWindow(contentRect: screen, styleMask: .borderless, backing: .buffered, defer: false)
        wall.isReleasedWhenClosed = false
        wall.contentView = NSHostingView(rootView: LinearGradient(colors: [.blue, .teal, .orange, .pink], startPoint: .topLeading, endPoint: .bottomTrailing))
        wall.orderFront(nil)
        backdrop = wall
        windows = WindowController(model: model)
        windows?.show()
    }

    private func wait(_ what: String, seconds: Double = 30, _ isDone: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !isDone() {
            guard Date() < end else { XCTFail("Timed out: \(what)"); throw CancellationError() }
            try await Task.sleep(for: .milliseconds(30))
        }
    }

    private func shot(_ name: String) async throws {
        guard let path = ProcessInfo.processInfo.environment["SHOTS"] else { return }
        try await Task.sleep(for: .milliseconds(900))
        let request = URL(fileURLWithPath: path).appendingPathComponent(name + ".request")
        try Data().write(to: request)
        try await wait("screenshot \(name)", seconds: 15) { !FileManager.default.fileExists(atPath: request.path) }
    }

    /// Draws once the pad is ready for it.
    private func draw(_ pattern: BoltPattern, _ model: AppModel) async throws {
        try await wait("the pad") { model.pad == .idle && !model.isBusy }
        model.drew(pattern)
    }

    private func unlock(_ pattern: BoltPattern, _ model: AppModel) async throws -> LibraryModel {
        try await draw(pattern, model)
        try await wait("unlocking") { model.stage == .open }
        return try XCTUnwrap(model.library)
    }

    private func setUpVault(_ model: AppModel, shots: Bool = false) async throws -> String {
        if shots { try await shot("01-welcome") }
        model.startNewPattern()
        if shots { try await shot("02-new-pattern") }
        try await draw(main, model)
        try await draw(main, model)
        var phrase = ""
        try await wait("the recovery words") { if case .words(let words) = model.stage { phrase = words; return true } else { return false } }
        XCTAssertEqual(RecoveryPhrase.words(in: phrase).count, 8)
        if shots { try await shot("03-words") }
        model.savedWords(phrase)
        if shots { try await shot("04-check-words") }
        model.confirmWords(phrase, answers: [0: "wrong", 3: "wrong"])
        XCTAssertFalse(model.message.isEmpty)
        let words = RecoveryPhrase.words(in: phrase)
        model.confirmWords(phrase, answers: [2: " \(words[2].uppercased()) ", 6: words[6]])
        try await wait("the backup step") { model.stage == .chooseBackup }
        if shots { try await shot("05-choose-backup") }
        model.finishSetup()
        XCTAssertEqual(model.stage, .open)
        return phrase
    }

    // MARK: Sample files

    private func samples() async throws -> [URL] {
        let source = folder.appendingPathComponent("Originals")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        var urls: [URL] = []
        for index in 0..<8 {
            let url = source.appendingPathComponent("Photo \(index + 1).png")
            try picture(index, size: CGSize(width: 1200, height: 800)).write(to: url)
            urls.append(url)
        }
        let text = source.appendingPathComponent("Notes.txt")
        try Data("Remember the milk.\n".utf8).write(to: text)
        let pdf = source.appendingPathComponent("Lease.pdf")
        let document = PDFDocument()
        document.insert(try XCTUnwrap(PDFPage(image: try XCTUnwrap(NSImage(data: picture(3, size: CGSize(width: 600, height: 800)))))), at: 0)
        XCTAssertTrue(document.write(to: pdf))
        let movie = source.appendingPathComponent("Clip.mov")
        try await makeMovie(movie)
        return urls + [text, pdf, movie]
    }

    private func picture(_ index: Int, size: CGSize) throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8, samplesPerPixel: 4,
                                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let hue = CGFloat(index) / 9
        NSGradient(starting: NSColor(hue: hue, saturation: 0.5, brightness: 0.9, alpha: 1), ending: NSColor(hue: hue + 0.1, saturation: 0.7, brightness: 0.3, alpha: 1))?
            .draw(in: NSRect(origin: .zero, size: size), angle: 60)
        NSGraphicsContext.restoreGraphicsState()
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    private func makeMovie(_ url: URL, liveID: String? = nil) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        if let liveID {
            let item = AVMutableMetadataItem()
            item.identifier = .quickTimeMetadataContentIdentifier
            item.dataType = kCMMetadataBaseDataType_UTF8 as String
            item.value = liveID as NSString
            writer.metadata = [item]
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 640, AVVideoHeightKey: 360])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 640, kCVPixelBufferHeightKey as String: 360,
        ])
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<60 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, 640, 360, kCVPixelFormatType_32BGRA, nil, &buffer)
            let pixels = try XCTUnwrap(buffer)
            CVPixelBufferLockBaseAddress(pixels, [])
            memset(CVPixelBufferGetBaseAddress(pixels), Int32(60 + frame * 3), CVPixelBufferGetDataSize(pixels))
            CVPixelBufferUnlockBaseAddress(pixels, [])
            adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30))
        }
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)
    }

    private func add(_ urls: [URL], to library: LibraryModel) async throws {
        library.add(urls)
        try await wait("the import", seconds: 60) { library.sheet == .imported }
        XCTAssertEqual(library.imported.compactMap(\.problem), [])
        XCTAssertEqual(library.imported.flatMap(\.originals).count, urls.count)
    }

    // MARK: Tests

    func testWholeApp() async throws {
        let model = makeModel()
        open(model)
        let phrase = try await setUpVault(model, shots: true)
        var library = try XCTUnwrap(model.library)
        try await shot("06-empty-library")

        // Adding, and what the check found.
        let originals = try await samples()
        try await add(originals, to: library)
        try await shot("07-imported")
        library.closeSheet()
        XCTAssertTrue(originals.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        XCTAssertEqual(library.count(.all), 11)
        XCTAssertEqual(library.count(.photos), 8)
        XCTAssertEqual(library.count(.videos), 1)
        XCTAssertEqual(library.count(.files), 2)

        library.answer(.newAlbum(adding: [library.visible[0].id, library.visible[1].id]), with: "Holiday")
        XCTAssertEqual(library.albums.map(\.meta.name), ["Holiday"])
        try await shot("08-library")

        library.search = "lease"
        XCTAssertEqual(library.visible.map(\.meta.originalFilename), ["Lease.pdf"])
        library.search = ""

        // Every kind of file opens.
        for (name, shotName) in [("Photo 3.png", "09-photo"), ("Clip.mov", "10-video"), ("Lease.pdf", "11-pdf"), ("Notes.txt", "12-text")] {
            library.open(try XCTUnwrap(library.frames.first { $0.meta.originalFilename == name }))
            let viewer = try XCTUnwrap(library.viewer)
            viewer.showsDetails = name.hasPrefix("Photo")
            try await wait("opening \(name)") { if case .loading = viewer.content { return false } else { return true } }
            switch viewer.content {
            case .image, .pdf, .text: break
            case .player(let player):
                try await wait("the video") { player.currentItem?.status == .readyToPlay && player.currentTime().seconds > 0.2 }
            default: XCTFail("\(name) didn't open")
            }
            try await shot(shotName)
        }
        library.closeViewer()

        library.sheet = .settings
        try await shot("13-settings")
        library.closeSheet()

        // Deleting and recovering.
        library.moveToDeleted([library.visible[0]])
        XCTAssertEqual(library.count(.all), 10)
        library.show(.deleted)
        XCTAssertEqual(library.visible.count, 1)
        library.recover(library.visible)
        library.show(.kind(.all))
        XCTAssertEqual(library.count(.all), 11)

        // Exporting gives back the same bytes.
        let exported = folder.appendingPathComponent("Exported")
        try FileManager.default.createDirectory(at: exported, withIntermediateDirectories: true)
        let first = try XCTUnwrap(library.frames.first { $0.meta.originalFilename == "Photo 1.png" })
        let copy = try Exporter.export(first, from: library.session, to: exported)
        XCTAssertEqual(try Data(contentsOf: copy), try Data(contentsOf: originals[0]))

        // Backing up.
        let drive = folder.appendingPathComponent("Drive")
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        XCTAssertTrue(model.backup.use(drive))
        try await wait("the backup") { model.backup.lastDate != nil && !model.backup.isRunning }
        XCTAssertNil(model.backup.problem)

        // A decoy shows only its own things.
        let problem = await library.setPattern(decoy, for: .decoy)
        XCTAssertNil(problem)
        let second = await library.setPattern(other, for: .decoy)
        XCTAssertNotNil(second, "The free version includes one decoy")
        model.lock()
        XCTAssertEqual(model.stage, .locked)
        XCTAssertNil(model.library)
        try await shot("14-locked")
        try await draw(other, model)
        try await wait("the wrong pattern") { model.pad == .wrong }
        try await shot("15-wrong")
        library = try await unlock(decoy, model)
        XCTAssertEqual(library.count(.all), 0)
        XCTAssertFalse(library.isMain)

        // A file sealed while locked waits for the main vault only.
        model.lock()
        let late = folder.appendingPathComponent("Late.txt")
        try Data("sealed".utf8).write(to: late)
        try model.inbox.seal(late, uti: "public.plain-text")
        library = try await unlock(decoy, model)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(library.count(.all), 0)
        XCTAssertEqual(model.inbox.waiting().count, 1)
        model.lock()
        library = try await unlock(main, model)
        try await wait("the sealed file") { library.count(.all) == 12 }
        XCTAssertEqual(model.inbox.waiting().count, 0)

        // The recovery words open the main vault.
        model.lock()
        model.unlock(.passphrase(phrase))
        try await wait("unlocking with words") { model.stage == .open }
        XCTAssertTrue(try XCTUnwrap(model.library).isMain)

        // Locks when unused.
        model.lockIfIdle(now: Date().addingTimeInterval(AppModel.idleLimit - 5))
        XCTAssertEqual(model.stage, .open)
        model.lockIfIdle(now: Date().addingTimeInterval(AppModel.idleLimit + 1))
        XCTAssertEqual(model.stage, .locked)
        windows?.window.orderOut(nil)

        // The backup opens on another Mac.
        let otherMac = makeModel("Other Mac")
        XCTAssertEqual(otherMac.stage, .welcome)
        otherMac.openBackup(at: drive)
        try await wait("reading the backup") { otherMac.stage == .restore }
        try await draw(other, otherMac)
        try await wait("refusing the wrong pattern") { otherMac.pad == .wrong }
        let restored = try await unlock(main, otherMac)
        XCTAssertEqual(restored.count(.all), 11)
        let damaged = try restored.session.fullCheck()
        XCTAssertTrue(damaged.isEmpty)
    }

    func testTrashOnlyTakesUnchangedOriginals() async throws {
        let model = makeModel()
        _ = try await setUpVault(model)
        let library = try XCTUnwrap(model.library)
        let kept = folder.appendingPathComponent("Changed.txt")
        let trashed = folder.appendingPathComponent("Same-\(UUID().uuidString).txt")
        try Data("one".utf8).write(to: kept)
        try Data("two".utf8).write(to: trashed)
        try await add([kept, trashed], to: library)
        try Data("edited since".utf8).write(to: kept)
        library.moveOriginalsToTrash()
        XCTAssertTrue(FileManager.default.fileExists(atPath: kept.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: trashed.path))
    }

    func testEmergencyPatternErasesEverythingElse() async throws {
        let model = makeModel()
        _ = try await setUpVault(model)
        var library = try XCTUnwrap(model.library)
        let file = folder.appendingPathComponent("Secret.txt")
        try Data("secret".utf8).write(to: file)
        try await add([file], to: library)
        library.closeSheet()
        let problem = await library.setPattern(emergency, for: .emergency)
        XCTAssertNil(problem)
        model.lock()
        library = try await unlock(emergency, model)
        XCTAssertEqual(library.count(.all), 0)
        XCTAssertFalse(model.backup.isSetUp)
        try await wait("sealing to work again") { model.inbox.isReady }
        model.lock()
        try await draw(main, model)
        try await wait("the old pattern failing") { model.pad == .wrong }
        XCTAssertEqual(model.stage, .locked)
    }

    func testLivePhotosStayTogether() async throws {
        let model = makeModel()
        open(model)
        _ = try await setUpVault(model)
        let library = try XCTUnwrap(model.library)
        let source = folder.appendingPathComponent("Live")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        func livePicture(_ name: String, id: String) throws -> URL {
            let url = source.appendingPathComponent(name)
            let rep = try XCTUnwrap(NSBitmapImageRep(data: picture(2, size: CGSize(width: 1280, height: 720))))
            let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(destination, try XCTUnwrap(rep.cgImage), [kCGImagePropertyMakerAppleDictionary: ["17": id]] as CFDictionary)
            XCTAssertTrue(CGImageDestinationFinalize(destination))
            return url
        }
        // One real pair, and two files that only share a name.
        let one = try livePicture("IMG_1.JPG", id: "6F2B1C9E-3D47-4A58-9E10-2C7B5D8F0A11")
        let oneVideo = source.appendingPathComponent("IMG_1.MOV")
        try await makeMovie(oneVideo, liveID: "6F2B1C9E-3D47-4A58-9E10-2C7B5D8F0A11")
        _ = try livePicture("IMG_2.JPG", id: "0D9A7E34-81C6-4F2B-B5D3-7A1E6C4F9B22")
        try await makeMovie(source.appendingPathComponent("IMG_2.MOV"), liveID: "B47C2F60-5E19-4D83-A7F2-9C3D1E8B6A33")
        try (one as NSURL).setResourceValue(["Red"], forKey: .tagNamesKey)
        XCTAssertTrue(FinderTags.has(one))
        XCTAssertFalse(FinderTags.has(oneVideo))

        XCTAssertEqual(LivePhotos.identifier(ofPicture: one), "6F2B1C9E-3D47-4A58-9E10-2C7B5D8F0A11")
        let videoID = await LivePhotos.identifier(ofVideo: oneVideo)
        XCTAssertEqual(videoID, "6F2B1C9E-3D47-4A58-9E10-2C7B5D8F0A11")
        library.add([source])
        try await wait("the import", seconds: 60) { library.sheet == .imported }
        XCTAssertEqual(library.imported.compactMap(\.problem), [])
        XCTAssertEqual(library.imported.count, 3)
        XCTAssertEqual(library.imported.flatMap(\.originals).count, 4)
        XCTAssertEqual(library.imported.filter(\.hasTags).map(\.name), ["IMG_1.JPG"])
        try await shot("18-live-imported")
        library.closeSheet()

        let live = try XCTUnwrap(library.frames.first { $0.kind == .livePhoto })
        XCTAssertEqual(live.meta.originalFilename, "IMG_1.JPG")
        library.open(live)
        let viewer = try XCTUnwrap(library.viewer)
        try await wait("the picture") { if case .image = viewer.content { return true } else { return false } }
        XCTAssertTrue(viewer.togglePlay())
        try await wait("the Live Photo to play") { (viewer.liveVideo?.currentTime().seconds ?? 0) > 0.2 }
        try await shot("19-live-photo")
        try await wait("the Live Photo to finish") { viewer.liveVideo == nil }

        let exported = folder.appendingPathComponent("Exported")
        try FileManager.default.createDirectory(at: exported, withIntermediateDirectories: true)
        try Exporter.export(live, from: library.session, to: exported)
        XCTAssertEqual(try Data(contentsOf: exported.appendingPathComponent("IMG_1.mov")), try Data(contentsOf: oneVideo))
    }

    /// Only for looking at: the pad with a pattern on it, and the menu bar panel.
    func testICloudBetweenTwoMacs() async throws {
        let iCloud = MemoryCloud()
        func settled(_ model: AppModel) async throws {
            model.cloud.syncNow()
            try await wait("iCloud") { !model.cloud.isSyncing && model.cloud.status == "iCloud is up to date" }
        }
        // The first Mac.
        let one = makeModel("One", iCloud: iCloud)
        open(one)
        try await shot("30-welcome-icloud")
        _ = try await setUpVault(one)
        var first = try XCTUnwrap(one.library)
        XCTAssertFalse(one.cloud.isOn)
        try await add(try await samples(), to: first)
        first.closeSheet()
        XCTAssertTrue(iCloud.zoneNames.isEmpty)
        first.confirmICloud(true)
        try await shot("31-turn-on-icloud")
        guard case .confirm(let question) = first.sheet else { return XCTFail("no question") }
        first.closeSheet()
        question.action()
        try await wait("iCloud turning on") { one.cloud.isOn }
        try await settled(one)
        XCTAssertEqual(iCloud.names("Item").count, 11)
        first.sheet = .settings
        try await shot("32-icloud-settings")
        first.closeSheet()

        // The second Mac, with nothing on it.
        windows?.window.orderOut(nil)
        let two = makeModel("Two", iCloud: iCloud)
        open(two)
        two.startFromCloud()
        try await wait("the pad for iCloud") { two.stage == .restoreFromCloud }
        try await shot("33-open-from-icloud")
        try await draw(decoy, two)
        try await wait("a wrong pattern") { two.pad == .wrong }
        var second = try await unlock(main, two)
        try await settled(two)
        try await wait("everything arriving") { second.count(.all) == 11 && second.visible.allSatisfy { $0.syncState == .sealed } }
        try await shot("34-second-mac")
        second.open(second.visible[0])
        XCTAssertEqual(second.viewer?.isWaiting, false)
        second.closeViewer()

        // A change on each.
        let item = try XCTUnwrap(second.visible.first { $0.kind == .photo })
        second.toggleFavourite([item])
        first.answer(.renameItem(id: item.id, name: item.meta.originalFilename), with: "Renamed.png")
        try await settled(two)
        try await settled(one)
        try await settled(two)
        try await wait("both changes on both Macs") {
            [first, second].allSatisfy { library in library.visible.contains { $0.id == item.id && $0.meta.isFavourite && $0.meta.originalFilename == "Renamed.png" } }
        }

        // A new pattern made on the first opens the second, even while it's locked.
        let changed = await first.setPattern(other, for: .change)
        XCTAssertNil(changed)
        try await settled(one)
        two.lock()
        XCTAssertFalse(two.cloud.isOn)
        second = try await unlock(other, two)
        XCTAssertEqual(second.count(.all), 11)

        // The emergency pattern leaves nothing on the second Mac that could fetch the vault again.
        second.sheet = .pattern(.emergency)
        try await shot("35-emergency-icloud")
        second.closeSheet()
        let problem = await second.setPattern(emergency, for: .emergency)
        XCTAssertNil(problem)
        two.lock()
        second = try await unlock(emergency, two)
        XCTAssertEqual(second.count(.all), 0)
        XCTAssertFalse(two.cloud.canLookUp)
        two.lock()
        try await draw(other, two)
        try await wait("the old pattern failing") { two.pad == .wrong }
        XCTAssertEqual(iCloud.zoneNames.count, 1)

        // The copy is deleted somewhere else: this Mac keeps its files and doesn't send them again.
        windows?.window.orderOut(nil)
        windows = WindowController(model: one)
        windows?.show()
        try await iCloud.deleteZone(iCloud.zoneNames[0])
        one.cloud.syncNow()
        try await wait("noticing") { !one.cloud.isOn && first.sheet != nil }
        try await shot("36-copy-deleted")
        first.closeSheet()
        XCTAssertEqual(first.count(.all), 11)
        XCTAssertTrue(iCloud.zoneNames.isEmpty)

        // On again, then deleted from here.
        first.turnOnICloud()
        try await wait("iCloud turning on again") { one.cloud.isOn }
        try await settled(one)
        XCTAssertEqual(iCloud.names("Item").count, 11)
        first.turnOffICloud(deletingCopy: true)
        try await wait("the copy going") { iCloud.zoneNames.isEmpty && !one.cloud.isOn }
        one.lock()
        first = try await unlock(other, one)
        XCTAssertEqual(first.count(.all), 11)
    }

    func testFavouritesAndAlbumsInsideAlbums() async throws {
        let model = makeModel()
        open(model)
        _ = try await setUpVault(model)
        var library = try XCTUnwrap(model.library)
        try await add(try await samples(), to: library)
        library.closeSheet()
        let items = library.visible

        library.toggleFavourite(Array(items[0...2]))
        XCTAssertEqual(library.favouriteCount, 3)
        library.toggleFavourite([items[0]])
        library.toggleFavourite([items[1], items[5]]) // One of two: adds both.
        XCTAssertEqual(library.favouriteCount, 3)
        library.show(.favourites)
        XCTAssertEqual(Set(library.visible.map(\.id)), [items[1].id, items[2].id, items[5].id])
        library.open(library.visible[0])
        library.toggleFavourite([try XCTUnwrap(library.viewer).frame])
        try await shot("23-favourites-viewer")
        library.closeViewer()
        XCTAssertEqual(library.visible.count, 2)

        library.answer(.newAlbum(adding: [items[3].id]), with: "Trips")
        let trips = try XCTUnwrap(library.albums.first)
        library.answer(.newAlbum(adding: [items[4].id, items[6].id], inside: trips.id), with: "Japan")
        library.answer(.newAlbum(adding: []), with: "Paperwork")
        func outline(_ isWhole: Bool = true) -> [String] { library.outline(isWhole: isWhole).map { "\($0.depth) \($0.album.meta.name)" } }
        XCTAssertEqual(outline(), ["0 Paperwork", "0 Trips", "1 Japan"])
        let japan = try XCTUnwrap(library.albums.first { $0.meta.name == "Japan" })
        library.show(.album(trips.id))
        XCTAssertEqual(library.visible.count, 3)
        try await shot("24-albums")
        library.show(.album(japan.id))
        XCTAssertEqual(library.visible.count, 2)
        library.toggleClosed(trips.id)
        XCTAssertEqual(outline(false), ["0 Paperwork", "0 Trips"])
        library.moveAlbum(trips, inside: japan.id) // Not inside itself.
        XCTAssertEqual(outline(), ["0 Paperwork", "0 Trips", "1 Japan"])

        // Still there after locking.
        model.lock()
        library = try await unlock(main, model)
        XCTAssertEqual(library.favouriteCount, 2)
        XCTAssertEqual(library.outline().map(\.depth), [0, 0, 1])

        // Deleting the outer album leaves the inner one and its items alone.
        library.deleteAlbum(trips)
        guard case .confirm(let question) = library.sheet else { return XCTFail("Deleting didn't ask") }
        library.closeSheet()
        question.action()
        XCTAssertEqual(library.outline().map(\.album.meta.name), ["Japan", "Paperwork"])
        library.show(.album(japan.id))
        XCTAssertEqual(library.visible.count, 2)
        XCTAssertEqual(library.count(.all), 11)
    }

    func testSendingFilesWhileLockedAndOpen() async throws {
        let model = makeModel()
        open(model)
        _ = try await setUpVault(model)
        try await wait("the sealing key") { model.inbox.isReady }
        model.lock()
        let status = StatusItemController(model: model) {}
        let sent = folder.appendingPathComponent("Sent")
        try FileManager.default.createDirectory(at: sent, withIntermediateDirectories: true)
        let one = folder.appendingPathComponent("one.txt"), two = sent.appendingPathComponent("two.txt"), three = folder.appendingPathComponent("three.txt")
        for url in [one, two, three] { try Data(url.lastPathComponent.utf8).write(to: url) }

        status.receive([one, sent])
        try await wait("sealing") { status.note == StatusItemController.sealed }
        XCTAssertEqual(model.inbox.waiting().count, 2)
        try await shot("22-sealed")
        status.close()
        let library = try await unlock(main, model)
        try await wait("the sealed files") { library.count(.all) == 2 }
        XCTAssertTrue(FileManager.default.fileExists(atPath: one.path))

        status.receive([three])
        try await wait("the file sent while open") { library.sheet == .imported }
        XCTAssertEqual(library.count(.all), 3)
        status.close()
    }

    func testPadAndPanel() async throws {
        let model = makeModel()
        open(model)
        windows?.window.orderOut(nil)
        let pads = NSWindow(contentRect: NSRect(x: 40, y: 150, width: 960, height: 480), styleMask: .borderless, backing: .buffered, defer: false)
        pads.isReleasedWhenClosed = false
        pads.backgroundColor = .black
        pads.contentView = NSHostingView(rootView: HStack(spacing: 60) {
            PatternPad(state: .idle, showing: self.main) { _ in }
            PatternPad(state: .wrong, showing: self.main) { _ in }
        }.frame(width: 960, height: 480))
        pads.orderFront(nil)
        try await shot("16-pads")
        pads.orderOut(nil)
        let status = StatusItemController(model: model) {}
        status.open()
        XCTAssertTrue(status.panel.isVisible)
        let screen = try XCTUnwrap(NSScreen.main)
        XCTAssertTrue(screen.frame.contains(status.panel.frame), "The panel is at \(status.panel.frame)")
        try await shot("17-menu-bar")
        status.sealCopied()
        try await wait("an answer without a vault") { status.note != nil }
        status.close()
    }

    func testFreeLimits() async throws {
        let model = makeModel()
        open(model)
        _ = try await setUpVault(model)
        XCTAssertFalse(model.licence.isLicensed)
        XCTAssertNotNil(model.licence.limits)
        // The Buy button and key box, at the bottom of Settings.
        let library = try XCTUnwrap(model.library)
        library.sheet = .settings
        try await wait("the settings") { self.scrollToEnd() }
        try await shot("37-licence")
        library.closeSheet()
    }

    func testLicence() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeDodo.self]
        FakeDodo.asked = []
        let key = "1a2b3c4d-0000-1111-2222-333344445555"
        let licence = LicenceModel(defaults: defaults, network: config)
        func activate(_ status: Int, _ body: String = "{}") async throws {
            FakeDodo.answers["activate"] = (status, body)
            licence.activate(key)
            try await wait("an answer") { !licence.isBusy }
        }

        try await activate(404)
        XCTAssertTrue(licence.message.contains("wasn't found"))
        try await activate(422)
        XCTAssertTrue(licence.message.contains("2 Macs"))
        try await activate(403)
        XCTAssertTrue(licence.message.contains("no longer active"))
        XCTAssertNotNil(licence.limits)

        // A key for another app is given back.
        FakeDodo.answers["deactivate"] = (200, "")
        try await activate(201, #"{"id":"lki_1","product":{"product_id":"pdt_other","name":"Other"}}"#)
        XCTAssertFalse(licence.isLicensed)
        XCTAssertEqual(FakeDodo.asked.last, "deactivate")

        try await activate(201, #"{"id":"lki_2","product":{"product_id":"\#(LicenceProducts.forSale)","name":"NoxiumVault"}}"#)
        XCTAssertTrue(licence.isLicensed)
        XCTAssertNil(licence.limits)
        XCTAssertEqual(licence.message, "")

        // Kept after quitting, and asked about once a week. After a refund the free limits return.
        let old = LicenceRecord(key: key, instanceId: "lki_2", lastChecked: Date(timeIntervalSinceNow: -8 * 24 * 3600))
        defaults.set(try JSONEncoder().encode(old), forKey: "licence")
        let later = LicenceModel(defaults: defaults, network: config)
        XCTAssertTrue(later.isLicensed)
        FakeDodo.answers["validate"] = (503, "")
        later.checkIfDue()
        try await wait("an answer") { !later.isBusy }
        XCTAssertTrue(later.isLicensed)
        FakeDodo.answers["validate"] = (200, #"{"valid":false}"#)
        later.checkIfDue()
        try await wait("an answer") { !later.isBusy }
        XCTAssertFalse(later.isLicensed)
        XCTAssertNotNil(later.limits)
    }

    /// True once Settings is showing and scrolled to its end.
    private func scrollToEnd() -> Bool {
        func tallest(_ view: NSView) -> NSScrollView? {
            let here = (view as? NSScrollView).map { [$0] } ?? []
            return (here + view.subviews.compactMap(tallest)).max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }
        }
        let scrolls = NSApp.windows.filter(\.isVisible).compactMap { $0.contentView.flatMap(tallest) }
        guard let scroll = scrolls.max(by: { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }), let page = scroll.documentView,
              page.frame.height > scroll.contentView.bounds.height + 200 else { return false }
        page.scroll(NSPoint(x: 0, y: page.isFlipped ? page.frame.height - scroll.contentView.bounds.height : 0))
        scroll.reflectScrolledClipView(scroll.contentView)
        return true
    }
}

/// Answers for the licence server, so tests never contact it.
private final class FakeDodo: URLProtocol {
    nonisolated(unsafe) static var answers: [String: (Int, String)] = [:]
    nonisolated(unsafe) static var asked: [String] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let action = request.url!.lastPathComponent
        Self.asked.append(action)
        let (status, body) = Self.answers[action] ?? (500, "")
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
