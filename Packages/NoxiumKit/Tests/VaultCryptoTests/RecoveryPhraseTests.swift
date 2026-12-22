import Testing
@testable import VaultCrypto

@Suite("Recovery phrase")
struct RecoveryPhraseTests {
    @Test func wordlistIsBIP39English() {
        #expect(RecoveryPhrase.wordlist.count == 2048)
        #expect(RecoveryPhrase.wordlist.first == "abandon")
        #expect(RecoveryPhrase.wordlist.last == "zoo")
        #expect(Set(RecoveryPhrase.wordlist).count == 2048)
    }

    @Test func generatedPhrasesAreEightListWordsAndDiffer() {
        let list = Set(RecoveryPhrase.wordlist)
        let phrase = RecoveryPhrase.generate()
        let words = RecoveryPhrase.words(in: phrase)
        #expect(words.count == RecoveryPhrase.generatedWordCount)
        #expect(words.allSatisfy(list.contains))
        #expect(RecoveryPhrase.problem(with: phrase) == nil)
        #expect(RecoveryPhrase.generate() != phrase)
    }

    @Test func customPhraseNeedsSixToNineWords() {
        #expect(RecoveryPhrase.problem(with: "one two three four five") != nil)
        #expect(RecoveryPhrase.problem(with: "one two three four five six") == nil)
        #expect(RecoveryPhrase.problem(with: "a b c d e f g h i j") != nil)
        #expect(RecoveryPhrase.problem(with: "a b c d e f") != nil)
    }

    @Test func phrasesIgnoreCaseAndSpacingButShortPassphrasesDoNot() {
        #expect(RecoveryPhrase.kdfInput(" One two  THREE four\tfive six ") == RecoveryPhrase.kdfInput("one two three four five six"))
        #expect(RecoveryPhrase.kdfInput("Correct Horse") != RecoveryPhrase.kdfInput("correct horse"))
        #expect(RecoveryPhrase.kdfInput("correct horse battery") == "p1:correct horse battery")
    }
}
