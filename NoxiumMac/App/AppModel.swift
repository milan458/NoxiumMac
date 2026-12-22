import AppKit
import CryptoKit
import MacCore
import VaultCrypto
import VaultMedia
import VaultStore

/// State for the phase 0 test window.
@MainActor
final class AppModel: ObservableObject {
    enum Screen: Equatable {
        case create
        case confirm(BoltPattern)
        case locked
        case open
        case broken(String)
    }

    @Published private(set) var screen: Screen = .locked
    @Published private(set) var frames: [Frame] = []
    @Published private(set) var isBusy = false
    @Published private(set) var hasTouchIDKey = false
    @Published var message = ""
    @Published var asksAboutTrash = false
    /// Originals whose vault copy matched, waiting for the Trash question.
    @Published private(set) var verified: [VerifiedOriginal] = []

    private var manager: VaultManager?
    private var session: VaultSession?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    init() {
        start()
        observeLockEvents()
    }

    /// Phase 0 vaults are throwaway. They get their own folder, so phase 1 starts clean.
    private static func root() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("Noxium-Phase0", isDirectory: true)
    }

    private func start() {
        do {
            let manager = try MacVault.manager(in: Self.root())
            self.manager = manager
            screen = manager.hasAnyVault ? .locked : .create
            hasTouchIDKey = TouchID.hasKey
        } catch {
            screen = .broken(error.localizedDescription)
        }
    }

    // MARK: Pattern

    func drew(_ pattern: BoltPattern) {
        guard !isBusy else { return }
        guard pattern.isComplete else {
            message = "Use at least \(BoltPattern.minimumBolts) bolts."
            return
        }
        message = ""
        switch screen {
        case .create:
            screen = .confirm(pattern)
        case .confirm(let first) where first == pattern:
            open { try MacVault.create($0, pattern: pattern, name: "Main", role: .main) }
        case .confirm:
            screen = .create
            message = "Those didn't match. Draw a new pattern."
        case .locked:
            open { try $0.unlock(.pattern(pattern)) }
        case .open, .broken:
            break
        }
    }

    /// Runs `make` off the main thread: deriving a key takes about half a second by design.
    private func open(_ make: @escaping @Sendable (VaultManager) throws -> VaultSession) {
        guard let manager else { return }
        isBusy = true
        Task {
            defer { isBusy = false }
            do {
                show(try await Task.detached(priority: .userInitiated) { try make(manager) }.value)
            } catch {
                message = Self.text(for: error)
            }
        }
    }

    private func show(_ session: VaultSession) {
        self.session = session
        screen = .open
        message = ""
        reload()
    }

    private func reload() {
        do { frames = try session?.frames() ?? [] } catch { message = Self.text(for: error) }
    }

    // MARK: Touch ID

    func saveTouchIDKey() {
        guard let session else { return }
        do {
            try TouchID.save(session.vaultKeyForKeychain, vaultId: session.vaultId)
            message = "Touch ID is on."
        } catch {
            message = "Touch ID failed: \(error.localizedDescription)"
        }
        hasTouchIDKey = TouchID.hasKey
    }

    func openWithTouchID() {
        guard let manager, !isBusy else { return }
        isBusy = true
        Task {
            defer { isBusy = false }
            do {
                let saved = try await TouchID.load()
                show(try manager.unlock(vaultId: saved.vaultId, key: saved.key))
            } catch {
                message = "Touch ID failed: \(Self.text(for: error))"
                hasTouchIDKey = TouchID.hasKey
            }
        }
    }

    // MARK: Files

    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        add(panel.urls)
    }

    func add(_ urls: [URL]) {
        guard let session, !isBusy, !urls.isEmpty else { return }
        isBusy = true
        message = "Encrypting and checking…"
        Task {
            var passed: [VerifiedOriginal] = []
            var problems: [String] = []
            for url in urls {
                do {
                    passed.append(try await Self.importAndVerify(url, into: session))
                } catch {
                    problems.append("\(url.lastPathComponent): \(Self.text(for: error))")
                }
            }
            isBusy = false
            // Locked while importing: show nothing about the vault, and leave the originals alone.
            guard self.session === session else { return }
            reload()
            verified = passed
            asksAboutTrash = !passed.isEmpty
            message = (["\(passed.count) of \(urls.count) added and checked."] + problems).joined(separator: "\n")
        }
    }

    private static func importAndVerify(_ url: URL, into session: VaultSession) async throws -> VerifiedOriginal {
        try VerifiedOriginal.requireRegularFile(url)
        let frame = try await ImportService.importFile(ImportSource(url: url), into: session, rollId: nil, limits: nil) { _ in }
        return try await Task.detached(priority: .userInitiated) {
            do {
                return try VerifiedOriginal.check(url, against: frame, in: session)
            } catch {
                // Don't keep a copy that can't be shown to match. The original is untouched.
                try? session.eraseNow([frame.id])
                throw error
            }
        }.value
    }

    func moveOriginalsToTrash() {
        let originals = verified
        verified = []
        var moved = 0
        var problems: [String] = []
        for original in originals {
            do {
                try original.confirmUnchanged()
                try FileManager.default.trashItem(at: original.url, resultingItemURL: nil)
                moved += 1
            } catch {
                problems.append("\(original.url.lastPathComponent) was not moved: \(Self.text(for: error))")
            }
        }
        message = (["\(moved) of \(originals.count) moved to the Trash."] + problems).joined(separator: "\n")
    }

    /// The decrypted picture, from memory only.
    func image(for frame: Frame) -> NSImage? {
        guard frame.kind == .photo, let data = try? session?.data(for: frame) else { return nil }
        return NSImage(data: data)
    }

    // MARK: Lock

    func lock() {
        guard let session else { return }
        self.session = nil
        session.close()
        frames = []
        verified = []
        asksAboutTrash = false
        message = ""
        screen = .locked
        hasTouchIDKey = TouchID.hasKey
    }

    private func observeLockEvents() {
        let workspace = NSWorkspace.shared.notificationCenter
        let events: [(NotificationCenter, Notification.Name)] = [
            (workspace, NSWorkspace.willSleepNotification),
            (workspace, NSWorkspace.sessionDidResignActiveNotification),
            (DistributedNotificationCenter.default(), Notification.Name("com.apple.screenIsLocked")),
            (.default, NSApplication.willTerminateNotification),
        ]
        for (center, name) in events {
            let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.lock() }
            }
            observers.append((center, observer))
        }
    }

    // MARK: Messages

    private static func text(for error: Error) -> String {
        switch error {
        case VaultError.wrongPattern:
            return "That pattern didn't open anything."
        case VaultError.lockedOut(let until):
            return "Too many tries. Try again at \(until.formatted(date: .omitted, time: .standard))."
        case OriginalError.notARegularFile:
            return "Only ordinary files can be added for now, not folders or links."
        case OriginalError.doesNotMatch:
            return "The encrypted copy didn't match, so it was removed. The original is untouched."
        case OriginalError.changedSinceCheck:
            return "The file changed after it was checked, so it was left alone."
        default:
            return error.localizedDescription
        }
    }
}
