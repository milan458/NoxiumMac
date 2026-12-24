import SwiftUI
import VaultCrypto
import VaultStore

/// Every screen with the pad on its own: unlocking, making a vault and opening a backup.
struct LockView: View {
    @EnvironmentObject private var model: AppModel
    @State private var usesWords = false

    var body: some View {
        VStack(spacing: 0) {
            Text(title).font(.system(size: 26, weight: .semibold)).foregroundStyle(Glass.text)
            Group {
                if let until = model.lockedUntil, model.stage == .locked { Countdown(until: until) } else {
                    Text(model.message.isEmpty ? detail : model.message).foregroundStyle(model.message.isEmpty ? Glass.quiet : Glass.warning)
                }
            }
            .font(.system(size: 14))
            .multilineTextAlignment(.center)
            .frame(minHeight: 36)
            .padding(.horizontal, 40)
            .padding(.bottom, 12)

            if usesWords {
                WordsEntry(onDone: useWords)
                    .frame(width: PatternPad.side, height: PatternPad.side)
            } else {
                PatternPad(state: model.pad, isEnabled: !model.isBusy) { model.drew($0) }
                    // A fresh pad for each step.
                    .id(step)
            }

            Spacer(minLength: 0)
            footer
            Spacer(minLength: 0)
        }
        .padding(.top, 56)
        .padding(.bottom, 12)
        .overlay(alignment: .bottom) {
            if let progress = model.progress { ProgressView(value: progress).padding(.horizontal, 60).padding(.bottom, 14).accessibilityLabel("Opening the backup") }
        }
        .onChange(of: model.stage) { usesWords = false }
    }

    private func useWords(_ words: String) {
        switch model.stage {
        case .restore: model.finishRestore(.passphrase(words))
        case .restoreFromCloud: model.openFromCloud(.passphrase(words))
        default: model.unlock(.passphrase(words))
        }
    }

    private var step: Int {
        switch model.stage {
        case .newPattern: return 1
        case .confirmPattern: return 2
        case .restore: return 3
        case .restoreFromCloud: return 4
        default: return 0
        }
    }

    private var title: String {
        switch model.stage {
        case .confirmPattern: return "Draw it again"
        case .restore: return "Open your backup"
        case .restoreFromCloud: return "Open from iCloud"
        case .newPattern: return "Draw a new pattern"
        default: return usesWords ? "Use recovery phrase" : "Draw your pattern"
        }
    }

    private var detail: String {
        switch model.stage {
        case .newPattern: return "Join at least 6 bolts"
        case .confirmPattern: return "To make sure you'll remember it"
        case .restore, .restoreFromCloud: return "Draw the pattern that opened that vault"
        default: return usesWords ? "Type your 8 words in order" : "Each pattern you set opens its own vault"
        }
    }

    @ViewBuilder
    private var footer: some View {
        switch model.stage {
        case .newPattern, .confirmPattern:
            Button("Back") { model.startOver() }.buttonStyle(QuietButton(height: 44))
        case .restore, .restoreFromCloud:
            HStack(spacing: 12) {
                Button("Back") { model.startOver() }.buttonStyle(QuietButton(height: 44))
                Button(usesWords ? "Draw pattern" : "Use recovery phrase") { usesWords.toggle() }.buttonStyle(QuietButton(height: 44))
            }
            .disabled(model.isBusy)
        default:
            VStack(spacing: 14) {
                if model.hasTouchIDKey {
                    Button { model.unlockWithTouchID() } label: { Label("Open main vault with Touch ID", systemImage: "touchid") }
                        .buttonStyle(QuietButton(height: 44))
                }
                Button(usesWords ? "Draw pattern" : "Use recovery phrase") { usesWords.toggle(); model.message = "" }
                    .buttonStyle(.plain)
                    .font(.system(size: 13))
                    .foregroundStyle(Glass.quiet)
            }
            .disabled(model.isBusy)
        }
    }
}

private struct Countdown: View {
    @EnvironmentObject private var model: AppModel
    var until: Date

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let left = until.timeIntervalSince(context.date)
            Text(left > 0 ? "Too many tries. Try again in \(Format.length(left))" : (model.message.isEmpty ? "You can try again" : model.message))
                .foregroundStyle(Glass.warning)
        }
    }
}

private struct WordsEntry: View {
    @EnvironmentObject private var model: AppModel
    var onDone: (String) -> Void
    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(spacing: 18) {
            TextField("Your recovery words", text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 17))
                .foregroundStyle(Glass.text)
                .lineLimit(4, reservesSpace: true)
                .autocorrectionDisabled()
                .focused($isFocused)
                .padding(18)
                .card(radius: 22)
                .onSubmit(submit)
            Button("Open vault", action: submit)
                .buttonStyle(MainButton())
                .disabled(RecoveryPhrase.words(in: text).count < 6 || model.isBusy)
        }
        .padding(.horizontal, 10)
        .onAppear { isFocused = true }
    }

    private func submit() {
        guard RecoveryPhrase.words(in: text).count >= 6 else { return }
        onDone(text)
    }
}
