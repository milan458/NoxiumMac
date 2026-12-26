import AppKit
import Combine
import Sparkle

/// Updates through Sparkle. The feed and every update must be signed with the key whose public half is
/// in Info.plist, so someone who takes over the download page still can't ship a fake version.
/// Nothing about the vault or this Mac is sent: it only downloads the feed.
@MainActor
final class Updater: NSObject, ObservableObject {
    static let shared = Updater()

    @Published private(set) var canCheck = false
    /// An update waits while this is true, so it never restarts NoxiumVault in the middle of adding files.
    var isBusy: () -> Bool = { false }

    private var controller: SPUStandardUpdaterController?
    private var watching: AnyCancellable?

    /// Test builds have no key, so they don't update themselves.
    var isAvailable: Bool { controller != nil }

    func start() {
        let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String ?? ""
        guard controller == nil, key.count >= 40 else { return }
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: self)
        self.controller = controller
        watching = controller.updater.publisher(for: \.canCheckForUpdates).receive(on: RunLoop.main).sink { [weak self] in self?.canCheck = $0 }
    }

    func check() {
        NSApp.activate(ignoringOtherApps: true)
        controller?.checkForUpdates(nil)
    }

    var checksAutomatically: Bool {
        get { controller?.updater.automaticallyChecksForUpdates ?? false }
        set {
            objectWillChange.send()
            controller?.updater.automaticallyChecksForUpdates = newValue
        }
    }

    private func whenFree(_ work: @escaping () -> Void) {
        Task {
            while isBusy() { try? await Task.sleep(for: .seconds(1)) }
            work()
        }
    }
}

// Sparkle calls these on the main thread.
extension Updater: SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    nonisolated func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem, untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        MainActor.assumeIsolated {
            guard isBusy() else { return false }
            whenFree(installHandler)
            return true
        }
    }

    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }
}
