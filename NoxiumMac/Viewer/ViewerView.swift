import AVKit
import PDFKit
import QuickLookUI
import SwiftUI
import VaultStore

struct ViewerView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var library: LibraryModel
    @ObservedObject var viewer: ViewerModel
    var window: WindowActions

    var body: some View {
        ZStack {
            Color.black
            content
        }
        .overlay(alignment: .top) { WindowDragArea().frame(height: 14) }
        .overlay(alignment: .topLeading) {
            HStack(spacing: 14) {
                WindowButtons(actions: window, canZoom: true)
                IconButton(symbol: "chevron.left", label: "Back to library") { library.closeViewer() }
                Text(viewer.frame.meta.originalFilename).font(.system(size: 15, weight: .semibold)).foregroundStyle(Glass.text).lineLimit(1).truncationMode(.middle).frame(maxWidth: 320, alignment: .leading).fixedSize(horizontal: true, vertical: false)
            }
            .padding(.leading, 16).padding(.trailing, 20).frame(height: 52).glass(radius: 26, fill: 0.58).padding(14)
        }
        .overlay(alignment: .topTrailing) {
            VStack(alignment: .trailing, spacing: 14) {
                HStack(spacing: 6) {
                    if viewer.frame.kind == .livePhoto {
                        IconButton(symbol: "livephoto", label: "Play Live Photo", isOn: viewer.liveVideo != nil) { viewer.toggleLive() }
                    }
                    let isFavourite = library.isFavourite(viewer.frame)
                    IconButton(symbol: isFavourite ? "heart.fill" : "heart", label: isFavourite ? "Remove from Favourites" : "Add to Favourites") { library.toggleFavourite([viewer.frame]) }
                    Menu { AlbumMenu(library: library, frames: [viewer.frame]) } label: { Image(systemName: "rectangle.stack").font(.system(size: 14, weight: .medium)) }
                        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).foregroundStyle(Glass.text).frame(width: 40, height: 40).accessibilityLabel("Album").help("Album")
                    IconButton(symbol: "square.and.arrow.up", label: "Export") { library.export([viewer.frame]) }
                    IconButton(symbol: "info.circle", label: "Details", isOn: viewer.showsDetails) { viewer.showsDetails.toggle() }
                    IconButton(symbol: "lock", label: "Lock") { model.lock() }
                }
                .padding(.horizontal, 6).frame(height: 52).glass(radius: 26, fill: 0.58)
                if viewer.showsDetails { details }
            }
            .padding(14)
        }
        .overlay(alignment: .bottom) { if !isPlayer { strip.padding(.bottom, 18) } }
    }

    private var isPlayer: Bool { if case .player = viewer.content { return true } else { return false } }

    @ViewBuilder
    private var content: some View {
        switch viewer.content {
        case .loading: ProgressView()
        case .image(let image): Image(nsImage: image).resizable().scaledToFit().accessibilityLabel(viewer.frame.meta.originalFilename)
            .overlay { if let live = viewer.liveVideo { PlayerView(player: live, hasControls: false).allowsHitTesting(false) } }
        case .player(let player): PlayerView(player: player).padding(.top, 80)
        case .pdf(let document): PDFPages(document: document).padding(.top, 80)
        case .text(let text):
            ScrollView {
                Text(text).font(.system(size: 14, design: .monospaced)).foregroundStyle(Glass.text).textSelection(.enabled)
                    .frame(maxWidth: 760, alignment: .leading).padding(.horizontal, 40).padding(.bottom, 130)
                    .frame(maxWidth: .infinity)
            }
            .padding(.top, 90)
        case .quickLook(let url): QuickLook(url: url).padding(.top, 80).padding(.bottom, 110)
        case .failed(let reason): Text(reason).font(.system(size: 15)).foregroundStyle(viewer.isWaiting ? Glass.quiet : Glass.warning)
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Details").font(.system(size: 16, weight: .semibold)).foregroundStyle(Glass.text).padding(.bottom, 14)
            ForEach(rows, id: \.0) { row in
                Rectangle().fill(.white.opacity(0.12)).frame(height: 1)
                HStack {
                    Text(row.0).foregroundStyle(Glass.quiet)
                    Spacer()
                    Text(row.1).fontWeight(.medium).foregroundStyle(Glass.text)
                }
                .font(.system(size: 13)).frame(height: 40).accessibilityElement(children: .combine)
            }
            Text("Name, date and place are encrypted with the file.").font(.system(size: 13)).foregroundStyle(Glass.quiet).fixedSize(horizontal: false, vertical: true).padding(.top, 6)
        }
        .padding(20).frame(width: 300).glass(radius: 24, fill: 0.68)
    }

    private var rows: [(String, String)] {
        var rows = viewer.details
        if let album = library.albums.first(where: { $0.id == viewer.frame.rollId }) { rows.append(("Album", album.meta.name)) }
        return rows
    }

    /// The items either side.
    private var strip: some View {
        let all = library.visible
        let index = all.firstIndex { $0.id == viewer.frame.id } ?? 0
        let start = max(0, min(index - 3, all.count - 7))
        return HStack(spacing: 10) {
            ForEach(all[min(start, all.count)..<min(start + 7, all.count)]) { frame in
                let isCurrent = frame.id == viewer.frame.id
                Button { library.open(frame) } label: { StripCell(frame: frame, library: library, isCurrent: isCurrent) }
                    .buttonStyle(.plain).accessibilityLabel(frame.meta.originalFilename).accessibilityAddTraits(isCurrent ? .isSelected : [])
            }
        }
        .padding(12).glass(radius: 26, fill: 0.58)
    }
}

private struct StripCell: View {
    var frame: Frame
    var library: LibraryModel
    var isCurrent: Bool
    @State private var image: CGImage?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        Color.white.opacity(0.08)
            .overlay {
                if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() } else { Image(systemName: "doc.text").foregroundStyle(Glass.quiet) }
            }
            .frame(width: isCurrent ? 92 : 64, height: 60)
            .clipShape(shape)
            .overlay { if isCurrent { RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(Glass.text, lineWidth: 2).padding(-4) } }
            .task(id: frame.id) { image = await library.thumbnails.image(for: frame) }
    }
}

private struct PlayerView: NSViewRepresentable {
    var player: AVPlayer
    var hasControls = true
    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = hasControls ? .floating : .none
        view.allowsPictureInPicturePlayback = false
        view.updatesNowPlayingInfoCenter = false // Never show an item's details outside the vault.
        return view
    }
    func updateNSView(_ view: AVPlayerView, context: Context) {}
}

private struct PDFPages: NSViewRepresentable {
    var document: PDFDocument
    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.document = document
        view.autoScales = true
        view.backgroundColor = .black
        return view
    }
    func updateNSView(_ view: PDFView, context: Context) {}
}

private struct QuickLook: NSViewRepresentable {
    var url: URL
    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal) ?? QLPreviewView()
        view.previewItem = url as NSURL
        return view
    }
    func updateNSView(_ view: QLPreviewView, context: Context) {}
    static func dismantleNSView(_ view: QLPreviewView, coordinator: ()) { view.close() }
}
