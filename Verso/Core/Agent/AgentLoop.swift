import Foundation

/// Entscheidungen der Werkzeugschleife, ohne Oberfläche und Netzwerk: Was läuft, was wird abgelehnt,
/// wann ist Schluss? Das ViewModel streamt und zeigt an, die Regeln stehen nur hier.
nonisolated struct AgentLoop: Equatable, Sendable {
    /// Bereits ausgeführte Werkzeug-Runden der laufenden Frage.
    var round = 0
    /// Der Nutzer will die Antwort sofort („Jetzt antworten“).
    var answerNow = false
    /// Fehlgeschlagene Aufrufe dieser Frage (vereinheitlicht, siehe `signature`).
    private(set) var failedSignatures: Set<String> = []
    /// Wie oft derselbe Fehler schon kam.
    private(set) var errorCounts: [String: Int] = [:]

    static var maxCallsPerRound: Int { Tuning.current.callsPerRound }
    static let absoluteMaxRounds = 60

    // Texte für das Modell. Der Abschluss-Hinweis steht im letzten Werkzeug-Ergebnis statt im
    // System-Prompt: Der Anfang der Anfrage bleibt damit gleich, und der Server behält seinen Cache.
    static let finalRoundNotice = "[Hinweis der App: Das war die letzte erlaubte Tool-Runde. Rufe keine weiteren Tools auf. Beantworte die Frage jetzt mit den bisherigen Ergebnissen. Reichen sie nicht aus, sag ehrlich, welche Informationen fehlen oder unsicher sind.]"
    static let limitMessage = "Nicht ausgeführt: Das Tool-Limit ist erreicht. Antworte jetzt ohne weitere Tools mit den bisherigen Ergebnissen und sag ehrlich, was fehlt oder unsicher ist."
    static let answerNowMessage = "Nicht ausgeführt: Der Nutzer möchte die Antwort jetzt. Antworte ohne weitere Tools mit dem, was du hast."
    static let truncatedMessage = "Nicht ausgeführt: Dein Aufruf kam unvollständig an, weil deine Antwort zu lang wurde. Teile die Aufgabe auf – lege die Datei kürzer an und ergänze sie danach mit edit_file."
    static let repeatedMessage = "Dieser identische Tool-Aufruf wurde nach einem vorherigen Fehler in diesem Turn nicht erneut ausgeführt. Ändere die Argumente oder den Code, oder fahre ohne diesen Aufruf fort."
    static let sameErrorNotice = "[Hinweis der App: Derselbe Fehler wie zuvor. Eine kleine Korrektur reicht hier nicht – wähle einen anderen Weg.]"

    static let oneCardMessage = "Nicht gezeigt: Immer nur eine Karte auf einmal. Die nächste folgt nach der Antwort des Nutzers."
    static let quizDoneMessage = "Nicht gezeigt: Alle gewünschten Fragen sind beantwortet. Werte die Abfrage jetzt aus."

    /// Werkzeuge, nach denen die App auf den Nutzer wartet.
    static let waitingTools: Set<String> = ["quiz_card", "ask_user"]

    enum Verdict: Equatable, Sendable {
        case run
        case refuse(String, ToolLimitNote?)
    }

    enum Next: Equatable, Sendable {
        /// Werkzeuge ausführen (mindestens eins), danach geht es weiter.
        case runTools([Verdict])
        /// Nichts ausführen, dem Modell aber noch genau eine Antwort-Runde geben.
        case askForAnswer([Verdict])
        /// Schluss: Das Modell ruft trotz Hinweis weiter Werkzeuge auf oder wiederholt nur Fehler.
        case stop([Verdict], Reason)
    }
    enum Reason: Equatable, Sendable { case limit, onlyRepeats }

    static func limit(_ configured: Int) -> Int { min(max(configured, 1), absoluteMaxRounds) }

    /// Nächster Schritt nach einer Modellantwort mit Werkzeugaufrufen.
    mutating func plan(_ calls: [ToolCallInfo], maxRounds: Int, truncated: Bool = false, quizIsComplete: Bool = false) -> Next {
        let limit = Self.limit(maxRounds)
        if answerNow || round >= limit {
            let verdicts = calls.map { _ in Verdict.refuse(answerNow ? Self.answerNowMessage : Self.limitMessage, .notExecuted) }
            // Eine letzte Antwort-Runde; `limit + 1` heißt: Die gab es schon.
            guard round <= limit else { return .stop(verdicts, .limit) }
            round = limit + 1
            return .askForAnswer(verdicts)
        }
        var verdicts = calls.enumerated().map { index, call -> Verdict in
            if index >= Self.maxCallsPerRound {
                return .refuse("Nicht ausgeführt: In einer Tool-Runde sind höchstens \(Self.maxCallsPerRound) parallele Aufrufe erlaubt.", nil)
            }
            if quizIsComplete, call.name == "quiz_card" { return .refuse(Self.quizDoneMessage, nil) }
            if Self.waitingTools.contains(call.name), calls[..<index].contains(where: { Self.waitingTools.contains($0.name) }) {
                return .refuse(Self.oneCardMessage, nil)
            }
            return failedSignatures.contains(Self.signature(call)) ? .refuse(Self.repeatedMessage, nil) : .run
        }
        // Abgeschnittene Antwort: Der letzte Aufruf ist unvollständig. Halben Code nie ausführen.
        if truncated, let last = verdicts.indices.last { verdicts[last] = .refuse(Self.truncatedMessage, nil) }
        if !verdicts.contains(.run) {
            guard truncated || quizIsComplete else { return .stop(verdicts, .onlyRepeats) }
            round += 1
            return .askForAnswer(verdicts)
        }
        round += 1
        return .runTools(verdicts)
    }

    /// Ergebnis einer Runde verbuchen. Liefert je Aufruf einen Zusatz für das Modell (oder nil).
    mutating func record(_ results: [(call: ToolCallInfo, failed: Bool)], maxRounds: Int) -> (notes: [String?], isFinal: Bool) {
        var repeated = false
        let notes = results.map { result -> String? in
            guard result.failed else { return nil }
            failedSignatures.insert(Self.signature(result.call))
            let key = result.call.name + "|" + Self.errorKey(result.call.result ?? "")
            errorCounts[key, default: 0] += 1
            if errorCounts[key]! >= 3 { repeated = true }
            return errorCounts[key] == 2 ? Self.sameErrorNotice : nil
        }
        // Eine geschriebene oder geänderte Datei macht aus „starte skript.py“ einen neuen Versuch, auch wenn
        // der Aufruf gleich aussieht. Gegen Endlosschleifen zählt weiter derselbe Fehler (oben).
        let changedFiles = results.contains { result in
            !result.failed && (["write_file", "edit_file"].contains(result.call.name) || (result.call.name == "run_file" && result.call.arguments.contains("\"content\"")))
        }
        if changedFiles { failedSignatures = failedSignatures.filter { !ToolRegistry.usesWorkspace(String($0.prefix { $0 != "\u{1F}" })) } }
        // Dreimal derselbe Fehler: Das Modell dreht sich im Kreis – mit dem Vorhandenen antworten.
        let isFinal = answerNow || repeated || round >= Self.limit(maxRounds)
        if repeated || answerNow { round = max(round, Self.limit(maxRounds)) }
        return (notes, isFinal)
    }

    /// Gleicher Aufruf trotz anderer Leerzeichen oder Reihenfolge der Felder.
    static func signature(_ call: ToolCallInfo) -> String {
        guard let data = call.arguments.data(using: .utf8), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sorted = try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]) else {
            return call.name + "\u{1F}" + call.arguments.filter { !$0.isWhitespace }
        }
        return call.name + "\u{1F}" + String(decoding: sorted, as: UTF8.self).replacingOccurrences(of: #"(\\n|\\t|\s)+"#, with: " ", options: .regularExpression)
    }

    /// Kern einer Fehlermeldung: bei Python die letzte Traceback-Zeile, sonst der Anfang. Zahlen fallen
    /// weg, damit dieselbe Ursache in einer anderen Zeile als gleich gilt.
    static func errorKey(_ text: String) -> String {
        let lines = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let line = lines.last { $0.range(of: #"^[A-Za-z_.]*(Error|Exception|Warning)\b"#, options: .regularExpression) != nil }
            ?? lines.first { !$0.isEmpty && !$0.hasPrefix("<") && !$0.hasPrefix("---") } ?? ""
        return String(line.replacingOccurrences(of: #"\d+"#, with: "#", options: .regularExpression).prefix(120))
    }
}
