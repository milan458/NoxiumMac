import AppKit
import AVFoundation
import Combine
import PDFKit
import UniformTypeIdentifiers
import VaultMedia
import VaultStore

/// One open item. Photos, videos, audio, PDFs and text are shown from memory.
@MainActor
final class ViewerModel: ObservableObject {
    enum Content {
        case loading
        case image(NSImage)
        case player(AVPlayer)
        case pdf(PDFDocument)
        case text(String)
        case quickLook(URL)
        case failed(String)
    }

    let frame: Frame
    /// Its file was still in iCloud when this was opened.
    let isWaiting: Bool
    @Published private(set) var content: Content = .loading
    @Published var showsDetails = false

    private let session: VaultSession
    private var loader: EncryptedVideoLoader?
    private var isClosed = false
    /// A Live Photo's video while it plays.
    @Published private(set) var liveVideo: AVPlayer?
    private var liveLoader: EncryptedVideoLoader?
    private var liveEnd: AnyCancellable?

    init(frame: Frame, session: VaultSession) {
        self.frame = frame
        self.session = session
        isWaiting = frame.syncState == .remoteOnly && !session.isOriginalAvailable(frame)
    }

    private var type: UTType { UTType(frame.meta.uti) ?? .data }

    func load(onQuickLook: @escaping () -> Void) {
        let session = session
        let frame = frame
        guard !isWaiting else {
            content = .failed("Downloading from iCloud. It opens here when it's ready.")
            return
        }
        do {
            if frame.kind == .video || type.conforms(to: .audiovisualContent) {
                let loader = try session.videoLoader(for: frame)
                self.loader = loader
                let player = AVPlayer(playerItem: AVPlayerItem(asset: loader.makeAsset(id: frame.id)))
                content = .player(player)
                player.play()
                return
            }
        } catch {
            content = .failed(AppModel.text(for: error))
            return
        }
        let isImage = frame.kind == .photo || frame.kind == .livePhoto
        let isPDF = type.conforms(to: .pdf)
        let isText = frame.kind == .note || (type.conforms(to: .text) && frame.byteSize < 5_000_000)
        Task {
            do {
                if isImage || isPDF || isText {
                    let data = try await Task.detached(priority: .userInitiated) { try session.data(for: frame) }.value
                    guard !isClosed else { return }
                    if isImage, let image = NSImage(data: data) {
                        content = .image(image)
                    } else if isPDF, let document = PDFDocument(data: data) {
                        content = .pdf(document)
                    } else if isText {
                        content = .text(String(decoding: data, as: UTF8.self))
                    } else {
                        content = .failed("This file can't be shown. You can still export it.")
                    }
                } else {
                    let url = try await Task.detached(priority: .userInitiated) { try session.decryptToTemp(frame) }.value
                    guard !isClosed else { remove(url); return }
                    content = .quickLook(url)
                    onQuickLook()
                }
            } catch {
                if !isClosed { content = .failed(AppModel.text(for: error)) }
            }
        }
    }

    func toggleLive() {
        guard liveVideo == nil else { stopLive(); return }
        guard let loader = try? session.pairedVideoLoader(for: frame) else { return }
        let item = AVPlayerItem(asset: loader.makeAsset(id: frame.id + "-live"))
        let player = AVPlayer(playerItem: item)
        liveLoader = loader
        liveVideo = player
        liveEnd = NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime, object: item).receive(on: RunLoop.main).sink { [weak self] _ in self?.stopLive() }
        player.play()
    }

    private func stopLive() {
        liveVideo?.pause()
        liveVideo?.replaceCurrentItem(with: nil)
        liveVideo = nil
        liveLoader = nil
        liveEnd = nil
    }

    func close() {
        isClosed = true
        stopLive()
        if case .player(let player) = content {
            player.pause()
            player.replaceCurrentItem(with: nil)
        }
        if case .quickLook(let url) = content { remove(url) }
        content = .loading
        loader = nil
    }

    /// Each decrypted copy has a folder to itself.
    private func remove(_ url: URL) { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

    var isPlaying: Bool {
        if case .player(let player) = content { return player.rate != 0 }
        return false
    }

    func togglePlay() -> Bool {
        if frame.kind == .livePhoto { toggleLive(); return true }
        guard case .player(let player) = content else { return false }
        if player.rate == 0 { player.play() } else { player.pause() }
        return true
    }

    var details: [(String, String)] {
        let meta = frame.meta
        var rows: [(String, String)] = []
        if let date = meta.captureDate { rows.append((frame.kind == .document || frame.kind == .note ? "Created" : "Taken", date.formatted(date: .abbreviated, time: .shortened))) }
        var size = Int64(frame.byteSize).formatted(.byteCount(style: .file))
        if let width = meta.width, let height = meta.height { size = "\(width) × \(height), " + size }
        rows.append(("Size", size))
        if let duration = meta.duration { rows.append(("Length", Format.length(duration))) }
        // Coordinates, not a place name: looking one up would send them to Apple.
        if let place = meta.location { rows.append(("Place", String(format: "%.4f, %.4f", place.latitude, place.longitude))) }
        rows.append(("Added", meta.importDate.formatted(date: .abbreviated, time: .shortened)))
        return rows
    }
}

enum Format {
    static func length(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        return total >= 3600 ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60) : String(format: "%d:%02d", total / 60, total % 60)
    }

    static func kindAndSize(_ frame: Frame) -> String {
        let ext = (frame.meta.originalFilename as NSString).pathExtension.uppercased()
        return (ext.isEmpty ? "" : ext + ", ") + Int64(frame.byteSize).formatted(.byteCount(style: .file))
    }
}
