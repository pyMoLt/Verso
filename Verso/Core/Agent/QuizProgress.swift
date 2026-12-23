import Foundation

/// Stand einer Abfrage im Chat. Die App zählt, nicht das Modell: Kleine Modelle verlieren sonst nach
/// zwei Fragen den Überblick, hören zu früh auf oder fragen immer weiter.
nonisolated struct QuizProgress: Equatable, Sendable {
    /// Vom Nutzer gewünschte Anzahl; nil = offen.
    var target: Int?
    var answered = 0
    var right = 0
    /// Antworten ohne hinterlegte Lösung (Freitext) bewertet das Modell.
    var unjudged = 0

    var isComplete: Bool { target.map { answered >= $0 } ?? false }

    /// Zählt die Karten seit der Nachricht, mit der die Abfrage begann.
    init(messages: [ChatMessage]) {
        let isAnswer: (ChatMessage) -> Bool = { $0.role == "user" && Self.isAnswer($0.content) }
        let start = messages.lastIndex { $0.role == "user" && !isAnswer($0) } ?? messages.startIndex
        target = messages.indices.contains(start)
            ? messages[start].displayText.flatMap(Self.requestedCount) ?? Self.requestedCount(messages[start].content) : nil
        for card in messages[start...].compactMap(\.quizCard) where card.isAnswered && card.isQuestionToUser != true {
            answered += 1
            if let correct = card.correctIndex, let selected = card.selectedIndex {
                if correct == selected { right += 1 }
            } else {
                unjudged += 1
            }
        }
    }

    init(target: Int?, answered: Int, right: Int, unjudged: Int = 0) {
        self.target = target; self.answered = answered; self.right = right; self.unjudged = unjudged
    }

    /// Anfang einer Quiz-Antwort in beiden Sprachen: Ein Chat kann nach einem Sprachwechsel beide enthalten.
    static func isAnswer(_ text: String) -> Bool {
        let text = text.lowercased()
        return text.hasPrefix("meine antwort auf „") || text.hasPrefix("my answer to “")
    }

    /// „3 Fragen“, „fünf Multiple-Choice-Fragen“, „ask me 4 questions“, „/quiz Glykolyse 5“.
    static func requestedCount(_ text: String) -> Int? {
        let words = ["eine": 1, "ein": 1, "one": 1, "zwei": 2, "two": 2, "drei": 3, "three": 3, "vier": 4, "four": 4, "fünf": 5, "five": 5,
                     "sechs": 6, "six": 6, "sieben": 7, "seven": 7, "acht": 8, "eight": 8, "neun": 9, "nine": 9, "zehn": 10, "ten": 10]
        let lower = text.lowercased()
        let number = #"(\d{1,2}|\#(words.keys.sorted { $0.count > $1.count }.joined(separator: "|")))"#
        for pattern in [number + #"\s+(?:[\wäöüß-]+\s+){0,3}?[\wäöüß-]*(?:fragen?|questions?|quizkarten?|abfragekarten?|aufgaben)\b"#, #"^/quiz\s+(\d{1,2})\b"#, #"^/quiz\b.*\s(\d{1,2})\s*$"#] {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)),
                  let range = Range(match.range(at: 1), in: lower) else { continue }
            let found = String(lower[range])
            if let value = Int(found) ?? words[found], (1...30).contains(value) { return value }
        }
        return nil
    }

    /// Zusatz zur Antwort des Nutzers, nur für das Modell.
    func note(tool: Bool) -> String {
        let judged = unjudged == 0 ? "\(right) richtig" : "\(right) sicher richtig, \(unjudged) Freitext"
        guard let target else { return "[Stand der App: \(answered) Fragen beantwortet, \(judged).]" }
        if isComplete {
            return "[Stand der App: alle \(target) Fragen beantwortet, \(judged). Gib kurzes Feedback zu dieser Antwort und werte die Abfrage aus. Stelle keine weitere Frage.]"
        }
        return "[Stand der App: \(answered) von \(target) Fragen beantwortet, \(judged). Gib kurzes Feedback"
            + (tool ? " und rufe in derselben Antwort quiz_card für Frage \(answered + 1) von \(target) auf.]" : ", dann stelle Frage \(answered + 1) von \(target).]")
    }
}
