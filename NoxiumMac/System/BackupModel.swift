import AppKit
import MacCore
import VaultStore

/// Copies the encrypted library to the drive or folder the person picked, soon after each change.
@MainActor
final class BackupModel: ObservableObject {
    @Published private(set) var folderName: String?
    @Published private(set) var lastDate: Date?
    @Published private(set) var isRunning = false
    @Published private(set) var problem: String?
    @Published var note: String?

    var manager: () -> VaultManager? = { nil }
    private let defaults: UserDefaults
    private var pending: Task<Void, Never>?
    private var needsAnotherRun = false

    var isSetUp: Bool { folderName != nil }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        folderName = defaults.string(forKey: "backupFolderName")
        lastDate = defaults.object(forKey: "backupDate") as? Date
    }

    /// Returns true when a folder was chosen.
    @discardableResult
    func chooseFolder() -> Bool {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.canChooseFiles = false
        panel.message = "Choose a drive or folder for your encrypted backup. Another drive is safest."
        panel.prompt = "Back Up Here"
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        return use(url)
    }

    @discardableResult
    func use(_ url: URL) -> Bool {
        do {
            let bookmark = try (try? url.bookmarkData(options: .withSecurityScope)) ?? url.bookmarkData()
            defaults.set(bookmark, forKey: "backupBookmark")
            defaults.set(url.lastPathComponent, forKey: "backupFolderName")
            folderName = url.lastPathComponent
            lastDate = nil
            defaults.removeObject(forKey: "backupDate")
            runNow()
            return true
        } catch {
            problem = "That folder can't be used: \(error.localizedDescription)"
            return false
        }
    }

    func forget() {
        pending?.cancel()
        needsAnotherRun = false
        for key in ["backupBookmark", "backupFolderName", "backupDate"] { defaults.removeObject(forKey: key) }
        folderName = nil
        lastDate = nil
        problem = nil
        note = nil
    }

    /// Waits for a quiet moment, so adding many files makes one run.
    func changed() {
        guard isSetUp else { return }
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { runNow() }
        }
    }

    func runNow() {
        guard isSetUp, let manager = manager() else { return }
        guard !isRunning else { needsAnotherRun = true; return }
        guard let folder = resolve() else {
            problem = "The backup folder isn't connected."
            return
        }
        isRunning = true
        problem = nil
        Task {
            do {
                let summary = try await Task.detached(priority: .utility) {
                    let scoped = folder.startAccessingSecurityScopedResource()
                    defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
                    return try VaultBackup.run(manager, into: folder)
                }.value
                // Forgotten while it ran: say nothing about it.
                if isSetUp {
                    lastDate = summary.date
                    defaults.set(summary.date, forKey: "backupDate")
                    if summary.missing > 0 { problem = "\(summary.missing) files are missing from the vault and couldn't be backed up." }
                }
            } catch {
                if isSetUp { problem = "The last backup didn't finish: \(AppModel.text(for: error))" }
            }
            isRunning = false
            if needsAnotherRun { needsAnotherRun = false; changed() }
        }
    }

    private func resolve() -> URL? {
        guard let data = defaults.data(forKey: "backupBookmark") else { return nil }
        var stale = false
        let url = (try? URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale))
            ?? (try? URL(resolvingBookmarkData: data, options: .withoutUI, relativeTo: nil, bookmarkDataIsStale: &stale))
        guard let url else { return nil }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        if stale, let fresh = try? url.bookmarkData(options: .withSecurityScope) { defaults.set(fresh, forKey: "backupBookmark") }
        return url
    }

    var status: String {
        if isRunning { return "Backing up…" }
        guard isSetUp else { return "Not backed up" }
        guard problem == nil, let lastDate else { return problem == nil ? "Backup waiting" : "Backup needs attention" }
        let isToday = Calendar.current.isDateInToday(lastDate)
        return "Backed up " + (isToday ? "at \(lastDate.formatted(date: .omitted, time: .shortened))" : "on \(lastDate.formatted(.dateTime.day().month()))")
    }

    var needsAttention: Bool { !isRunning && (!isSetUp || problem != nil) }
}
