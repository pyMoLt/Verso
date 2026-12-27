import Foundation
import os
import NaturalLanguage

// MARK: - Text fürs Vorlesen vorbereiten

/// Ein vorzulesender Satz.
nonisolated struct ReadAloudSegment: Equatable, Sendable {
    var index: Int
    /// Was die Engine spricht (Formeln umgeschrieben, Code angesagt).
    var spoken: String
    /// Sichtbarer Text des Satzes zum Wiederfinden in der Nachricht (ohne Markdown).
    var display: String
    var language: SpeechLanguage
    /// Wörter des gesprochenen Satzes (für Wortzeiten).
    var words: [String] { spoken.split(whereSeparator: { $0.isWhitespace }).map(String.init) }

    /// Sichtbares Wort je gesprochenem Wort. Gesprochene Formeln haben keins: Dann bleibt die
    /// Markierung auf dem Wort davor, statt den Rest des Satzes zu verschieben.
    var displayWords: [Int] {
        func pieces(_ text: String) -> [String] {
            text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        }
        let visible = pieces(display)
        var next = 0
        return words.map { word in
            let parts = pieces(word)
            if let first = parts.first, let hit = visible[next...].prefix(4).firstIndex(of: first) {
                next = min(hit + parts.count, visible.count)
                return hit
            }
            return max(0, next - 1)
        }
    }

    func displayWord(forSpoken index: Int) -> Int {
        let map = displayWords
        return map.isEmpty ? 0 : map[min(max(0, index), map.count - 1)]
    }

    func spokenWord(forDisplay index: Int) -> Int {
        displayWords.lastIndex(where: { $0 <= index }).map { last in
            displayWords.firstIndex(of: displayWords[last]) ?? last
        } ?? 0
    }
}

