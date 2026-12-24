import SwiftUI
import VaultStore

struct LibraryView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var library: LibraryModel
    @ObservedObject var backup: BackupModel
    @ObservedObject var cloud: CloudModel
    var window: WindowActions
    @State private var isDropping = false

    var body: some View {
        ZStack {
            HStack(spacing: 20) {
                Sidebar(library: library, backup: backup, cloud: cloud, window: window).frame(width: 216)
                VStack(spacing: 18) {
                    TopBar(library: library)
                    ItemGrid(library: library)
                }
            }
            .padding(10)
            .padding(.trailing, 14)
            .overlay { FileDrop(isTargeted: $isDropping) { if library.sheet == nil { library.add($0) } } }
            .overlay { if isDropping, library.sheet == nil { DropHint() } }
            .blur(radius: library.sheet == nil ? 0 : 7)
            .allowsHitTesting(library.sheet == nil && library.viewer == nil)
            .accessibilityHidden(library.sheet != nil || library.viewer != nil)

            if let viewer = library.viewer {
                ViewerView(library: library, viewer: viewer, window: window).id(viewer.frame.id)
                    .accessibilityHidden(library.sheet != nil)
            }
            if let sheet = library.sheet {
                Color.black.opacity(0.35).onTapGesture { library.closeSheet() }.accessibilityHidden(true)
                SheetView(library: library, sheet: sheet)
            }
        }
        .overlay(alignment: .bottom) { Status(library: library).padding(.bottom, 26) }
    }
}

private struct DropHint: View {
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        VStack(spacing: 6) {
            Text("Drop to encrypt").font(.system(size: 24, weight: .semibold)).foregroundStyle(Glass.text)
            Text("Originals stay where they are until you choose.").font(.system(size: 14)).foregroundStyle(Glass.quiet)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(shape.fill(.black.opacity(0.72)))
        .overlay(shape.strokeBorder(Glass.ring, lineWidth: 2))
        .padding(10)
        .allowsHitTesting(false)
    }
}

private struct Status: View {
    @ObservedObject var library: LibraryModel

    var body: some View {
        if let progress = library.importing {
            HStack(spacing: 14) {
                ProgressView(value: progress.fraction).frame(width: 120)
                Text("Encrypting and checking \(progress.number) of \(progress.total)").font(.system(size: 13, weight: .medium)).monospacedDigit()
            }
            .foregroundStyle(Glass.text)
            .padding(.horizontal, 22).frame(height: 46).glass(radius: 23, fill: 0.72)
        } else if let toast = library.toast {
            Text(toast).font(.system(size: 13, weight: .medium)).foregroundStyle(Glass.text).multilineTextAlignment(.center)
                .padding(.horizontal, 22).padding(.vertical, 14).glass(radius: 23, fill: 0.72)
                .frame(maxWidth: 560)
                .onAppear { AccessibilityNotification.Announcement(toast).post() }
        }
    }
}

