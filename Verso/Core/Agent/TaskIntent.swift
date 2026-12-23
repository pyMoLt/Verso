import Foundation

/// Was der Nutzer möchte, soweit es sich ohne Modell eindeutig erkennen lässt. Absichtlich streng:
/// Im Zweifel `.none`, dann wird einfach erklärt und die passenden Knöpfe stehen unter der Antwort.
/// Eine Anfrage nur zum Einordnen gibt es nicht – sie würde jede Antwort verzögern.
nonisolated enum TaskIntent: Equatable, Sendable {
    case none
    /// Statische Grafik (Python).
    case chart
    /// Interaktive Darstellung (HTML).
    case interactive
    /// Vorhandene Ausgabe ändern („Mach die Linie rot“).
    case change
    /// Rechnen oder Daten auswerten: ein Skript liefert die Zahlen, das Modell erklärt sie.
    case compute
    case search(String)
    /// Genannte Webseiten lesen („Was steht auf https://…?“).
    case read([String])
    case quiz(topic: String, count: Int?)
    /// Langes Dokument zusammenfassen.
    case summary
    /// „Erstelle ein PDF …“: Das Modell schreibt den Inhalt, Verso setzt ihn.
    case pdf

    var needsFiles: Bool { self == .chart || self == .interactive || self == .change }

    static func detect(_ raw: String, hasOutput: Bool = false, hasDocument: Bool = false, hasData: Bool = false) -> TaskIntent {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !text.isEmpty, !QuizProgress.isAnswer(text) else { return .none }
        func matches(_ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }

        let pages = webPages(in: raw)
        if !pages.isEmpty { return .read(pages) }

        // „Erstelle mir ein PDF zu …“, „… als PDF“ – nicht „Fass das PDF zusammen“.
        if matches(#"\b(als|ein|eine|einseitige[sn]?|as|a|an)\s+(?:[\wäöüß-]+\s+)?pdf\b"#),
           matches(#"\b(mach|erstell|erzeug|generier|schreib|speicher|gib|make|create|generate|write|save|export)\w*\b"#) { return .pdf }

        // „Schreib ein Python-Programm …, führe es aus“: Das Programm soll laufen, nicht nur dastehen.
        if matches(#"\b(programm|skript|script|code|program)\b"#), !matches(#"\b(java|javascript|c\+\+|swift|rust|html|c#|php|sql)\b"#),
           matches(#"\bführe?\b.{0,30}\baus\b|\bausführen\b|\blass\b.{0,20}\blaufen\b|\b(run|execute)\s+(it|this|the)\b"#) { return .compute }

        // „Leg eine Datei notizen.md an“, „Ergänze in notizen.md …“: Ein Skript schreibt die Datei wirklich.
        if matches(#"\b[\w-]+\.(md|txt|csv|tsv|json)\b"#), matches(#"\b(leg|erstell|erzeug|speicher|schreib|ergänz|füg|änder|create|save|write|append|add)\w*\b"#) { return .compute }

        // Es geht um den Code selbst, nicht um sein Ergebnis.
        if matches(#"\b(schreib|zeig|erklär|gib|write|show|explain)\w*\b.{0,30}\b(code|skript|script|programm|funktion|function|quelltext)\b"#) { return .none }

        let make = #"(mach|erstell|erzeug|zeig|bau|gib|generier|entwirf|programmier|make|create|show|build|generate|draw|give)\w*"#
        if matches(#"\binterakti\w+|\bsimulation\w*|\bschieberegler\w*|\bsliders?\b|\banimier\w+|\banimation\w*"#), matches(#"\b\#(make)\b|^(eine?|an?)\b"#) { return .interactive }
        if matches(#"\b(frag|teste?|prüf|quiz)\w*\s+mich\b|\bmich\s+(ab)?(zu)?fragen\b|^/quiz\b|\b(quiz|test)\s+me\b"#) || matches(#"\#(make)\b.{0,20}\bquiz\b"#) {
            return .quiz(topic: quizTopic(raw), count: QuizProgress.requestedCount(raw))
        }
        if let query = searchQuery(raw) { return .search(query) }
        if hasOutput, raw.count < 220,
           matches(#"^(bitte\s+|please\s+)?(mach|änder|färb|beschrift|setz|verschieb|vergröß|verkleiner|entfern|füg|ergänz|nimm|dreh|korrigier|ersetz|verwend|benutz|change|make|add|remove|set|use|label|color|colour|fix|move)\w*\b"#) { return .change }
        let textDiagram = matches(#"\b(ablauf|fluss|sequenz|zustands|klassen|flow|sequence|state|class)[\s-]?(diagramm?|chart)|mind-?map|mermaid|schema\w*\b"#)
        if !textDiagram {
            if matches(#"\b(zeichne|plotte|plott|visualisiere|skizziere)\w*\b|^(draw|plot|sketch|graph)\b"#), !matches(#"\bzeichnet\s+sich\b"#) { return .chart }
            if matches(#"\b(diagramm|grafik|graph|plot|kurve|histogramm|chart|figure|curve|histogram)\w*\b"#), matches(#"\b\#(make)\b"#), !matches(#"^(was|wie|warum|wieso|what|how|why)\b"#) { return .chart }
        }
        if matches(#"\b(mit|in|per|using|with)\s+python\b"#) { return .compute }
        // Nennt eine Datendatei beim Namen („Lies werte.csv ein …“).
        if hasData, matches(#"\b[\w-]+\.(csv|tsv|xlsx|xls|parquet|json)\b"#) { return .compute }
        // Eine Rechenaufgabe mit Zahlen; „Wie berechnet man …“ fragt nach der Erklärung.
        if matches(#"^(bitte\s+)?(berechne|rechne|calculate|compute)\b"#), matches(#"\d"#) { return .compute }
        if hasData, matches(#"\b(mittel\w*|durchschnitt\w*|summe|median|anzahl|maxim\w+|minim\w+|standardabweichung|korrelation|regression|berechne|auswert\w*|werte\b.{0,40}\baus|rechne|average|mean|sum|count|correlation|how many|wie viele|wie hoch)\b"#) { return .compute }
        if hasDocument, matches(#"\b(zusammenfass\w*|fass\w*.{0,60}\bzusammen|summar\w+|überblick|kernaussagen)\b"#) { return .summary }
        return .none
    }

    /// „Erstelle einen Lernplan als Datei lernplan.csv“: neue Textdatei, deren Inhalt das Modell selbst schreibt.
    /// Rechnen, Python und Änderungen an Vorhandenem laufen weiter über ein Skript.
    static func newTextFile(in raw: String) -> String? {
        guard let hit = raw.range(of: #"\b[\p{L}\p{N}_-]+\.(md|txt|csv|tsv)\b"#, options: [.regularExpression, .caseInsensitive]),
              raw.range(of: #"\b(python|skript|script|programm|berechn\w*|rechne|hoch|werte|messwerte|daraus|ergänz\w*|änder\w*|füg\w*|lies|öffne|append|add|change|compute|calculate|read)\b"#,
                        options: [.regularExpression, .caseInsensitive]) == nil else { return nil }
        return String(raw[hit])
    }

    /// Nennt die Bitte überhaupt einen Inhalt? „Kannst du mir dazu eine Grafik machen?“ tut es nicht.
    static func lacksTopic(_ raw: String) -> Bool {
        let filler: Set<String> = ["kannst", "könntest", "kann", "du", "ihr", "sie", "mir", "mich", "uns", "ich", "bitte", "mal", "doch", "noch", "dazu", "davon", "darüber", "hierzu",
                                   "daraus", "damit", "das", "dies", "diese", "dieses", "es", "zu", "von", "eine", "einen", "ein", "schöne", "kleine", "passende", "einfache", "machen", "mach", "mache", "erstellen",
                                   "erstelle", "erstell", "erzeuge", "erzeugen", "zeig", "zeige", "zeigen", "zeichne", "zeichnen", "bau", "baue", "bauen", "gib", "geben", "möchte", "will", "hätte", "gern", "gerne",
                                   "grafik", "diagramm", "plot", "kurve", "bild", "graph", "abbildung", "simulation", "interaktive", "interaktiv", "animation", "als", "und", "erklären", "erkläre",
                                   "can", "could", "you", "please", "make", "create", "draw", "show", "me", "a", "an", "the", "of", "for", "about", "it", "this", "that", "chart", "figure", "interactive", "nice", "simple"]
        return raw.lowercased().split { !$0.isLetter && !$0.isNumber }.allSatisfy { filler.contains(String($0)) }
    }

    /// Höchstens drei Adressen aus der Nachricht. YouTube hat einen eigenen Weg (Transkript).
    static func webPages(in raw: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"\b(?:https?://|www\.)[^\s<>"„“”]+"#, options: .caseInsensitive) else { return [] }
        var result: [String] = []
        for match in regex.matches(in: raw, range: NSRange(raw.startIndex..., in: raw)) {
            guard let range = Range(match.range, in: raw) else { continue }
            var address = String(raw[range])
            while let last = address.last, ".,;:!?'*".contains(last) || (last == ")" && !address.contains("(")) { address.removeLast() }
            if address.lowercased().hasPrefix("www.") { address = "https://" + address }
            guard let host = URL(string: address)?.host?.lowercased(), !host.hasSuffix("youtube.com"), !host.hasSuffix("youtu.be"), !result.contains(address) else { continue }
            result.append(address)
        }
        return Array(result.prefix(3))
    }

    /// „Such im Web nach …“, „Recherchiere …“, „/search …“.
    static func searchQuery(_ raw: String) -> String? {
        let patterns = [
            #"^/(?:search|web|w)\s+(.+)$"#,
            #"^(?:bitte\s+)?(?:such|recherchier|google|schau)\w*\s+(?:(?:mir|doch|mal|bitte)\s+)*(?:(?:im|in dem|im inter)\s*(?:web|netz|internet|internet)\s*)?(?:nach|zu|zum|zur|über)?\s*(.+)$"#,
            #"^(?:please\s+)?(?:search|look up|google)\s+(?:the\s+)?(?:web|internet|online)?\s*(?:for|about)?\s*(.+)$"#,
        ]
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let range = Range(match.range(at: 1), in: text) else { continue }
            // „Such den Fehler in meiner Rechnung“ meint nicht das Netz.
            if !text.hasPrefix("/"), text.range(of: #"\b(web|netz|internet|online|recherch\w*|google\w*)\b"#, options: [.regularExpression, .caseInsensitive]) == nil { return nil }
            var query = String(text[range])
            // Auftrag nach dem Thema abschneiden („… und fasse ihn mit Belegen zusammen“).
            if let cut = query.range(of: #"(,|\s)+(und|and|dann|then)\s+(fass|erklär|zeig|nenn|gib|vergleich|schreib|summar|explain|list|give|compare)\w*.*$"#, options: [.regularExpression, .caseInsensitive]) {
                query = String(query[..<cut.lowerBound])
            }
            query = query.trimmingCharacters(in: CharacterSet(charactersIn: " .,;:?!„“\""))
            // Führender Artikel stört die Suche nur („dem Wirkmechanismus von …“).
            if let article = query.range(of: #"^(dem|den|der|die|das|des|einem|einer|einen|eine|ein|the|an|a)\s+(?=\S)"#, options: [.regularExpression, .caseInsensitive]) {
                query.removeSubrange(article)
            }
            return query.count >= 3 ? String(query.prefix(160)) : nil
        }
        return nil
    }

    private static func quizTopic(_ raw: String) -> String {
        for pattern in [#"\b(?:zu|zum|zur|über|on|about)\s+(?:dem thema\s+|der\s+|the\s+)?(.+?)(?:\s+ab)?(?:,?\s+(?:und|and|dann|then)\b.*)?[.!?]*$"#, #"^/quiz\s+(?:\d+\s+)?(.+)$"#] {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                  let match = regex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
                  let range = Range(match.range(at: 1), in: raw) else { continue }
            return String(raw[range]).trimmingCharacters(in: .whitespaces)
        }
        return ""
    }
}

/// Lauffähiger Code, der nur im Text der Antwort steht. Kleine Modelle schreiben oft genau das richtige
/// Skript, rufen aber kein Werkzeug auf – die App führt es dann selbst aus.
nonisolated struct RunnableCode: Equatable, Sendable {
    var path: String
    var code: String
    /// Antwort ohne den Codeblock; `marker` steht an seiner Stelle.
    var answer: String

    static let marker = "\u{2063}VERSO-AUSGABE\u{2063}"

    static func find(in text: String, intent: TaskIntent) -> RunnableCode? {
        guard let regex = try? NSRegularExpression(pattern: #"(?m)^[ \t]*```[ \t]*([A-Za-z0-9+#-]*)[^\n]*\n([\s\S]*?)(?:^[ \t]*```[ \t]*$|\z)"#) else { return nil }
        let ns = text as NSString
        var candidates: [(range: NSRange, path: String, code: String)] = []
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let language = ns.substring(with: match.range(at: 1)).lowercased(), code = ns.substring(with: match.range(at: 2))
            let lower = code.lowercased()
            if ["html", ""].contains(language), lower.contains("<html") || lower.contains("<!doctype html"), lower.contains("</html>") {
                candidates.append((match.range, "simulation.html", code))
            } else if ["python", "py", "python3", ""].contains(language), lower.contains("plt.") || lower.contains("savefig") || lower.contains("matplotlib"),
                      lower.contains("import") || lower.contains("plt.") {
                candidates.append((match.range, "grafik.py", code))
            } else if intent == .compute, ["python", "py", "python3"].contains(language), lower.contains("print(") || writesFile(lower) {
                candidates.append((match.range, "programm.py", code))
            }
        }
        // Bei mehreren Blöcken zählt der letzte vollständige der passenden Art.
        let preferred = intent == .interactive ? "simulation.html" : intent == .chart ? nil : nil as String?
        guard let hit = candidates.last(where: { preferred == nil || $0.path == preferred }) ?? candidates.last else { return nil }
        let answer = ns.replacingCharacters(in: hit.range, with: "\n\(marker)\n")
        return RunnableCode(path: hit.path, code: hit.code, answer: answer)
    }

    private static func writesFile(_ code: String) -> Bool {
        code.range(of: #"\.to_(csv|excel|json|parquet)\(|open\([^)]*,\s*['"][wax]|\.write_text\(|\.save\("#, options: .regularExpression) != nil
    }

    /// Inhalt des längsten Codeblocks; ohne Zaun der ganze Text, falls er wie Code aussieht.
    static func block(in raw: String) -> String? {
        let text = raw.replacingOccurrences(of: #"(?s)<think>.*?</think>"#, with: "", options: .regularExpression)
        if let regex = try? NSRegularExpression(pattern: #"(?m)^[ \t]*```[^\n]*\n([\s\S]*?)(?:^[ \t]*```[ \t]*$|\z)"#) {
            let ns = text as NSString
            let blocks = regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) }
            if let longest = blocks.max(by: { $0.count < $1.count }), longest.count > 5 { return longest }
        }
        let bare = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return bare.hasPrefix("import ") || bare.hasPrefix("from ") || bare.hasPrefix("<!DOCTYPE") || bare.contains("print(") ? bare : nil
    }

    /// Setzt die Ausgaben an die Stelle des Codes.
    func answer(showing numbers: [Int]) -> String {
        answer.replacingOccurrences(of: Self.marker, with: numbers.map { "[B\($0)]" }.joined(separator: "\n\n"))
            .replacingOccurrences(of: "\n\n\n+", with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
