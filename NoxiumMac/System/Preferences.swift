import Foundation

/// Choices for this Mac. Nothing here says anything about what is in a vault.
@MainActor
final class Preferences: ObservableObject {
    private let defaults: UserDefaults

    @Published var lockKey: String { didSet { defaults.set(lockKey, forKey: "lockKey") } }
    @Published var hidesFromCapture: Bool { didSet { defaults.set(hidesFromCapture, forKey: "hidesFromCapture") } }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        defaults.register(defaults: ["hidesFromCapture": true])
        lockKey = defaults.string(forKey: "lockKey") ?? "L"
        hidesFromCapture = defaults.bool(forKey: "hidesFromCapture")
    }

    var hotKeys: [HotKeys.Key: String] { [.lock: lockKey, .sealCopied: "V", .quickOpen: "Space"] }

    /// True the first time each notice is needed.
    func shouldExplain(_ notice: String) -> Bool {
        let key = "explained." + notice
        defer { defaults.set(true, forKey: key) }
        return !defaults.bool(forKey: key)
    }
}