private struct Sidebar: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var library: LibraryModel
    @ObservedObject var backup: BackupModel
    @ObservedObject var cloud: CloudModel
    var window: WindowActions

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .leading) {
                WindowDragArea()
                WindowButtons(actions: window, canZoom: true).padding(.leading, 18)
            }
            .frame(height: 48)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(LibraryModel.Kind.allCases, id: \.self) { kind in
                        row(kind.title, kind.symbol, count: library.count(kind), isOn: library.place == .kind(kind)) { library.show(.kind(kind)) }
                    }
                    row("Favourites", "heart", count: library.favouriteCount, isOn: library.place == .favourites) { library.show(.favourites) }
                    HStack {
                        Text("Albums").font(.system(size: 12, weight: .medium)).foregroundStyle(Glass.quiet)
                        Spacer()
                        Button { library.sheet = .prompt(.newAlbum(adding: [])) } label: { Image(systemName: "plus").font(.system(size: 11, weight: .semibold)).foregroundStyle(Glass.quiet).frame(width: 22, height: 22).contentShape(Rectangle()) }
                            .buttonStyle(.plain).accessibilityLabel("New album").help("New album")
                    }
                    .padding(.leading, 12).padding(.trailing, 6).padding(.top, 14).padding(.bottom, 2)
                    ForEach(library.outline(isWhole: false)) { item in
                        let album = item.album
                        row(album.meta.name, item.holdsAlbums ? "folder" : "rectangle.stack", isOn: library.place == .album(album.id)) { library.show(.album(album.id)) }
                            .overlay(alignment: .trailing) { if item.holdsAlbums { opener(album) } }
                            .padding(.leading, CGFloat(min(item.depth, 4)) * 14)
                            .contextMenu {
                                Button("New Album Inside…") { library.sheet = .prompt(.newAlbum(adding: [], inside: album.id)) }
                                moveMenu(album)
                                Button("Rename…") { library.sheet = .prompt(.renameAlbum(id: album.id, name: album.meta.name)) }
                                Button("Delete Album…") { library.deleteAlbum(album) }
                            }
                    }
                    Spacer().frame(height: 12)
                    row("Recently Deleted", "trash", isOn: library.place == .deleted) { library.show(.deleted) }
                }
            }
            .scrollIndicators(.never)
            if library.isMain, !library.hasRecoveryWords {
                Button { library.sheet = .settings } label: { Label("Save recovery words", systemImage: "exclamationmark.triangle") }
                    .buttonStyle(.plain).font(.system(size: 13)).foregroundStyle(Glass.warning).padding(12)
            }
            VStack(spacing: 8) {
                if cloud.isOn { status(cloud.status, "icloud", needsAttention: cloud.needsAttention).help("iCloud settings") }
                // With iCloud on, a drive is an extra rather than something missing.
                if backup.isSetUp || !cloud.isOn { status(backup.status, "externaldrive", needsAttention: backup.needsAttention).help("Backup settings") }
            }
            .padding(.horizontal, 12).padding(.bottom, 14).padding(.top, 8)
        }
        .padding(.horizontal, 10)
        .card(radius: 22)
    }

    private func status(_ text: String, _ symbol: String, needsAttention: Bool) -> some View {
        Button { library.sheet = .settings } label: {
            Label(text, systemImage: needsAttention ? "exclamationmark.triangle" : symbol)
                .font(.system(size: 13)).monospacedDigit().foregroundStyle(needsAttention ? Glass.warning : Glass.quiet)
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func opener(_ album: Roll) -> some View {
        let isClosed = library.closedAlbums.contains(album.id)
        return Button { library.toggleClosed(album.id) } label: {
            Image(systemName: isClosed ? "chevron.right" : "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(Glass.quiet)
                .frame(width: 30, height: 34).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(isClosed ? "Show albums inside \(album.meta.name)" : "Hide albums inside \(album.meta.name)")
    }

    @ViewBuilder
    private func moveMenu(_ album: Roll) -> some View {
        let inside = Set(library.albumsInside(album.id).map(\.id))
        let places = library.outline().filter { $0.id != album.id && $0.id != album.parentRollId && !inside.contains($0.id) }
        if !places.isEmpty || album.parentRollId != nil {
            Menu("Move Album Into") {
                if album.parentRollId != nil { Button("Top Level") { library.moveAlbum(album, inside: nil) } }
                ForEach(places) { place in Button(AlbumMenu.title(place)) { library.moveAlbum(album, inside: place.id) } }
            }
        }
    }

    private func row(_ title: String, _ symbol: String, count: Int? = nil, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 13)).frame(width: 18)
                Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Spacer(minLength: 4)
                if let count { Text("\(count)").font(.system(size: 13)).monospacedDigit().foregroundStyle(isOn ? Glass.text : Glass.quiet) }
            }
            .foregroundStyle(Glass.text)
            .padding(.horizontal, 12).frame(height: 34)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(isOn ? 0.18 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

private struct TopBar: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var library: LibraryModel
    @FocusState private var searchFocused: Bool

    var body: some View {
        HStack(spacing: 12) {
            ZStack(alignment: .leading) {
                WindowDragArea()
                Text(library.title).font(.system(size: 24, weight: .semibold)).foregroundStyle(Glass.text).lineLimit(1).allowsHitTesting(false)
            }
            if library.activeKind != nil {
                HStack(spacing: 0) {
                    ForEach(LibraryModel.Kind.allCases, id: \.self) { kind in
                        let isOn = library.activeKind == kind
                        Button { library.filter(kind) } label: {
                            Text(kind.shortTitle).font(.system(size: 13, weight: isOn ? .semibold : .medium))
                                .foregroundStyle(isOn ? Color(hex: 0x0A0A0C) : Glass.text)
                                .padding(.horizontal, 16).frame(height: 34)
                                .background(Capsule().fill(isOn ? Glass.text : .clear)).contentShape(Capsule())
                        }
                        .buttonStyle(.plain).accessibilityAddTraits(isOn ? .isSelected : [])
                    }
                }
                .fixedSize()
                .padding(3).background(Capsule().fill(.black.opacity(0.34)))
            }
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.system(size: 13)).foregroundStyle(Glass.quiet).accessibilityHidden(true)
                TextField("Search vault", text: $library.search).textFieldStyle(.plain).font(.system(size: 13)).foregroundStyle(Glass.text).focused($searchFocused)
                Text("⌘K").font(.system(size: 12)).foregroundStyle(Glass.quiet).accessibilityHidden(true)
            }
            .padding(.horizontal, 15).frame(minWidth: 155, idealWidth: 220, maxWidth: 220).frame(height: 40)
            .background(Capsule().fill(.white.opacity(0.10))).overlay(Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 1))
            Button { library.chooseFiles() } label: { Image(systemName: "plus").font(.system(size: 14, weight: .medium)) }
                .buttonStyle(QuietButton(height: 40, isCompact: true)).accessibilityLabel("Add files").help("Add files")
                .disabled(library.importing != nil)
            Button { model.lock() } label: { Label("Lock", systemImage: "lock") }.buttonStyle(QuietButton(height: 40, isCompact: true)).fixedSize().help("Lock (⌘L)")
        }
        .frame(height: 54)
        .onChange(of: library.isSearching) { _, new in searchFocused = new }
        .onChange(of: searchFocused) { _, new in library.isSearching = new }
    }
}
