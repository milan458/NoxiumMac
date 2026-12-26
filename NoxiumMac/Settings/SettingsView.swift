import MacCore
import SwiftUI
import VaultCrypto

/// Nothing here says which vault is open or whether there are others.
struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var library: LibraryModel
    @ObservedObject var backup: BackupModel
    @ObservedObject var cloud: CloudModel
    @ObservedObject var licence: LicenceModel
    @ObservedObject var preferences: Preferences
    @ObservedObject private var hotKeys = HotKeys.shared
    @ObservedObject private var updater = Updater.shared
    @State private var key = ""
    @State private var touchIDProblem = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Settings").font(.system(size: 26, weight: .semibold)).foregroundStyle(Glass.text)
                Spacer()
                Button("Done") { library.closeSheet() }.buttonStyle(QuietButton(height: 38, isCompact: true))
            }
            .padding(.bottom, 18)
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if cloud.isAvailable { cloudSection }
                    backupSection
                    openingSection
                    vaultsSection
                    macSection
                    licenceSection
                    updateSection
                    aboutSection
                }
                .padding(.bottom, 10)
            }
            .scrollIndicators(.automatic)
        }
        .padding(30).frame(width: 640).frame(maxHeight: 660)
    }

    // MARK: Sections

    private var cloudSection: some View {
        section("iCloud", note: "Only for the vault you're in. It works with NoxiumVault on your other Macs, not on iPhone.") {
            row("Keep this vault in iCloud", cloud.isOn ? cloud.detail : "Encrypted, and the same on every Mac you open it on", isWarning: cloud.isOn && cloud.needsAttention) {
                Toggle("Keep this vault in iCloud", isOn: Binding(get: { cloud.isOn }, set: { library.confirmICloud($0) })).labelsHidden().toggleStyle(.switch).tint(.gray).disabled(cloud.isChanging)
            }
            if cloud.isOn {
                line
                row("Delete the iCloud copy", "Turns iCloud off and deletes what's there. This Mac keeps its copy.") { small("Delete…") { library.confirmDeleteICloudCopy() }.disabled(cloud.isChanging) }
            }
        }
    }

    private var backupDetail: String {
        if let text = backup.note ?? backup.problem { return text }
        if backup.isSetUp { return backup.status }
        return cloud.isOn ? "iCloud follows every change you make. A drive keeps a separate copy." : "This Mac has the only copy of your vault."
    }

    private var backupSection: some View {
        section("Backup", note: "The copy is encrypted. It updates soon after each change while the drive is connected.") {
            row(backup.folderName ?? "No backup yet", backupDetail, isWarning: (backup.needsAttention && (backup.isSetUp || !cloud.isOn)) || backup.note != nil) {
                if backup.isSetUp { small("Back up now") { backup.runNow() }.disabled(backup.isRunning) }
                small(backup.isSetUp ? "Change…" : "Choose a folder…") { backup.chooseFolder() }
            }
        }
    }

    private var openingSection: some View {
        section("Opening this vault") {
            row("Pattern") { small("Change…") { library.sheet = .pattern(.change) } }
            line
            row("Recovery words", library.hasRecoveryWords ? "Set" : "Not saved yet. If you forget the pattern, nothing else opens this vault.", isWarning: !library.hasRecoveryWords && library.isMain) {
                small(library.hasRecoveryWords ? "Make new words…" : "Make words…") { library.sheet = .words(RecoveryPhrase.generate()) }
            }
            if TouchID.isAvailable, library.isMain {
                line
                row("Touch ID", touchIDProblem.isEmpty ? "Opens your main vault. Changing your fingerprints turns it off." : touchIDProblem, isWarning: !touchIDProblem.isEmpty) {
                    Toggle("Touch ID", isOn: Binding(get: { model.hasTouchIDKey }, set: setTouchID)).labelsHidden().toggleStyle(.switch).tint(.gray)
                }
            }
        }
    }

    private var vaultsSection: some View {
        section("Vaults", note: "Every vault opens with its own pattern on the same lock screen.") {
            row("Decoy vault", "A separate vault that holds only what you put in it") { small("Add…") { library.sheet = .pattern(.decoy) } }
            line
            row("Emergency erase pattern", "Opens an empty vault and erases the others") { small("Set…") { library.sheet = .pattern(.emergency) } }
            line
            row("Check this vault", "Opens every file to make sure it's intact") { small("Check") { library.closeSheet(); library.checkVault() } }
            line
            row("Erase this vault", "Deletes everything in the vault you're in") { small("Erase…") { library.confirmEraseVault() } }
        }
    }

    private var macSection: some View {
        section("This Mac", note: "NoxiumVault also locks when your Mac sleeps, the screen locks, you close the window, or after 5 minutes without use.") {
            row("Lock from any app", hotKeys.unavailable.contains(.lock) ? "Another app uses this shortcut. Choose a different letter." : "Control-Option and this letter", isWarning: hotKeys.unavailable.contains(.lock)) {
                Picker("Letter", selection: $preferences.lockKey) { ForEach(HotKeys.lockLetters, id: \.self) { Text("⌃⌥\($0)").tag($0) } }.labelsHidden().frame(width: 90)
            }
            line
            row("Hide from screenshots", "A small extra. macOS can't promise it stops every screen recorder.") {
                Toggle("Hide from screenshots", isOn: $preferences.hidesFromCapture).labelsHidden().toggleStyle(.switch).tint(.gray)
            }
        }
    }

    private var licenceSection: some View {
        section("Licence", note: "The free version holds 150 photos and files, 10 videos and 1 decoy vault. You can always open, export and back up everything.") {
            if let record = licence.record {
                row("NoxiumVault for Mac", "Licensed, key \(record.shortKey)") { small("Remove from this Mac") { licence.deactivate() }.disabled(licence.isBusy) }
            } else {
                row("Buy NoxiumVault", "Pay once, for 2 Macs, with no limits. Checkout opens in your browser and your key comes by email.") {
                    small("Buy…") { NSWorkspace.shared.open(LicenceProducts.checkout) }
                }
                line
                HStack(spacing: 10) {
                    GlassField(placeholder: "Licence key", text: $key).onSubmit { licence.activate(key) }
                    small("Activate") { licence.activate(key) }.disabled(key.isEmpty || licence.isBusy)
                }
                .padding(14)
            }
            if !licence.message.isEmpty { Text(licence.message).font(.system(size: 13)).foregroundStyle(Glass.warning).padding(.horizontal, 16).padding(.bottom, 12) }
        }
    }

    private var updateSection: some View {
        section("Updates") {
            row("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")",
                updater.isAvailable ? "" : "This is a test build, so it doesn't update itself") {
                if updater.isAvailable { small("Check now") { updater.check() }.disabled(!updater.canCheck) }
            }
            if updater.isAvailable {
                line
                row("Check automatically", "Once a day. Nothing about you or your vault is sent.") {
                    Toggle("Check automatically", isOn: Binding(get: { updater.checksAutomatically }, set: { updater.checksAutomatically = $0 })).labelsHidden().toggleStyle(.switch).tint(.gray)
                }
            }
        }
    }

    private var aboutSection: some View {
        section("How it protects you") {
            VStack(alignment: .leading, spacing: 10) {
                Text("Files, names, dates and places are encrypted on this Mac with AES-256. Your pattern is never stored.")
                Text("If you lose both the pattern and the recovery words, nobody can open the vault, including us.")
                Text("Someone who can look closely at this Mac's disk may be able to tell that more than one vault exists. They still can't open them.")
                Text("NoxiumVault goes online only to check a licence, look for updates, and use iCloud if you turn it on.")
            }
            .font(.system(size: 13)).foregroundStyle(Glass.text).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading).padding(16)
        }
    }

    private func setTouchID(_ on: Bool) {
        do {
            try model.setTouchID(on)
            touchIDProblem = ""
        } catch { touchIDProblem = "Touch ID couldn't be changed: \(error.localizedDescription)" }
    }

    // MARK: Pieces

    private var line: some View { Rectangle().fill(.white.opacity(0.10)).frame(height: 1).padding(.horizontal, 16) }

    private func section<Content: View>(_ title: String, note: String = "", @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Glass.quiet).padding(.leading, 4).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 0) { content() }.frame(maxWidth: .infinity, alignment: .leading).card(radius: 20)
            if !note.isEmpty { Text(note).font(.system(size: 12)).foregroundStyle(Glass.quiet).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4) }
        }
    }

    private func row<Trailing: View>(_ title: String, _ detail: String = "", isWarning: Bool = false, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 14, weight: .medium)).foregroundStyle(Glass.text)
                if !detail.isEmpty { Text(detail).font(.system(size: 12)).foregroundStyle(isWarning ? Glass.warning : Glass.quiet).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 12)
            trailing()
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    private func small(_ title: String, action: @escaping () -> Void) -> some View { Button(title, action: action).buttonStyle(QuietButton(height: 32, isCompact: true)) }
}
