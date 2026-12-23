import Foundation
import NaturalLanguage

/// Sprache der Antwort. Anweisungen und Werkzeug-Ergebnisse sind deutsch; ohne Hinweis antworten Modelle
/// deshalb auch auf Fragen in anderen Sprachen oft deutsch.
nonisolated enum AnswerLanguage {
    /// Zusatz zu Frage und Werkzeug-Ergebnis. Hängt nur vom Text der Frage ab, damit der Prompt-Anfang
    /// gleich bleibt. Leer, wenn Frage und Oberfläche deutsch sind.
    static func hint(for question: String) -> String {
        let code = detect(question) ?? Loc.current.rawValue
        if code == "de" { return Loc.current == .german ? "" : "\n[Wenn nicht anders verlangt: alles auf Deutsch.]" }
        let name = Locale(identifier: "en").localizedString(forLanguageCode: code) ?? "English"
        return "\n[Unless asked otherwise, write everything in \(name): answer, headings, figure labels, quiz cards and files.]"
    }

    /// nil, wenn der Text für eine sichere Erkennung zu kurz oder nicht eindeutig ist.
    static func detect(_ text: String) -> String? {
        let text = String(text.prefix(600))
        guard !text.hasPrefix("/"), text.filter(\.isLetter).count >= 12 else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let best = recognizer.languageHypotheses(withMaximum: 1).first, best.value > 0.6 else { return nil }
        return best.key.rawValue
    }
}
