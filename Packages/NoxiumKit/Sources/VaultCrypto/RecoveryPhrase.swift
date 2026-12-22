import Foundation

/// The recovery phrase: a passphrase made of words, saved during setup as the spare key to the
/// main vault. Generated phrases are 8 words from the BIP-39 English list (2048 words, 88 bits);
/// people can also type their own phrase of 6 to 9 words.
public enum RecoveryPhrase {
    public static let generatedWordCount = 8
    public static let customWordRange = 6...9
    public static let minimumCharacters = 20

    /// The BIP-39 English wordlist (MIT licence, see Resources/LICENSE-bip39.txt).
    public static let wordlist: [String] = {
        guard let url = Bundle.module.url(forResource: "bip39-english", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(whereSeparator: \.isNewline).map(String.init)
    }()

    /// A new random phrase, words joined by single spaces.
    public static func generate() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<generatedWordCount).map { _ in wordlist.randomElement(using: &generator) ?? "" }.joined(separator: " ")
    }

    public static func words(in text: String) -> [String] {
        text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    /// Why a typed phrase can't be used, or nil when it can.
    public static func problem(with text: String) -> String? {
        let count = words(in: text).count
        if count < customWordRange.lowerBound { return AppText.string("Use at least \(customWordRange.lowerBound) words.") }
        if count > customWordRange.upperBound { return AppText.string("Use at most \(customWordRange.upperBound) words.") }
        if canonical(text).count < minimumCharacters { return AppText.string("Use longer words: at least \(minimumCharacters) characters in all.") }
        return nil
    }

    /// Phrases (6 or more words) are compared without regard to case or spacing, so a phrase read
    /// back from paper still opens the vault. Shorter passphrases are taken exactly as typed.
    public static func canonical(_ text: String) -> String {
        let normalized = text.precomposedStringWithCanonicalMapping
        let parts = words(in: normalized)
        guard parts.count >= customWordRange.lowerBound else { return normalized }
        return parts.map { $0.lowercased() }.joined(separator: " ")
    }

    /// The string fed to Argon2id for a passphrase. The prefix keeps passphrases and patterns apart.
    public static func kdfInput(_ passphrase: String) -> String {
        "p1:" + canonical(passphrase)
    }
}
