import AppKit
import MacCore
import Security
import VaultCrypto
import VaultStore

/// Decides when each vault syncs, and says how the open one is doing. Nothing is shown about a vault
/// that isn't open, even while it is still sending.
@MainActor
final class CloudModel: ObservableObject {
    @Published private(set) var isOn = false
    @Published private(set) var waiting = VaultSync.Waiting()
    @Published private(set) var problem: Problem?
    @Published private(set) var hasChecked = false
    @Published private(set) var isChanging = false

    struct Problem: Equatable {
        var text: String
        /// Something to act on, not just a dropped connection.
        var needsAttention: Bool
    }

    /// Nil in a build that isn't signed for iCloud.
    let vaults: CloudVaults?
    let state: CloudState?
    var manager: () -> VaultManager? = { nil }

    private struct Open {
        var session: VaultSession
        var box: SessionBox
        var arrived: @MainActor () -> Void
        var copyIsGone: @MainActor () -> Void
    }
    private var open: Open?
    private var rounds: [String: (sync: VaultSync, task: Task<Void, Error>)] = [:]
    private var again: Set<String> = []
    private var soon: Task<Void, Never>?
    private var timer: Timer?

    var isAvailable: Bool { vaults != nil }
    var isSyncing: Bool { !rounds.isEmpty }

    init(database: CloudDatabase?, root: URL) {
        state = database == nil ? nil : try? CloudState(root: root)
        if let database, let state { vaults = CloudVaults(cloud: database, state: state) } else { vaults = nil }
        guard vaults != nil else { return }
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    deinit { timer?.invalidate() }

    /// The real iCloud, if this build is signed for it. CloudKit stops an app that asks without permission.
    nonisolated static func system() -> CloudDatabase? {
        guard let task = SecTaskCreateFromSelf(nil),
              let allowed = SecTaskCopyValueForEntitlement(task, "com.apple.developer.icloud-container-identifiers" as CFString, nil) as? [String],
              allowed.contains(CloudKitDatabase.container) else { return nil }
        return CloudKitDatabase()
    }

    // MARK: The open vault

    func opened(_ session: VaultSession, arrived: @escaping @MainActor () -> Void, copyIsGone: @escaping @MainActor () -> Void) {
        guard let vaults, let state else { return }
        open = Open(session: session, box: SessionBox(session), arrived: arrived, copyIsGone: copyIsGone)
        isOn = state.isSyncing(session.record)
        waiting = .init()
        problem = nil
        hasChecked = false
        if !isOn, session.meta.backupEnabled, let manager = manager() {
            // From a folder backup made while iCloud was on. Its copy may have been deleted since, so ask again.
            try? vaults.copyIsGone(session, manager: manager)
        }
        if isOn { start(session.record) }
    }

    /// Whatever is still being sent or downloaded carries on: it needs no key.
    func closed() {
        open?.box.clear()
        open = nil
        soon?.cancel()
        isOn = false
        waiting = .init()
        problem = nil
        hasChecked = false
    }

    /// Waits for a quiet moment, so adding many files makes one round.
    func changed() {
        guard isOn else { return }
        soon?.cancel()
        soon = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { syncNow() }
        }
    }

    func syncNow() { if isOn, let open { start(open.session.record) } }

    func want(_ itemId: String) {
        guard isOn, let open else { return }
        rounds[open.session.vaultId]?.sync.want(itemId)
        syncNow()
    }

    // MARK: Rounds

    /// Once a minute: looks for changes from other Macs, and finishes what a locked vault still has to send.
    func tick() {
        syncNow()
        guard let vaults, let state, let manager = manager() else { return }
        let openId = open?.session.vaultId
        Task {
            let unfinished = await Task.detached(priority: .utility) { () -> [VaultRecord] in
                try? await vaults.deleteWaitingCopies()
                return vaults.unfinished(in: manager, state: state)
            }.value
            for vault in unfinished where vault.id != openId && vault.id != open?.session.vaultId { start(vault) }
        }
    }

    private func start(_ vault: VaultRecord) {
        guard let vaults, let manager = manager() else { return }
        guard rounds[vault.id] == nil else { again.insert(vault.id); return }
        let sync = vaults.sync(for: vault, manager: manager)
        let id = vault.id
        let box = open?.session.vaultId == id ? open?.box : nil
        sync.onArrival = { Task { @MainActor [weak self] in if self?.open?.session.vaultId == id { self?.open?.arrived() } } }
        sync.onProgress = { waiting in Task { @MainActor [weak self] in if self?.open?.session.vaultId == id { self?.waiting = waiting } } }
        let work = Task.detached(priority: .utility) {
            let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Syncing")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            try await sync.run { box?.session }
        }
        rounds[id] = (sync, work)
        Task {
            let result = await work.result
            rounds[id] = nil
            finished(id, result, sync)
            if again.remove(id) != nil, let open, open.session.vaultId == id, isOn { start(open.session.record) }
        }
    }

