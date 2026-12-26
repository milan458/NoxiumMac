import SwiftUI
import VaultCrypto

struct WelcomeView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HStack(spacing: 40) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Make your first vault").font(.system(size: 38, weight: .semibold)).foregroundStyle(Glass.text)
                Text("Draw a pattern only you know. It locks your photos, videos and files on this Mac.")
                    .font(.system(size: 16)).foregroundStyle(Glass.quiet).lineSpacing(4).padding(.top, 14).padding(.bottom, 26)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 20) {
                    step(1, "Draw at least 6 bolts", "Then draw it again to confirm")
                    step(2, "Save your 8 recovery words", "They open the vault if you forget the pattern")
                    step(3, "Choose where to back up", "An encrypted copy on a drive or folder you pick")
                }
                HStack(spacing: 12) {
                    Button("Draw a pattern") { model.startNewPattern() }.buttonStyle(MainButton(height: 48)).keyboardShortcut(.defaultAction)
                    Button("Open a backup") { model.chooseBackupToOpen() }.buttonStyle(QuietButton(height: 48))
                }
                .disabled(model.isBusy)
                .padding(.top, 32)
                if model.cloud.isAvailable {
                    Button("Open from iCloud") { model.startFromCloud() }.buttonStyle(QuietButton(height: 48)).disabled(model.isBusy).padding(.top, 12)
                        .help("Open a vault from another Mac")
                }
                Text(model.message).font(.system(size: 13)).foregroundStyle(Glass.warning).frame(minHeight: 20).padding(.top, 12)
            }
            .frame(width: 410, alignment: .leading)
            Laptop().frame(maxWidth: .infinity)
        }
        .padding(.leading, 60)
        .padding(.trailing, 26)
        .frame(maxHeight: .infinity)
    }

    private func step(_ number: Int, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text("\(number)").font(.system(size: 13, weight: .semibold)).foregroundStyle(Glass.text)
                .frame(width: 30, height: 30).background(Circle().fill(.white.opacity(0.13)))
                .overlay(Circle().strokeBorder(.white.opacity(0.2), lineWidth: 1))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Glass.text)
                Text(detail).font(.system(size: 14)).foregroundStyle(Glass.quiet)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The drawing on the first screen.
private struct Laptop: View {
    private let shape = [16, 11, 6, 12, 18, 13, 8]

    var body: some View {
        VStack(spacing: 0) {
            Canvas { context, size in
                func point(_ bolt: Int) -> CGPoint {
                    CGPoint(x: size.width / 2 + CGFloat(bolt % 5 - 2) * 42, y: size.height / 2 + CGFloat(bolt / 5 - 2) * 42)
                }
                for (index, pair) in zip(shape, shape.dropFirst()).enumerated() {
                    var path = Path()
                    path.move(to: point(pair.0))
                    path.addLine(to: point(pair.1))
                    let colors = [Glass.spectrum(at: Double(index) / 6), Glass.spectrum(at: Double(index + 1) / 6)]
                    context.stroke(path, with: .linearGradient(Gradient(colors: colors), startPoint: point(pair.0), endPoint: point(pair.1)), lineWidth: 5)
                }
                for bolt in 0..<BoltPattern.boltCount {
                    let p = point(bolt)
                    let color = shape.firstIndex(of: bolt).map { Glass.spectrum(at: Double($0) / 6) } ?? Color(hex: 0x5C5C64)
                    context.fill(Path(ellipseIn: CGRect(x: p.x - 8.5, y: p.y - 8.5, width: 17, height: 17)), with: .color(color))
                }
            }
            .frame(height: 290)
            .card(radius: 24)
            .padding(.horizontal, 28)
            UnevenRoundedRectangle(bottomLeadingRadius: 14, bottomTrailingRadius: 14)
                .fill(LinearGradient(colors: [Color(hex: 0x6A6A72), Color(hex: 0x3C3C42)], startPoint: .top, endPoint: .bottom))
                .frame(height: 15)
        }
        .accessibilityHidden(true)
    }
}

/// The eight words, on a card that is easy to copy down.
struct WordCard: View {
    var phrase: String

    var body: some View {
        let words = RecoveryPhrase.words(in: phrase)
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
            ForEach(Array(words.enumerated()), id: \.offset) { index, word in
                HStack(spacing: 8) {
                    Text("\(index + 1)").font(.system(size: 12, weight: .medium)).foregroundStyle(Glass.quiet)
                    Text(word).font(.system(size: 17, weight: .semibold)).foregroundStyle(Glass.text)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14).frame(height: 52).card(radius: 16)
                .accessibilityElement(children: .combine)
            }
        }
    }
}

