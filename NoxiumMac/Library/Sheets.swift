import SwiftUI
import VaultCrypto
import VaultStore

struct SheetView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var library: LibraryModel
    var sheet: LibraryModel.Sheet

    var body: some View {
        content
            .glass(radius: 34, fill: 0.68)
            .shadow(color: .black.opacity(0.6), radius: 50, y: 30)
            .accessibilityAddTraits(.isModal)
    }

    @ViewBuilder
    private var content: some View {
        switch sheet {
        case .settings: SettingsView(library: library, backup: model.backup, cloud: model.cloud, licence: model.licence, preferences: model.preferences)
        case .imported: ImportedSheet(library: library)
        case .prompt(let prompt): PromptSheet(library: library, prompt: prompt)
        case .pattern(let purpose): PatternSheet(library: library, purpose: purpose)
        case .words(let phrase): NewWordsSheet(library: library, phrase: phrase)
        case .confirm(let confirmation): ConfirmSheet(library: library, confirmation: confirmation)
        }
    }
}

private struct ImportedSheet: View {
    @ObservedObject var library: LibraryModel

    private var added: [LibraryModel.ImportedFile] { library.imported.filter { !$0.originals.isEmpty } }
    private var originalCount: Int { added.reduce(0) { $0 + $1.originals.count } }
    private var inICloud: [LibraryModel.ImportedFile] { added.filter(\.isInICloud) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.system(size: 26, weight: .semibold)).foregroundStyle(Glass.text)
            Text(added.isEmpty ? "Your originals are untouched." : "We opened each encrypted copy and checked it against the original.")
                .font(.system(size: 14)).foregroundStyle(Glass.quiet).padding(.top, 8).padding(.bottom, 20)

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(library.imported) { file in
                        row(file)
                        if file.id != library.imported.last?.id { Rectangle().fill(.white.opacity(0.10)).frame(height: 1).padding(.horizontal, 18) }
                    }
                }
            }
            .frame(height: min(CGFloat(library.imported.reduce(0) { $0 + ($1.problem == nil ? 51 : 68) }), 260))
            .card(radius: 22)

            if !added.isEmpty {
                Text("Move the originals to the Trash?").font(.system(size: 17, weight: .semibold)).foregroundStyle(Glass.text).padding(.top, 26)
                Text("Until you do, anyone using this Mac can still open them.").font(.system(size: 14)).foregroundStyle(Glass.quiet).padding(.top, 8)
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "info.circle").font(.system(size: 15))
                    Text(notice).font(.system(size: 14)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Glass.text).padding(16).card(radius: 20).padding(.top, 16)
            }
            HStack(spacing: 12) {
                Spacer()
                if added.isEmpty {
                    Button("Done") { library.closeSheet() }.buttonStyle(MainButton(height: 44)).keyboardShortcut(.defaultAction)
                } else {
                    Button("Keep originals") { library.closeSheet() }.buttonStyle(QuietButton(height: 44))
                    Button("Move \(originalCount) to Trash") { library.moveOriginalsToTrash() }.buttonStyle(MainButton(height: 44))
                }
            }
            .padding(.top, 26)
        }
        .padding(34)
        .frame(width: 600)
    }

    private var title: String {
        switch added.count {
        case 0: return "Nothing was added"
        case 1: return "1 file is in your vault"
        default: return "\(added.count) files are in your vault"
        }
    }

    private var notice: String {
        let tagged = added.filter(\.hasTags).count
        let tags = tagged == 0 ? "" : (tagged == 1 ? "1 of these has Finder tags" : "\(tagged) of these have Finder tags") + ", which the vault doesn't keep. "
        let trash = tags + "Time Machine may still hold older copies, and the Trash keeps files until you empty it."
        guard let first = inICloud.first else { return trash }
        return (inICloud.count == 1 ? "\(first.name) is in iCloud Drive, so Trash removes it" : "\(inICloud.count) of these are in iCloud Drive, so Trash removes them") + " from your other devices too. " + trash
    }

    private func row(_ file: LibraryModel.ImportedFile) -> some View {
        HStack(spacing: 14) {
            Image(systemName: file.kind == .video ? "video" : file.kind == .livePhoto ? "livephoto" : file.kind == .photo ? "photo" : "doc.text").frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(file.name).font(.system(size: 14, weight: .medium)).lineLimit(1).truncationMode(.middle)
                if let problem = file.problem { Text(problem).font(.system(size: 12)).foregroundStyle(Glass.warning).lineLimit(2) }
            }
            Spacer()
            Text(Int64(file.size), format: .byteCount(style: .file)).font(.system(size: 13)).foregroundStyle(Glass.quiet)
            Image(systemName: file.problem == nil ? "checkmark" : "exclamationmark.triangle").foregroundStyle(file.problem == nil ? Glass.text : Glass.warning)
                .frame(width: 26).accessibilityLabel(file.problem == nil ? "Checked" : "Not added")
        }
        .foregroundStyle(Glass.text).padding(.horizontal, 18).frame(height: file.problem == nil ? 50 : 67)
        .accessibilityElement(children: .combine)
    }
}

private struct PromptSheet: View {
    @ObservedObject var library: LibraryModel
    var prompt: LibraryModel.Prompt
    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(title).font(.system(size: 24, weight: .semibold)).foregroundStyle(Glass.text)
            GlassField(placeholder: "Name", text: $text).focused($isFocused).onSubmit(done)
            HStack(spacing: 12) {
                Spacer()
                Button("Cancel") { library.closeSheet() }.buttonStyle(QuietButton(height: 44))
                Button("Save", action: done).buttonStyle(MainButton(height: 44)).disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(30).frame(width: 420)
        .onAppear {
            switch prompt {
            case .newAlbum: break
            case .renameAlbum(_, let name), .renameItem(_, let name): text = name
            }
            isFocused = true
        }
    }

