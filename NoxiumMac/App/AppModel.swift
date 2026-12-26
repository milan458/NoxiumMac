import AppKit
import CryptoKit
import MacCore
import VaultCrypto
import VaultStore

/// Setup, locking and unlocking. What happens inside an open vault is in `LibraryModel`.
@MainActor
final class AppModel: ObservableObject {
    enum Stage: Equatable {
        case welcome
        case newPattern
        case confirmPattern(BoltPattern)
        case words(String)
        case checkWords(String)
        case chooseBackup
        case restore
        case restoreFromCloud
        case locked
        case open
        case broken(String)
    }

    enum PadState { case idle, wrong, right }

    @Published private(set) var stage: Stage = .locked
    @Published private(set) var pad: PadState = .idle
    @Published private(set) var isBusy = false
    @Published private(set) var progress: Double?
    @Published var message = ""
    @Published private(set) var lockedUntil: Date?
    @Published private(set) var library: LibraryModel?
    @Published private(set) var hasTouchIDKey = false

    let preferences: Preferences
    let licence: LicenceModel
    let backup: BackupModel
    let inbox: SealedInbox
    let cloud: CloudModel

    private(set) var manager: VaultManager?
    private let root: URL
    private let kdfParams: KDFParams
    private var libraryURL: URL { root.appendingPathComponent("Library", isDirectory: true) }
    private var stagingURL: URL { root.appendingPathComponent("Restoring", isDirectory: true) }
    private var newVault: VaultSession?
    private var restoring: BackupRestore?
    private var lastActivity = Date()
    private var idleTimer: Timer?

    static let idleLimit: TimeInterval = 5 * 60

