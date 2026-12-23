import AppKit

/// Rechtschreibprüfung von macOS, um Lesefehler der Texterkennung zu finden.
enum SpellCheck {
    private static var known: [String: Bool] = [:]

    static func isWord(_ word: String, language: String) -> Bool {
        if let hit = known[word] { return hit }
        let range = NSSpellChecker.shared.checkSpelling(of: word, startingAt: 0, language: language, wrap: false, inSpellDocumentWithTag: 0, wordCount: nil)
        if known.count > 4_000 { known = [:] }
        known[word] = range.length == 0
        return range.length == 0
    }
}