nonisolated enum ReadAloudPreparer {
    /// Zerlegt eine Antwort in Sätze mit Sprache je Absatz.
    static func segments(from markdown: String, fixedLanguage: SpeechLanguage?, fallback: SpeechLanguage,
                         formulaMode: ReadAloudFormulaMode) -> [ReadAloudSegment] {
        var result: [ReadAloudSegment] = []
        var previous: SpeechLanguage?
        for block in blocks(from: markdown) {
            let language: SpeechLanguage
            switch block {
            case .text(let text):
                let plain = plainText(text, formulas: .keep)
                language = fixedLanguage ?? SpeechLanguageDetector.detect(plain, previous: previous, fallback: fallback)
                previous = language
                for sentence in SentenceSplitter.split(plain) {
                    let spoken = FormulaSpeaker.speak(sentence, mode: formulaMode, language: language)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard spoken.contains(where: { $0.isLetter || $0.isNumber }) else { continue }
                    result.append(ReadAloudSegment(index: result.count, spoken: spoken,
                                                   display: FormulaSpeaker.stripFormulas(sentence), language: language))
                }
            case .code:
                language = fixedLanguage ?? previous ?? fallback
                result.append(ReadAloudSegment(index: result.count, spoken: announcement(.code, language),
                                               display: "", language: language))
            case .table:
                language = fixedLanguage ?? previous ?? fallback
                result.append(ReadAloudSegment(index: result.count, spoken: announcement(.table, language),
                                               display: "", language: language))
            }
        }
        return result
    }

    /// Text ohne eine noch offene Formel oder einen offenen Codeblock am Ende (Antwort, die noch geschrieben wird).
    static func closedPart(_ markdown: String) -> String {
        ["```", "$$"].reduce(markdown) { text, fence in
            let parts = text.components(separatedBy: fence)
            return parts.count.isMultiple(of: 2) ? parts.dropLast().joined(separator: fence) : text
        }
    }

    enum Block: Equatable {
        case text(String)
        case code
        case table
    }

    /// Absätze, Codeblöcke und Tabellen.
    static func blocks(from markdown: String) -> [Block] {
        var blocks: [Block] = []
        var paragraph: [String] = []
        var inCode = false
        var inTable = false
        var inMathBlock = false
        func flush() {
            let text = paragraph.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { blocks.append(.text(text)) }
            paragraph = []
        }
        for raw in markdown.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") || line.hasPrefix("~~~") {
                if inCode {
                    inCode = false
                } else {
                    flush()
                    inCode = true
                    blocks.append(.code)
                }
                continue
            }
            if inCode { continue }
            if line == "$$" || line == "\\[" || line == "\\]" {
                // Abgesetzte Formel: Zeilen sammeln, als eigener Absatz.
                if inMathBlock {
                    paragraph.append("$$")
                    inMathBlock = false
                    flush()
                } else {
                    flush()
                    paragraph.append("$$")
                    inMathBlock = true
                }
                continue
            }
            if inMathBlock { paragraph.append(line); continue }
            let isTableLine = line.hasPrefix("|") && line.dropFirst().contains("|")
            if isTableLine {
                if !inTable {
                    flush()
                    inTable = true
                    blocks.append(.table)
                }
                continue
            }
            inTable = false
            if line.isEmpty {
                flush()
                continue
            }
            // Überschriften und Listenpunkte sind eigene Sätze.
            if line.hasPrefix("#") || line.range(of: #"^([-*+•]|\d{1,3}[.)])\s+"#, options: .regularExpression) != nil {
                flush()
                paragraph.append(line)
                flush()
                continue
            }
            paragraph.append(line)
        }
        flush()
        return blocks
    }

    enum FormulaHandling { case keep, remove }

    /// Markdown → lesbarer Text. Formeln bleiben (für den FormulaSpeaker) oder fallen weg.
    static func plainText(_ markdown: String, formulas: FormulaHandling) -> String {
        var text = markdown
        let rules: [(String, String)] = [
            (#"!\[[^\]]*\]\([^)]*\)"#, ""),                 // Bilder
            (#"\[([^\]]+)\]\((?:[^)]*)\)"#, "$1"),          // Links → Text
            (#"\[(?:W|B|Q)\d+(?:,\s*(?:W|B|Q)?\d+)*\]"#, ""), // Belege [W1], [B2]
            (#"(?m)^\s{0,3}#{1,6}\s*"#, ""),                // Überschriften
            (#"(?m)^\s*(?:[-*+•]|\d{1,3}[.)])\s+"#, ""),    // Listenzeichen
            (#"(?m)^\s*>\s?"#, ""),                         // Zitate
            (#"\*\*(.+?)\*\*"#, "$1"),
            (#"__(.+?)__"#, "$1"),
            (#"(?<![\w*])\*(?!\s)(.+?)(?<!\s)\*(?![\w*])"#, "$1"),
            (#"(?<![\w_])_(?!\s)(.+?)(?<!\s)_(?![\w_])"#, "$1"),
            (#"~~(.+?)~~"#, "$1"),
            (#"`([^`]+)`"#, "$1"),
            (#"<[^>]+>"#, ""),                              // HTML-Reste
        ]
        for (pattern, template) in rules {
            text = text.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        if formulas == .remove { text = FormulaSpeaker.stripFormulas(text) }
        return text.replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    enum Announcement { case code, table }

    static func announcement(_ kind: Announcement, _ language: SpeechLanguage) -> String {
        switch (kind, language) {
        case (.code, .de): "Codeblock übersprungen."
        case (.table, .de): "Hier steht eine Tabelle."
        case (.code, .en): "Code block skipped."
        case (.table, .en): "There is a table here."
        case (.code, .fr): "Bloc de code ignoré."
        case (.table, .fr): "Ici se trouve un tableau."
        case (.code, .es): "Bloque de código omitido."
        case (.table, .es): "Aquí hay una tabla."
        case (.code, .it): "Blocco di codice saltato."
        case (.table, .it): "Qui c'è una tabella."
        }
    }
}

// MARK: - Satzteilung

nonisolated enum SentenceSplitter {
    static func split(_ text: String) -> [String] {
        let normalized = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        guard !normalized.isEmpty else { return [] }
        // Formeln schützen: Punkte in $…$ sind keine Satzenden.
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = normalized
        var sentences: [String] = []
        tokenizer.enumerateTokens(in: normalized.startIndex..<normalized.endIndex) { range, _ in
            let sentence = normalized[range].trimmingCharacters(in: .whitespacesAndNewlines)
            if !sentence.isEmpty { sentences.append(sentence) }
            return true
        }
        return mergeFalseBreaks(mergeOpenFormulas(sentences))
    }

    /// Ein Satzende innerhalb einer Formel ($…$) wird wieder zusammengefügt.
    static func mergeOpenFormulas(_ sentences: [String]) -> [String] {
        var result: [String] = []
        for sentence in sentences {
            if let previous = result.last, previous.filter({ $0 == "$" }).count % 2 == 1 {
                result[result.count - 1] = previous + " " + sentence
            } else {
                result.append(sentence)
            }
        }
        return result
    }

    static func mergeFalseBreaks(_ sentences: [String]) -> [String] {
        var result: [String] = []
        for sentence in sentences {
            if let previous = result.last, endsWithFalseBreak(previous, next: sentence) {
                result[result.count - 1] = previous + " " + sentence
            } else {
                result.append(sentence)
            }
        }
        return result
    }

    private static let abbreviations: Set<String> = [
        "mr.", "mrs.", "ms.", "dr.", "prof.", "st.", "sr.", "jr.", "vs.", "no.", "fig.", "vol.", "ch.", "pp.", "approx.",
        "e.g.", "i.e.", "cf.", "inc.", "ltd.", "co.", "mt.", "gen.", "col.", "capt.", "rev.", "etc.",
        "hr.", "fr.", "nr.", "abb.", "kap.", "bd.", "ca.", "bzw.", "vgl.", "z.b.", "u.a.", "d.h.", "s.", "jh.", "jhd.",
        "geb.", "gest.", "evtl.", "ggf.", "inkl.", "zzgl.", "usw.", "sog.", "tab.", "str.", "dipl.", "ing.", "mio.",
        "mrd.", "rd.", "bspw.", "max.", "min.", "u.u.", "o.ä.", "z.t.", "i.d.r.",
        "jan.", "feb.", "mär.", "apr.", "jun.", "jul.", "aug.", "sep.", "sept.", "okt.", "oct.", "nov.", "dez.", "dec.",
    ]

    private static let monthNames: Set<String> = [
        "januar", "februar", "märz", "april", "mai", "juni", "juli", "august", "september", "oktober", "november",
        "dezember", "january", "february", "march", "may", "june", "july", "october", "december", "jänner",
    ]

    private static func endsWithFalseBreak(_ sentence: String, next: String) -> Bool {
        guard let lastToken = sentence.split(separator: " ").last.map({ String($0).lowercased() }) else { return false }
        let nextFirst = next.split(separator: " ").first.map { String($0).lowercased().trimmingCharacters(in: .punctuationCharacters) } ?? ""
        if abbreviations.contains(lastToken) { return true }
        if lastToken.count == 2, lastToken.first?.isLetter == true, lastToken.last == ".", sentence.count > 2 { return true }
        if lastToken.range(of: #"^\d{1,2}\.$"#, options: .regularExpression) != nil {
            if monthNames.contains(nextFirst) { return true }
            if let first = next.first, first.isLowercase { return true }
        }
        return false
    }
}

// MARK: - Formeln sprechen (einfache Regeln)

nonisolated enum FormulaSpeaker {
    /// Ersetzt $…$, $$…$$, \(…\) und \[…\] je nach Modus.
    static func speak(_ text: String, mode: ReadAloudFormulaMode, language: SpeechLanguage) -> String {
        var result = ""
        var rest = Substring(text)
        while let range = nextFormula(in: rest) {
            result += rest[rest.startIndex..<range.outer.lowerBound]
            let latex = String(rest[range.inner])
            if mode != .skip {
                let written = mode == .model ? spokenByModel(latex, language: language) : nil
                let spoken = (written ?? speakLatex(latex, language: language)).trimmingCharacters(in: .whitespaces)
                if !spoken.isEmpty { result += " " + spoken + " " }
            }
            rest = rest[range.outer.upperBound...]
        }
        result += rest
        return result.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+([,.;:!?])"#, with: "$1", options: .regularExpression)
    }

    // MARK: Vom KI-Modell umgeschriebene Formeln

    private static let written = OSAllocatedUnfairLock(initialState: [String: String]())
    private static func key(_ latex: String, _ language: SpeechLanguage) -> String { language.rawValue + "|" + latex.trimmingCharacters(in: .whitespacesAndNewlines) }
    static func spokenByModel(_ latex: String, language: SpeechLanguage) -> String? { written.withLock { $0[key(latex, language)] } }
    static func remember(_ spoken: String, for latex: String, language: SpeechLanguage) { written.withLock { $0[key(latex, language)] = spoken } }

    /// Alle Formeln eines Textes, ohne Wiederholungen. Einzelne Zeichen (`$x$`) sprechen die Regeln gut genug.
    static func formulas(in text: String) -> [String] {
        var result: [String] = []
        var rest = Substring(text)
        while let range = nextFormula(in: rest) {
            let latex = String(rest[range.inner]).trimmingCharacters(in: .whitespacesAndNewlines)
            if latex.count > 3, !result.contains(latex) { result.append(latex) }
            rest = rest[range.outer.upperBound...]
        }
        return result
    }

    /// Text ohne Formeln (für das Wiederfinden in der gerenderten Nachricht).
    static func stripFormulas(_ text: String) -> String {
        speak(text, mode: .skip, language: .de).trimmingCharacters(in: .whitespaces)
    }

    private static func nextFormula(in text: Substring) -> (outer: Range<Substring.Index>, inner: Range<Substring.Index>)? {
        let delimiters: [(String, String)] = [("$$", "$$"), ("\\[", "\\]"), ("\\(", "\\)"), ("$", "$")]
        var best: (outer: Range<Substring.Index>, inner: Range<Substring.Index>)?
        for (open, close) in delimiters {
            guard let start = text.range(of: open) else { continue }
            if open == "$", start.lowerBound > text.startIndex, text[text.index(before: start.lowerBound)] == "\\" { continue }
            guard let end = text.range(of: close, range: start.upperBound..<text.endIndex) else { continue }
            if open == "$" {
                // Geldbeträge („5 $“, „$5“) sind keine Formeln: Inhalt nicht leer, kein Leerzeichen innen am Rand.
                let inner = text[start.upperBound..<end.lowerBound]
                if inner.isEmpty || inner.first == " " || inner.last == " " { continue }
            }
            if best == nil || start.lowerBound < best!.outer.lowerBound {
                best = (start.lowerBound..<end.upperBound, start.upperBound..<end.lowerBound)
            }
        }
        return best
    }

    /// Wenige, häufige LaTeX-Bausteine in Worte.
    static func speakLatex(_ latex: String, language: SpeechLanguage) -> String {
        let de = language == .de
        var text = latex
        let words: [(String, String)] = [
            (#"\\frac\{([^{}]*)\}\{([^{}]*)\}"#, de ? "$1 durch $2" : "$1 over $2"),
            (#"\\sqrt\{([^{}]*)\}"#, de ? "Wurzel aus $1" : "square root of $1"),
            (#"\^\{?2\}?"#, de ? " Quadrat" : " squared"),
            (#"\^\{?3\}?"#, de ? " hoch drei" : " cubed"),
            (#"\^\{([^{}]*)\}"#, de ? " hoch $1" : " to the power of $1"),
            (#"\^(\w)"#, de ? " hoch $1" : " to the power of $1"),
            (#"_\{([^{}]*)\}"#, " $1"),
            (#"_(\w)"#, " $1"),
            (#"\\cdot|\\times"#, de ? " mal " : " times "),
            (#"\\pm"#, de ? " plus minus " : " plus or minus "),
            (#"\\approx"#, de ? " ungefähr " : " approximately "),
            (#"\\leq?|≤"#, de ? " kleiner gleich " : " less than or equal to "),
            (#"\\geq?|≥"#, de ? " größer gleich " : " greater than or equal to "),
            (#"\\neq|≠"#, de ? " ungleich " : " not equal to "),
            (#"\\to|\\rightarrow|→"#, de ? " ergibt " : " yields "),
            (#"\\Delta\s*"#, "Delta "),
            (#"\\alpha"#, "Alpha"), (#"\\beta"#, "Beta"), (#"\\gamma"#, "Gamma"), (#"\\mu"#, "My"),
            (#"\\pi"#, "Pi"), (#"\\sum"#, de ? "Summe " : "sum "), (#"\\int"#, de ? "Integral " : "integral "),
            (#"\\infty"#, de ? "unendlich" : "infinity"),
            (#"\\(?:text|mathrm|mathbf|operatorname)\{([^{}]*)\}"#, "$1"),
            (#"\\left|\\right|\\,|\\;|\\!|\\quad"#, " "),
            (#"="#, de ? " gleich " : " equals "),
            (#"\+"#, " plus "),
            (#"(?<=\s|^)-(?=\s|\w)"#, " minus "),
            (#"/"#, de ? " durch " : " over "),
            (#"\\[a-zA-Z]+"#, " "),
            (#"[{}\\]"#, " "),
        ]
        for (pattern, template) in words {
            text = text.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        return text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }
}

extension ReadAloudPreparer {
    /// Teilt den Startsatz am ersten Komma o. Ä., damit sofort etwas zu hören ist. Der Rest folgt als eigener Satz.
    static func splittingStart(_ segments: [ReadAloudSegment], at index: Int, minimum: Int = 24) -> [ReadAloudSegment] {
        guard segments.indices.contains(index) else { return segments }
        let segment = segments[index]
        // Nur wenn Gesprochenes und Sichtbares gleich sind: Sonst passte die Markierung nicht mehr.
        guard segment.spoken == segment.display, segment.spoken.count > minimum * 2,
              let cut = segment.spoken.ranges(of: /[,;:–]\s/).first(where: {
                  segment.spoken.distance(from: segment.spoken.startIndex, to: $0.lowerBound) >= minimum
                      && segment.spoken.distance(from: $0.upperBound, to: segment.spoken.endIndex) >= 12
              }) else { return segments }
        var first = segment, rest = segment
        first.spoken = String(segment.spoken[..<cut.upperBound]).trimmingCharacters(in: .whitespaces)
        rest.spoken = String(segment.spoken[cut.upperBound...])
        first.display = first.spoken
        rest.display = rest.spoken
        var result = Array(segments[..<index]) + [first, rest] + Array(segments[(index + 1)...])
        for i in result.indices { result[i].index = i }
        return result
    }

    /// Reihenfolge der Erzeugung: Startsatz und die nächsten, dann die davor (für „10 Sekunden zurück“), dann der Rest.
    nonisolated static func order(from start: Int, count: Int) -> [Int] {
        guard count > 0 else { return [] }
        let near = (start..<min(count, start + 4)), before = (max(0, start - 2)..<start).reversed()
        let after = min(count, start + 4)..<count, rest = (0..<max(0, start - 2))
        return Array(near) + Array(before) + Array(after) + Array(rest)
    }
}

/// Welcher Satz als Nächstes erzeugt wird.
nonisolated enum ReadAloudWindow {
    /// `ahead`: so viele Sätze nach dem laufenden sind höchstens fertig (`nil` = alle). `isDone`: schon erzeugt,
    /// in Arbeit oder übersprungen. Ohne Ergebnis ist gerade nichts zu tun.
    static func next(start: Int, current: Int, count: Int, ahead: Int?, isDone: (Int) -> Bool) -> Int? {
        guard let ahead else { return ReadAloudPreparer.order(from: start, count: count).first { !isDone($0) } }
        guard current < count else { return nil }
        let first = max(0, current)
        if let missing = (first...min(count - 1, first + ahead)).first(where: { !isDone($0) }) { return missing }
        // Zwei Sätze vor der Startstelle, damit „10 Sekunden zurück“ nicht wartet.
        return (max(0, start - 2)..<max(0, min(start, count))).reversed().first { !isDone($0) }
    }
}

/// Reicht der Vorlauf, damit die Wiedergabe den Rest nicht einholt?
nonisolated enum ReadAloudLead {
    /// `ahead`: fertige Sekunden ab der Startstelle, `missing`: geschätzte Dauer der fehlenden Sätze,
    /// `factor`: wie viel schneller als Echtzeit erzeugt wird, `speed`: Wiedergabetempo.
    static func isEnough(ahead: Double, missing: [Double], factor: Double, speed: Double) -> Bool {
        guard factor > 0, speed > 0 else { return false }
        var lead = ahead / speed
        for duration in missing {
            lead -= duration / factor
            if lead < 0 { return false }
            lead += duration / speed
        }
        return true
    }

    /// Grobe Dauer eines Satzes, bevor er erzeugt ist.
    static func estimate(_ segment: ReadAloudSegment) -> Double { max(0.6, Double(segment.spoken.count) / 15) }
}
