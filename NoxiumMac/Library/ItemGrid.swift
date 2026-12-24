import SwiftUI
import VaultMedia
import VaultStore

struct ItemGrid: View {
    @ObservedObject var library: LibraryModel
    private let gap: CGFloat = 12
    private let row: CGFloat = 160

    var body: some View {
        if library.visible.isEmpty { empty } else {
            GeometryReader { space in
                // A scroll bar that is always shown, as with a mouse, takes room of its own.
                let room = space.size.width - (NSScroller.preferredScrollerStyle == .legacy ? 17 : 0)
                let columns = max(2, Int((room + gap) / 230))
                let width = (room - gap * CGFloat(columns - 1)) / CGFloat(columns)
                let lead = leadCount(columns)
                ScrollViewReader { scroller in
                    ScrollView {
                        LazyVStack(spacing: gap) {
                            if lead > 0 { top(width: width, count: lead) }
                            LazyVGrid(columns: Array(repeating: GridItem(.fixed(width), spacing: gap), count: columns), spacing: gap) {
                                ForEach(library.visible.dropFirst(lead)) { cell($0).frame(width: width, height: row) }
                            }
                        }
                        .frame(width: room)
                        .padding(.bottom, 80)
                    }
                    .scrollIndicators(.automatic)
                    .onChange(of: library.selection) { _, new in if new.count == 1, let id = new.first { scroller.scrollTo(id) } }
                }
                .onAppear { library.columns = columns }
                .onChange(of: columns) { _, new in library.columns = new }
            }
        }
    }

    /// The first picture is shown large with the next few beside it, when there are enough.
    private func leadCount(_ columns: Int) -> Int {
        guard columns >= 3, library.place != .deleted, library.search.isEmpty, let first = library.visible.first, first.thumbRef != nil,
              LibraryModel.Kind.files.includes(first) == false else { return 0 }
        let count = 1 + (columns - 2) * 2
        return library.visible.count >= count ? count : 0
    }

    private func top(width: CGFloat, count: Int) -> some View {
        let items = Array(library.visible.prefix(count))
        let side = Array(items.dropFirst())
        let half = side.count / 2
        return HStack(spacing: gap) {
            cell(items[0]).frame(width: width * 2 + gap, height: row * 2 + gap)
            VStack(spacing: gap) {
                HStack(spacing: gap) { ForEach(side.prefix(half)) { cell($0).frame(width: width, height: row) } }
                HStack(spacing: gap) { ForEach(side.dropFirst(half)) { cell($0).frame(width: width, height: row) } }
            }
        }
    }

    private func cell(_ frame: Frame) -> some View {
        ItemCell(frame: frame, thumbnails: library.thumbnails, arrivals: library.arrivals, isSelected: library.selection.contains(frame.id))
            .onTapGesture(count: 2) { library.open(frame) }
            .simultaneousGesture(TapGesture().onEnded { library.click(frame, flags: NSEvent.modifierFlags) })
            .onDrag { library.dragProvider(for: frame) }
            .contextMenu { ItemMenu(library: library, frame: frame) }
            .accessibilityAction { library.open(frame) }
            .id(frame.id)
    }

