import Foundation

/// Anki-Export als Text: eine Zeile je Karte, Anki erkennt Notiztyp, Stapel und Schlagwörter an den
/// Kopfzeilen. Formeln werden in Ankis MathJax-Schreibweise umgesetzt. Bildkarten (Bild/Abdeckung)
/// gehen in Text-Form nicht und werden übersprungen.
enum AnkiExporter {
    struct Result: Equatable {
        var text: String
        var exported: Int
        var skipped: Int
    }

    static func export(_ cards: [Flashcard], topics: [Topic], noTopicName: String) -> Result {
        let byId = Dictionary(uniqueKeysWithValues: topics.map { ($0.id, $0) })
        var lines = [
            "#separator:tab",
            "#html:true",
            "#notetype column:1",
            "#deck column:2",
            "#tags column:5",
        ]
        var exported = 0, skipped = 0
        for card in cards {
            guard card.imageID == nil else { skipped += 1; continue }
            let deck = deckName(for: card.topicId, topics: byId, noTopicName: noTopicName)
            let notetype = card.kind == .cloze ? "Cloze" : "Basic"
            let tags = ["verso"] + tagNames(for: card.topicId, topics: byId)
            lines.append([notetype, field(deck, html: false), field(card.front), field(card.back), tags.joined(separator: " ")]
                .joined(separator: "\t"))
            exported += 1
        }
        return Result(text: lines.joined(separator: "\n") + "\n", exported: exported, skipped: skipped)
    }

    /// „Verso::Thema::Unterthema“.
    static func deckName(for topicId: UUID?, topics: [UUID: Topic], noTopicName: String) -> String {
        guard let topicId, let topic = topics[topicId] else { return "Verso::" + clean(noTopicName) }
        if let parent = topic.parentId.flatMap({ topics[$0] }) {
            return "Verso::" + clean(parent.name) + "::" + clean(topic.name)
        }
        return "Verso::" + clean(topic.name)
    }

    private static func tagNames(for topicId: UUID?, topics: [UUID: Topic]) -> [String] {
        guard let topicId, let topic = topics[topicId] else { return [] }
        var names = [topic.name]
        if let parent = topic.parentId.flatMap({ topics[$0] }) { names.insert(parent.name, at: 0) }
        return names.map { $0.replacingOccurrences(of: " ", with: "_").replacingOccurrences(of: "\t", with: "_") }
    }

    private static func clean(_ name: String) -> String {
        name.replacingOccurrences(of: "::", with: ":").replacingOccurrences(of: "\t", with: " ")
    }

    /// Feld für Anki: HTML-sicher, Zeilenumbrüche als <br>, Formeln als \( \) bzw. \[ \].
    static func field(_ text: String, html: Bool = true) -> String {
        var value = text.replacingOccurrences(of: "\t", with: " ")
        guard html else { return value.replacingOccurrences(of: "\n", with: " ") }
        value = value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        value = convertMath(value)
        return value.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "<br>")
    }

    /// `$$…$$` → `\[…\]`, `$…$` → `\(…\)`; ein einzelnes Dollarzeichen (Preis) bleibt.
    static func convertMath(_ text: String) -> String {
        var result = text
        if let display = try? NSRegularExpression(pattern: #"\$\$(.+?)\$\$"#, options: [.dotMatchesLineSeparators]) {
            result = display.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result),
                                                      withTemplate: #"\\[$1\\]"#)
        }
        if let inline = try? NSRegularExpression(pattern: #"(?<!\\)\$([^$\n]+?)\$"#) {
            result = inline.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result),
                                                     withTemplate: #"\\($1\\)"#)
        }
        return result
    }
}
