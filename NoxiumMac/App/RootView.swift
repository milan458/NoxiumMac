import SwiftUI

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var window: WindowActions

    var body: some View {
        ZStack(alignment: .topLeading) {
            WindowDragArea().frame(height: 60)
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            if model.stage != .open { WindowButtons(actions: window).padding(.leading, 21).padding(.top, 20) }
        }
        .glass(radius: 30, fill: isPadOnly ? 0.42 : 0.50, backdrop: .window)
        .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
        .tint(Glass.text)
    }

    private var isPadOnly: Bool { WindowController.size(for: model.stage).width == 500 }

    @ViewBuilder
    private var content: some View {
        switch model.stage {
        case .welcome: WelcomeView()
        case .newPattern, .confirmPattern, .restore, .restoreFromCloud, .locked: LockView()
        case .words(let phrase): SaveWordsView(phrase: phrase)
        case .checkWords(let phrase): CheckWordsView(phrase: phrase)
        case .chooseBackup: ChooseBackupView(backup: model.backup, cloud: model.cloud)
        case .open:
            if let library = model.library {
                LibraryView(library: library, backup: model.backup, cloud: model.cloud, window: window)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98)))
            }
        case .broken(let reason):
            VStack(spacing: 10) {
                Text("NoxiumVault couldn't open its storage").font(.system(size: 24, weight: .semibold))
                Text(reason).foregroundStyle(Glass.quiet)
                Text("Nothing has been deleted. Restart your Mac and try again.").foregroundStyle(Glass.quiet)
            }
            .foregroundStyle(Glass.text)
        }
    }
}