    private var empty: some View {
        VStack(spacing: 8) {
            Text(emptyTitle).font(.system(size: 20, weight: .semibold)).foregroundStyle(Glass.text)
            if library.search.isEmpty, library.place == .favourites {
                Text("Right-click an item and choose Add to Favourites.").font(.system(size: 14)).foregroundStyle(Glass.quiet)
            } else if library.search.isEmpty, library.place != .deleted {
                Text("Drop photos, videos or files anywhere in this window.").font(.system(size: 14)).foregroundStyle(Glass.quiet)
                Button("Add files") { library.chooseFiles() }.buttonStyle(MainButton()).padding(.top, 12).disabled(library.importing != nil)
            } else if library.place == .deleted {
                Text("Deleted items wait here for 30 days.").font(.system(size: 14)).foregroundStyle(Glass.quiet)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyTitle: String {
        if !library.search.isEmpty { return "Nothing matches" }
        if library.place == .favourites { return "No favourites yet" }
        return library.place == .deleted ? "Nothing deleted" : "Nothing here yet"
    }
}

struct ItemMenu: View {
    @ObservedObject var library: LibraryModel
    var frame: Frame

    var body: some View {
        let frames = library.targets(frame)
        if library.place == .deleted {
            Button("Recover") { library.recover(frames) }
            Button("Delete for Good…") { library.confirmErase(frames) }
        } else {
            Button("Open") { library.open(frame) }
            Button("Export…") { library.export(frames) }
            Button(frames.allSatisfy { library.isFavourite($0) } ? "Remove from Favourites" : "Add to Favourites") { library.toggleFavourite(frames) }
            AlbumMenu(library: library, frames: frames)
            Button("Rename…") { library.sheet = .prompt(.renameItem(id: frame.id, name: frame.meta.originalFilename)) }
            Divider()
            Button("Move to Recently Deleted") { library.moveToDeleted(frames) }
        }
    }
}

struct AlbumMenu: View {
    @ObservedObject var library: LibraryModel
    var frames: [Frame]

    /// Set in under the album that holds it. Menus drop ordinary leading spaces.
    static func title(_ row: LibraryModel.AlbumRow) -> String { String(repeating: "\u{2003}", count: row.depth) + row.album.meta.name }

    var body: some View {
        Menu("Move to Album") {
            ForEach(library.outline()) { place in Button(Self.title(place)) { library.move(frames, toAlbum: place.id) } }
            if !library.albums.isEmpty { Divider() }
            Button("New Album…") { library.sheet = .prompt(.newAlbum(adding: frames.map(\.id))) }
            if frames.contains(where: { $0.rollId != nil }) { Button("Remove from Album") { library.move(frames, toAlbum: nil) } }
        }
    }
}

struct ItemCell: View {
    var frame: Frame
    var thumbnails: ThumbnailCache
    var arrivals: Int
    var isSelected: Bool
    @State private var image: CGImage?

    private var isPicture: Bool { frame.kind != .document && frame.kind != .note }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        ZStack {
            if isPicture { picture } else { file }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(shape)
        .overlay(alignment: .topTrailing) {
            if frame.meta.isFavourite {
                Image(systemName: "heart.fill").font(.system(size: 13, weight: .medium)).foregroundStyle(Glass.text).shadow(color: .black.opacity(0.8), radius: 3).padding(11)
            }
        }
        .overlay { shape.strokeBorder(isSelected ? Glass.text : .white.opacity(0.10), lineWidth: isSelected ? 3 : 1) }
        .contentShape(shape)
        .task(id: frame.thumbRef) { image = await thumbnails.image(for: frame) }
        .task(id: arrivals) { if image == nil, arrivals > 0, frame.thumbRef != nil { image = await thumbnails.image(for: frame) } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(frame.meta.originalFilename)
        .accessibilityValue(Format.kindAndSize(frame) + (frame.meta.isFavourite ? ", favourite" : ""))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .help(frame.meta.originalFilename)
    }

    private var picture: some View {
        Color.white.opacity(0.05)
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                } else {
                    Image(systemName: frame.kind == .video ? "video" : "photo").font(.system(size: 22)).foregroundStyle(Glass.quiet)
                }
            }
            .overlay(alignment: .topLeading) {
                if frame.kind == .livePhoto {
                    Image(systemName: "livephoto").font(.system(size: 14, weight: .medium)).foregroundStyle(Glass.text).shadow(color: .black.opacity(0.8), radius: 3).padding(10)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if let duration = frame.meta.duration, frame.kind == .video {
                    Text(Format.length(duration)).font(.system(size: 12, weight: .semibold)).monospacedDigit().foregroundStyle(Glass.text)
                        .padding(.horizontal, 9).frame(height: 24).background(Capsule().fill(.black.opacity(0.75))).padding(10)
                }
            }
    }

    private var file: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            Group {
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 5))
                } else {
                    Page()
                }
            }
            .frame(maxWidth: 110, maxHeight: 76)
            Spacer(minLength: 8)
            Text(frame.meta.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Glass.text).lineLimit(1).truncationMode(.middle)
            Text(Format.kindAndSize(frame)).font(.system(size: 12)).foregroundStyle(Glass.quiet).lineLimit(1).padding(.top, 2)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .card(radius: 20)
    }
}

/// A sheet of paper, for files without a preview and the drop area.
struct Page: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach([22, 40, 37, 40, 28], id: \.self) { Capsule().fill(Color(hex: 0xA9A9B0)).frame(width: CGFloat($0), height: 3) }
        }
        .frame(width: 58, height: 74)
        .background(RoundedRectangle(cornerRadius: 5).fill(Glass.text))
        .accessibilityHidden(true)
    }
}