struct SaveWordsView: View {
    @EnvironmentObject private var model: AppModel
    var phrase: String

    var body: some View {
        SetupPage(title: "Save your 8 recovery words",
                  detail: "They open your vault if you forget the pattern. Write them on paper and keep it somewhere safe. We can't recover them for you.") {
            WordCard(phrase: phrase)
        } buttons: {
            Button("I've written them down") { model.savedWords(phrase) }.buttonStyle(MainButton()).keyboardShortcut(.defaultAction)
        }
    }
}

struct CheckWordsView: View {
    @EnvironmentObject private var model: AppModel
    var phrase: String
    @State private var asked: [Int] = [1, 5]
    @State private var answers: [Int: String] = [:]
    @FocusState private var focused: Int?

    var body: some View {
        SetupPage(title: "Check two of your words", detail: "So you know the ones you saved are right.") {
            HStack(spacing: 16) {
                ForEach(asked, id: \.self) { index in
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Word \(index + 1)").font(.system(size: 13, weight: .medium)).foregroundStyle(Glass.quiet)
                        GlassField(placeholder: "Type it here", text: Binding(get: { answers[index] ?? "" }, set: { answers[index] = $0 }))
                            .focused($focused, equals: index)
                            .onSubmit { if index == asked.first { focused = asked.last } else { check() } }
                            .accessibilityLabel("Word \(index + 1)")
                    }
                }
            }
            .frame(maxWidth: 520)
        } buttons: {
            Button("Show the words again") { model.showWordsAgain(phrase) }.buttonStyle(QuietButton())
            Button("Continue", action: check).buttonStyle(MainButton()).disabled(model.isBusy)
        }
        .onAppear {
            asked = Array((0..<RecoveryPhrase.words(in: phrase).count).shuffled().prefix(2)).sorted()
            focused = asked.first
        }
    }

    private func check() { model.confirmWords(phrase, answers: Dictionary(uniqueKeysWithValues: asked.map { ($0, answers[$0] ?? "") })) }
}

struct ChooseBackupView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var backup: BackupModel
    @ObservedObject var cloud: CloudModel

    var body: some View {
        SetupPage(title: "Choose where to back up",
                  detail: "This Mac has the only copy of your vault. Pick a drive or folder and NoxiumVault keeps an encrypted copy there. Another drive is safest."
                    + (cloud.isAvailable ? " iCloud keeps one too, and shares the vault with your other Macs." : "")) {
            HStack(spacing: 14) {
                Image(systemName: "externaldrive").font(.system(size: 22)).foregroundStyle(Glass.text)
                VStack(alignment: .leading, spacing: 3) {
                    Text("It stays encrypted").font(.system(size: 15, weight: .semibold)).foregroundStyle(Glass.text)
                    Text("Only your pattern or your recovery words open it, on this Mac or another one.").font(.system(size: 14)).foregroundStyle(Glass.quiet)
                }
                Spacer(minLength: 0)
            }
            .padding(18).card(radius: 20)
            if let problem = backup.problem { Text(problem).font(.system(size: 13)).foregroundStyle(Glass.warning) }
        } buttons: {
            Button("Not now") { model.finishSetup() }.buttonStyle(QuietButton())
            if cloud.isAvailable { Button("Use iCloud") { model.finishSetup(usingICloud: true) }.buttonStyle(QuietButton()) }
            Button("Choose a folder") { if backup.chooseFolder() { model.finishSetup() } }.buttonStyle(MainButton()).keyboardShortcut(.defaultAction)
        }
    }
}

private struct SetupPage<Content: View, Buttons: View>: View {
    @EnvironmentObject private var model: AppModel
    var title: String
    var detail: String
    @ViewBuilder var content: Content
    @ViewBuilder var buttons: Buttons

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            VStack(alignment: .leading, spacing: 12) {
                Text(title).font(.system(size: 32, weight: .semibold)).foregroundStyle(Glass.text)
                Text(detail).font(.system(size: 16)).foregroundStyle(Glass.quiet).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
            }
            content
            HStack(spacing: 12) { buttons }
            Text(model.message).font(.system(size: 13)).foregroundStyle(Glass.warning).frame(minHeight: 18)
        }
        .frame(width: 720, alignment: .leading)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct GlassField: View {
    var placeholder: String
    @Binding var text: String

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .autocorrectionDisabled()
            .font(.system(size: 15))
            .foregroundStyle(Glass.text)
            .padding(.horizontal, 16)
            .frame(height: 46)
            .card(radius: 16)
    }
}