    init(root: URL? = nil, defaults: UserDefaults = .standard, kdfParams: KDFParams = .standard, iCloud: CloudDatabase? = CloudModel.system()) {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.root = root ?? support.appendingPathComponent("Noxium", isDirectory: true)
        self.kdfParams = kdfParams
        preferences = Preferences(defaults: defaults)
        licence = LicenceModel(defaults: defaults)
        backup = BackupModel(defaults: defaults)
        inbox = SealedInbox(root: self.root.appendingPathComponent("Inbox", isDirectory: true))
        cloud = CloudModel(database: iCloud, root: self.root.appendingPathComponent("Cloud", isDirectory: true))
        backup.manager = { [weak self] in self?.manager }
        cloud.manager = { [weak self] in self?.manager }
        openLibrary()
        let timer = Timer(timeInterval: 10, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.lockIfIdle() }
        }
        RunLoop.main.add(timer, forMode: .common)
        idleTimer = timer
    }

    private func openLibrary() {
        do {
            try? FileManager.default.removeItem(at: stagingURL)
            let manager = try MacVault.manager(in: libraryURL, kdfParams: kdfParams)
            self.manager = manager
            let vaults = cloud.vaults
            manager.onVaultErased = { vaults?.erased($0) }
            stage = manager.hasAnyVault ? .locked : .welcome
            lockedUntil = manager.lockoutStatus().lockedUntil
            hasTouchIDKey = TouchID.hasKey
        } catch {
            stage = .broken(error.localizedDescription)
        }
    }

    // MARK: Pattern

    func drew(_ pattern: BoltPattern) {
        guard !isBusy, pad == .idle else { return }
        message = ""
        guard pattern.isComplete else {
            reject("Draw at least \(BoltPattern.minimumBolts) bolts")
            return
        }
        switch stage {
        case .newPattern:
            stage = .confirmPattern(pattern)
        case .confirmPattern(let first) where first == pattern:
            makeFirstVault(pattern)
        case .confirmPattern:
            stage = .newPattern
            reject("Those didn't match. Draw a new pattern.")
        case .restore:
            finishRestore(.pattern(pattern))
        case .restoreFromCloud:
            openFromCloud(.pattern(pattern))
        case .locked:
            unlock(.pattern(pattern))
        default:
            break
        }
    }

    func startOver() {
        message = ""
        restoring?.cancel()
        restoring = nil
        stage = .welcome
    }

    func startNewPattern() {
        message = ""
        stage = .newPattern
    }

    /// Red bolts and words, then a clear pad.
    private func reject(_ text: String) {
        message = text
        pad = .wrong
        Task {
            try? await Task.sleep(for: .milliseconds(700))
            pad = .idle
        }
    }

    // MARK: First run

    private func makeFirstVault(_ pattern: BoltPattern) {
        guard let manager else { return }
        run {
            try MacVault.create(manager, pattern: pattern, role: .main)
        } then: { session in
            self.newVault = session
            self.stage = .words(RecoveryPhrase.generate())
        }
    }

    func savedWords(_ phrase: String) { stage = .checkWords(phrase) }
    func showWordsAgain(_ phrase: String) { message = ""; stage = .words(phrase) }

    /// Two of the eight words typed back. Only then is the phrase set as the spare key.
    func confirmWords(_ phrase: String, answers: [Int: String]) {
        let words = RecoveryPhrase.words(in: phrase)
        let right = answers.allSatisfy { index, answer in
            answer.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == words[index]
        }
        guard right, let manager, let session = newVault else {
            message = "Those words don't match. Check what you wrote down."
            return
        }
        message = ""
        run { try manager.setPassphrase(of: session, to: phrase) } then: { self.stage = .chooseBackup }
    }

    func finishSetup(usingICloud: Bool = false) {
        guard let session = newVault else { return }
        newVault = nil
        show(session)
        if usingICloud { library?.turnOnICloud() }
    }

    // MARK: Unlock

    func unlock(_ secret: UnlockSecret) {
        guard let manager else { return }
        let erased = ErasedLog()
        let vaults = cloud.vaults
        manager.onVaultErased = { erased.add($0.vaultId); vaults?.erased($0) }
        let inbox = inbox
        let looksInCloud = cloud.canLookUp
        isBusy = true
        message = ""
        Task {
            defer { isBusy = false }
            do {
                let session = try await Task.detached(priority: .userInitiated) {
                    let session: VaultSession
                    do { session = try manager.unlock(secret) } catch VaultError.wrongPattern where looksInCloud {
                        // A vault, or a new pattern, from another Mac. It counts as one wrong try either way.
                        guard let vaults, await Self.bring(secret, vaults, manager) else { throw VaultError.wrongPattern }
                        session = try manager.unlock(secret)
                    }
                    if !erased.isEmpty {
                        inbox.wipe()
                        try? MacVault.renewIdentity(manager)
                    }
                    return session
                }.value
                lockedUntil = nil
                if !erased.isEmpty {
                    try? TouchID.remove()
                    // Copies on the backup drive stay as they are, as the setup screen says.
                    backup.forget()
                    cloud.stop(erased.all)
                }
                pad = .right
                try? await Task.sleep(for: .milliseconds(250))
                pad = .idle
                show(session)
            } catch VaultError.lockedOut(let until) {
                lockedUntil = until
                reject("Too many tries")
            } catch VaultError.wrongPattern {
                reject(secret.isPhrase ? "Those words don't open anything here" : "That pattern didn't open anything")
            } catch {
                reject(error.localizedDescription)
            }
        }
    }

    /// Gives up after a few seconds: the pad shouldn't wait for a slow connection.
    nonisolated private static func bring(_ secret: UnlockSecret, _ vaults: CloudVaults, _ manager: VaultManager) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask { (try? await vaults.bring(secret, to: manager)) ?? false }
            group.addTask { try? await Task.sleep(for: .seconds(12)); return false }
            defer { group.cancelAll() }
            return await group.next() ?? false
        }
    }

    // MARK: Open from iCloud, on a Mac with no vaults yet

    func startFromCloud() {
        guard let vaults = cloud.vaults, !isBusy else { return }
        isBusy = true
        message = ""
        Task {
            defer { isBusy = false }
            do {
                if try await vaults.hasAny() { stage = .restoreFromCloud } else { message = "There's no NoxiumVault vault in this iCloud account yet." }
            } catch { message = CloudModel.problem(for: error).text }
        }
    }

    func openFromCloud(_ secret: UnlockSecret) {
        guard let vaults = cloud.vaults, let manager, !isBusy else { return }
        if let until = manager.lockoutStatus().lockedUntil, until > Date() {
            reject("Too many tries. Try again in \(Format.length(until.timeIntervalSinceNow)).")
            return
        }
        isBusy = true
        message = ""
        Task {
            defer { isBusy = false }
            do {
                let session = try await Task.detached(priority: .userInitiated) { () -> VaultSession? in
                    guard try await vaults.bring(secret, to: manager) else {
                        try manager.recordFailedAttempt()
                        return nil
                    }
                    return try manager.unlock(secret)
                }.value
                if let session { show(session) } else { reject(secret.isPhrase ? "Those words don't open anything in iCloud" : "That pattern doesn't open anything in iCloud") }
            } catch { reject(CloudModel.problem(for: error).text) }
        }
    }

    func unlockWithTouchID() {
        guard let manager, !isBusy, stage == .locked else { return }
        isBusy = true
        message = ""
        Task {
            defer { isBusy = false }
            do {
                let saved = try await TouchID.load()
                show(try manager.unlock(vaultId: saved.vaultId, key: saved.key))
            } catch {
                hasTouchIDKey = TouchID.hasKey
                message = hasTouchIDKey ? "Touch ID didn't open the vault. Draw your pattern." : "Your fingerprints changed, so Touch ID is off. Draw your pattern."
            }
        }
    }

    func setTouchID(_ on: Bool) throws {
        if on, let session = library?.session, session.meta.role == .main {
            try TouchID.save(session.vaultKeyForKeychain, vaultId: session.vaultId)
        } else {
            try TouchID.remove()
        }
        hasTouchIDKey = TouchID.hasKey
    }

    private func show(_ session: VaultSession) {
        message = ""
        noteActivity()
        let library = LibraryModel(session: session, app: self)
        self.library = library
        stage = .open
        library.start()
    }

    // MARK: Lock

    func noteActivity() { lastActivity = Date() }

    func lockIfIdle(now: Date = Date()) {
        if library?.isPlaying == true || library?.importing != nil { noteActivity() }
        if stage == .open, now.timeIntervalSince(lastActivity) >= Self.idleLimit { lock() }
    }

    func lock() {
        if let library {
            self.library = nil
            library.close()
        }
        newVault?.close()
        newVault = nil
        switch stage {
        case .open, .words, .checkWords, .chooseBackup:
            message = ""
            stage = manager?.hasAnyVault == true ? .locked : .welcome
            hasTouchIDKey = TouchID.hasKey
        default:
            break
        }
    }

    /// After a vault was erased from Settings.
    func vaultErased(_ id: String, wasMain: Bool) {
        if wasMain {
            inbox.wipe()
            try? TouchID.remove()
        }
        lock()
        backup.changed()
        cloud.stop([id])
    }

    // MARK: Open a backup

    func chooseBackupToOpen() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = "Choose the folder that holds your NoxiumVault Backup"
        panel.prompt = "Open"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        openBackup(at: url)
    }

    func openBackup(at url: URL) {
        let staging = stagingURL
        run { try BackupRestore(from: url, staging: staging) } then: { restore in
            self.restoring = restore
            self.stage = .restore
        }
    }

    func finishRestore(_ secret: UnlockSecret) {
        guard let restoring else { return }
        isBusy = true
        message = ""
        Task {
            defer { isBusy = false; progress = nil }
            do {
                guard try await Task.detached(operation: { try restoring.opens(secret) }).value else {
                    reject(secret.isPhrase ? "Those words don't open this backup" : "That pattern doesn't open this backup")
                    return
                }
                progress = 0
                try manager?.database.writer.close()
                manager = nil
                let target = libraryURL
                let report: @Sendable (Double) -> Void = { value in Task { @MainActor in if self.progress != nil { self.progress = value } } }
                let missing = try await Task.detached { try restoring.install(at: target, progress: report) }.value
                self.restoring = nil
                openLibrary()
                isBusy = false
                unlock(secret)
                if missing > 0 { backup.note = "\(missing) files were missing from the backup." }
            } catch {
                restoring.cancel()
                self.restoring = nil
                openLibrary()
                message = Self.text(for: error)
            }
        }
    }

    // MARK: Helpers

    private func run<T>(_ work: @escaping @Sendable () throws -> T, then: @escaping @MainActor (T) -> Void) {
        isBusy = true
        message = ""
        Task {
            defer { isBusy = false }
            do { then(try await Task.detached(priority: .userInitiated, operation: work).value) } catch { message = Self.text(for: error) }
        }
    }

    static func text(for error: Error) -> String {
        switch error {
        case VaultError.patternInUse: return "Choose a different pattern."
        case VaultError.patternTooShort: return "Draw at least \(BoltPattern.minimumBolts) bolts."
        case VaultError.frameLimitReached(let limit): return "The free version holds \(limit) photos and files. A licence removes the limit: see Settings."
        case VaultError.videoLimitReached(let limit): return "The free version holds \(limit) videos. A licence removes the limit: see Settings."
        case VaultError.fileMissing: return "This file isn't on this Mac. If iCloud is on, it may still be downloading."
        case OriginalError.notARegularFile: return "Only ordinary files can be added, not links."
        case OriginalError.doesNotMatch: return "The encrypted copy didn't match, so it was removed. Your original is untouched."
        case OriginalError.changedSinceCheck: return "The file changed after it was checked, so it was left alone."
        case BackupError.notABackup: return "There is no NoxiumVault Backup in that folder."
        case BackupError.madeByNewerVersion: return "That backup was made by a newer version of NoxiumVault."
        case BackupError.libraryNotEmpty: return "This Mac already has a vault, so the backup wasn't opened."
        case BackupError.incomplete: return "A file couldn't be copied in full."
        case is VaultCryptoError: return "This file is damaged and can't be opened."
        default: return error.localizedDescription
        }
    }
}

/// Which vaults an emergency pattern erased, reported from a background thread.
private final class ErasedLog: @unchecked Sendable {
    private let lock = NSLock()
    private var ids: [String] = []
    func add(_ id: String) { lock.lock(); ids.append(id); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return ids }
    var isEmpty: Bool { all.isEmpty }
}

extension UnlockSecret {
    var isPhrase: Bool { if case .passphrase = self { return true } else { return false } }
}