    private func done() { library.answer(prompt, with: text) }

    private var title: String {
        switch prompt {
        case .newAlbum(_, let parent):
            let outer = library.albums.first { $0.id == parent }?.meta.name
            return outer.map { "New album in “\($0)”" } ?? "New album"
        case .renameAlbum: return "Rename album"
        case .renameItem: return "Rename"
        }
    }
}

private struct ConfirmSheet: View {
    @ObservedObject var library: LibraryModel
    var confirmation: LibraryModel.Confirmation

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(confirmation.title).font(.system(size: 22, weight: .semibold)).foregroundStyle(Glass.text).fixedSize(horizontal: false, vertical: true)
            Text(confirmation.text).font(.system(size: 14)).foregroundStyle(Glass.quiet).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                Spacer()
                Button("Cancel") { library.closeSheet() }.buttonStyle(QuietButton(height: 44))
                Button(confirmation.button) { library.closeSheet(); confirmation.action() }.buttonStyle(MainButton(height: 44))
            }
            .padding(.top, 10)
        }
        .padding(30).frame(width: 480)
    }
}

/// Draws a new pattern twice: a change, a decoy vault or the emergency erase pattern.
private struct PatternSheet: View {
    @ObservedObject var library: LibraryModel
    var purpose: LibraryModel.PatternPurpose
    @State private var first: BoltPattern?
    @State private var state = AppModel.PadState.idle
    @State private var message = ""
    @State private var understood = false
    @State private var erasesICloud = false
    @State private var isBusy = false

    var body: some View {
        VStack(spacing: 0) {
            Text(title).font(.system(size: 24, weight: .semibold)).foregroundStyle(Glass.text)
            Text(message.isEmpty ? detail : message).font(.system(size: 14)).foregroundStyle(message.isEmpty ? Glass.quiet : Glass.warning)
                .multilineTextAlignment(.center).lineSpacing(3).fixedSize(horizontal: false, vertical: true).padding(.top, 8).padding(.bottom, 26)
            if purpose == .emergency && !understood {
                if library.app.cloud.isAvailable {
                    Toggle("Also delete those vaults from iCloud", isOn: $erasesICloud).toggleStyle(.switch).tint(.gray)
                        .font(.system(size: 14)).foregroundStyle(Glass.text).padding(.bottom, 24)
                }
                HStack(spacing: 12) {
                    Button("Cancel") { library.closeSheet() }.buttonStyle(QuietButton(height: 44))
                    Button("I understand") { understood = true }.buttonStyle(MainButton(height: 44))
                }
            } else {
                PatternPad(state: state, isEnabled: !isBusy, onFinish: drew).id(first == nil ? 0 : 1)
                Button("Cancel") { library.closeSheet() }.buttonStyle(QuietButton(height: 44)).padding(.top, 28)
            }
        }
        .padding(30).frame(width: 480)
    }

    private var title: String {
        if first != nil { return "Draw it again" }
        switch purpose {
        case .change: return "Draw a new pattern"
        case .decoy: return "Decoy vault"
        case .emergency: return "Emergency erase pattern"
        }
    }

    private var detail: String {
        if first != nil { return "To confirm" }
        switch purpose {
        case .change: return "It replaces the pattern for the vault you're in."
        case .decoy: return "Draw a pattern for a separate vault. It holds only what you put in it. Your other vaults stay closed."
        case .emergency:
            return understood ? "Draw at least 6 bolts."
                : "Drawing this pattern on the lock screen opens a new, empty vault and erases every other vault on this Mac, including the one you're in now. This can't be undone. Copies on a backup drive are not erased, and other Macs keep theirs."
                + (library.app.cloud.isAvailable ? " iCloud copies stay unless you choose to delete them, which happens as soon as this Mac is online." : "")
        }
    }

    private func drew(_ pattern: BoltPattern) {
        message = ""
        guard pattern.isComplete else { return reject("Draw at least \(BoltPattern.minimumBolts) bolts") }
        guard let first else { self.first = pattern; return }
        guard first == pattern else {
            self.first = nil
            return reject("Those didn't match. Draw a new pattern.")
        }
        isBusy = true
        Task {
            if let problem = await library.setPattern(pattern, for: purpose, erasingICloud: erasesICloud) {
                self.first = nil
                reject(problem)
            }
            isBusy = false
        }
    }

    private func reject(_ text: String) {
        message = text
        state = .wrong
        Task {
            try? await Task.sleep(for: .milliseconds(700))
            state = .idle
        }
    }
}

private struct NewWordsSheet: View {
    @ObservedObject var library: LibraryModel
    var phrase: String

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Your new recovery words").font(.system(size: 24, weight: .semibold)).foregroundStyle(Glass.text)
            Text("Write them on paper before you continue. They replace any earlier words for this vault.").font(.system(size: 14)).foregroundStyle(Glass.quiet)
            WordCard(phrase: phrase)
            HStack(spacing: 12) {
                Spacer()
                Button("Cancel") { library.closeSheet() }.buttonStyle(QuietButton(height: 44))
                Button("I've written them down") { library.setRecoveryWords(phrase) }.buttonStyle(MainButton(height: 44))
            }
        }
        .padding(30).frame(width: 700)
    }
}
