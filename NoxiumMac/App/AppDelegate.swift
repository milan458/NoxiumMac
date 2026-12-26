import AppKit
import Combine
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var model: AppModel?
    private var windows: WindowController?
    private var statusItem: StatusItemController?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var watching: Set<AnyCancellable> = []

    private var isTesting: Bool { ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil || NSClassFromString("XCTestCase") != nil }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        guard !isTesting else { return }
        let model = AppModel()
        self.model = model
        NSApp.mainMenu = MainMenu.make(target: self)
        let windows = WindowController(model: model)
        self.windows = windows
        statusItem = StatusItemController(model: model) { [weak windows] in windows?.show() }

        HotKeys.shared.onPress = { [weak self] in self?.pressed($0) }
        HotKeys.shared.register(model.preferences.hotKeys)
        model.preferences.$lockKey.dropFirst().receive(on: RunLoop.main).sink { [weak model] _ in
            if let model { HotKeys.shared.register(model.preferences.hotKeys) }
        }.store(in: &watching)

        observeLockEvents()
        windows.show()
        NSApp.servicesProvider = self
        model.licence.checkIfDue()
        Updater.shared.isBusy = { [weak model] in model?.library?.importing != nil || model?.backup.isRunning == true }
        Updater.shared.start()
    }

    func applicationDidBecomeActive(_ notification: Notification) { model?.cloud.syncNow() }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        windows?.show()
        return false
    }

    /// The menu bar item stays when the window is closed.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) { model?.lock() }

    private func pressed(_ key: HotKeys.Key) {
        switch key {
        case .lock: model?.lock()
        case .sealCopied: statusItem?.sealCopied()
        case .quickOpen: windows?.show()
        }
    }

    private func observeLockEvents() {
        let workspace = NSWorkspace.shared.notificationCenter
        let events: [(NotificationCenter, Notification.Name)] = [
            (workspace, NSWorkspace.willSleepNotification),
            (workspace, NSWorkspace.screensDidSleepNotification),
            (workspace, NSWorkspace.sessionDidResignActiveNotification),
            (DistributedNotificationCenter.default(), Notification.Name("com.apple.screenIsLocked")),
        ]
        for (center, name) in events {
            let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.model?.lock() }
            }
            observers.append((center, observer))
        }
    }

    /// "Send to NoxiumVault" on the right-click menu in Finder. The name is in Info.plist.
    @objc func sendToNoxium(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        statusItem?.receive(FileDropView.files(on: pasteboard))
    }

    // MARK: Menu actions

    @objc func checkForUpdates() { Updater.shared.check() }
    @objc func addFiles() { windows?.show(); model?.library?.chooseFiles() }
    @objc func exportSelection() { model?.library?.exportSelected() }
    @objc func toggleFavourite() { model?.library?.toggleFavouriteSelected() }
    @objc func showFavourites() { model?.library?.show(.favourites) }
    @objc func newAlbum() { model?.library?.sheet = .prompt(.newAlbum(adding: [])) }
    @objc func lockVault() { model?.lock() }
    @objc func backUpNow() { model?.backup.runNow(); model?.cloud.syncNow() }
    @objc func showSettings() { windows?.show(); model?.library?.sheet = .settings }
    @objc func closeWindow() { windows?.close() }
    @objc func showWindow() { windows?.show() }
    @objc func minimiseWindow() { windows?.window.miniaturize(nil) }
    @objc func sortItems(_ item: NSMenuItem) { model?.library?.setSort(MainMenu.sorts[item.tag].0) }
    @objc func showKind(_ item: NSMenuItem) { model?.library?.show(.kind(LibraryModel.Kind.allCases[item.tag])) }
}

extension AppDelegate: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(closeWindow), #selector(showWindow), #selector(minimiseWindow):
            return true
        case #selector(checkForUpdates):
            item.isHidden = !Updater.shared.isAvailable
            return Updater.shared.canCheck
        case #selector(exportSelection):
            return model?.library?.selection.isEmpty == false
        case #selector(toggleFavourite):
            return model?.library.map { !$0.selection.isEmpty && $0.place != .deleted && $0.sheet == nil } == true
        case #selector(sortItems(_:)):
            item.state = model?.library?.sort == MainMenu.sorts[item.tag].0 ? .on : .off
            return model?.stage == .open
        default:
            return model?.stage == .open
        }
    }
}