    private func finished(_ id: String, _ result: Result<Void, Error>, _ sync: VaultSync) {
        guard let open, open.session.vaultId == id, isOn else { return }
        switch result {
        case .success:
            problem = nil
            hasChecked = true
        case .failure(CloudError.copyGone):
            again.remove(id)
            guard let vaults, let manager = manager(), (try? vaults.copyIsGone(open.session, manager: manager)) != nil else { return }
            isOn = false
            open.copyIsGone()
        case .failure(is CancellationError):
            break
        case .failure(let error):
            problem = Self.problem(for: error)
        }
        if let waiting = try? sync.waiting() { self.waiting = waiting }
    }

    /// Stops work on vaults that were just erased from this Mac.
    func stop(_ ids: [String]) {
        for id in ids { rounds[id]?.task.cancel(); again.remove(id) }
        tick()
    }

    // MARK: On and off

    func turnOn() async -> String? {
        let failed = await change { vaults, manager, session in try await vaults.turnOn(session, manager: manager) }
        guard failed == nil, open != nil else { return failed }
        isOn = true
        hasChecked = false
        syncNow()
        return nil
    }

    func turnOff(deletingCopy: Bool) async -> String? {
        if let session = open?.session { rounds[session.vaultId]?.task.cancel() }
        let failed = await change { vaults, manager, session in try vaults.turnOff(session, manager: manager, deletingCopy: deletingCopy) }
        guard failed == nil else { return failed }
        isOn = false
        problem = nil
        waiting = .init()
        tick()
        return nil
    }

    private func change(_ work: @escaping @Sendable (CloudVaults, VaultManager, VaultSession) async throws -> Void) async -> String? {
        guard let vaults, let manager = manager(), let session = open?.session, !isChanging else { return "Try again in a moment." }
        isChanging = true
        defer { isChanging = false }
        do {
            try await Task.detached(priority: .userInitiated) { try await work(vaults, manager, session) }.value
            return nil
        } catch { return Self.problem(for: error).text }
    }

    // MARK: Opening from iCloud

    /// Whether the lock screen may ask iCloud about a pattern that opened nothing here. Only once a vault
    /// here uses iCloud, and never after an emergency erase.
    var canLookUp: Bool { state?.isInUse == true }

    // MARK: Words

    var status: String {
        if problem?.needsAttention == true { return "iCloud needs attention" }
        if waiting.toDownload > 0 { return "Downloading \(waiting.toDownload) from iCloud" }
        if waiting.toSend > 0 { return problem == nil ? "Sending \(waiting.toSend) to iCloud" : "\(waiting.toSend) waiting for iCloud" }
        if !hasChecked { return problem == nil ? "Checking iCloud…" : "iCloud is waiting" }
        return "iCloud is up to date"
    }

    var needsAttention: Bool { problem?.needsAttention == true || waiting.missing > 0 }

    var detail: String {
        if let problem { return problem.text }
        if waiting.missing > 0 { return "\(waiting.missing) files are missing from this Mac, so they can't be sent." }
        return status
    }

    static func problem(for error: Error) -> Problem {
        func act(_ text: String) -> Problem { Problem(text: text, needsAttention: true) }
        switch error {
        case CloudError.offline: return Problem(text: "You're offline. It carries on when you're connected.", needsAttention: false)
        case CloudError.busy, CloudError.zoneGone, CloudError.tokenExpired: return Problem(text: "iCloud is busy. NoxiumVault will try again in a minute.", needsAttention: false)
        case CloudError.noAccount: return act("Sign in to iCloud in System Settings, and turn on iCloud Drive.")
        case CloudError.restricted: return act("iCloud isn't allowed on this Mac.")
        case CloudError.full: return act("Your iCloud storage is full. Everything is still safe on this Mac.")
        case CloudError.differentAccount: return act("This Mac is signed in to a different Apple Account, so nothing is sent. Sign back in, or turn iCloud off for this vault.")
        case CloudError.newerVersion: return act("Another Mac uses a newer version of NoxiumVault. Update this one to carry on.")
        case CloudError.stillDownloading: return act("Some files are still only in iCloud. Wait until they've downloaded, then try again.")
        case CloudError.copyGone: return act("The iCloud copy was deleted.")
        case CloudError.other(let text): return act("iCloud said: \(text)")
        default: return act(error.localizedDescription)
        }
    }
}

/// The open vault, for work running in the background. Emptied on locking.
final class SessionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var held: VaultSession?
    init(_ session: VaultSession) { held = session }
    var session: VaultSession? { lock.lock(); defer { lock.unlock() }; return held }
    func clear() { lock.lock(); held = nil; lock.unlock() }
}
