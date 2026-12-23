import CoreGraphics
import Foundation
import Vision

// MARK: - Text einer Bildschirmseite (Overlay)

/// Was im Rahmen zu lesen ist: Wörter mit ihrer Lage und Sätze in Lesereihenfolge.
/// Lagen als Anteil des Rahmens (0…1), Ursprung oben links.
nonisolated struct PageText: Equatable, Sendable {
    struct Word: Equatable, Sendable {
        var text: String
        /// Mehrere bei einem getrennten Wort.
        var rects: [CGRect]
    }

    enum Kind: Equatable, Sendable { case text, item, table, formula }

    struct Sentence: Equatable, Sendable {
        var text: String
        /// Abweichend gesprochen (Tabellenzeile mit Spaltennamen, Formel).
        var spoken: String?
        var words: Range<Int>
        var kind: Kind
        /// `false`: Am unteren Rand abgeschnitten, der Rest kommt erst nach dem Scrollen.
        var isComplete = true
    }

    /// Ein erkannter Absatz, wie ihn die Erkennung liefert.
    struct Block: Equatable, Sendable {
        var words: [Word]
        var rows: [[String]]?
        var text: String { words.map(\.text).joined(separator: " ") }
        var rect: CGRect { words.flatMap(\.rects).reduce(CGRect.null) { $0.union($1) } }
        var lineHeight: CGFloat {
            let heights = words.flatMap(\.rects).map(\.height).sorted()
            return heights.isEmpty ? 0 : heights[heights.count / 2]
        }
    }

    var words: [Word] = []
    var sentences: [Sentence] = []

    var isEmpty: Bool { sentences.isEmpty }
    var hasFormula: Bool { sentences.contains { $0.kind == .formula } }
    /// Für die Frage ans Modell.
    var plain: String { sentences.map(\.text).joined(separator: "\n") }

    // MARK: Aufbereiten

    /// - Parameters:
    ///   - size: Größe des Rahmens in Punkten, für die Ränder.
    ///   - isWord: Rechtschreibprüfung, um „lonen“ von „Ionen“ zu unterscheiden.
    init(blocks raw: [Block] = [], size: CGSize = CGSize(width: 800, height: 600), skipsSmallPrint: Bool = true, isWord: (String) -> Bool = { _ in false }) {
        let edge = 2 / max(1, size.height)
        var cutAtBottom = false
        var blocks: [Block] = raw.compactMap { block in
            var block = block
            // Zeilen, die der Rand anschneidet, ergeben nur Unsinn.
            block.words.removeAll { word in
                guard let rect = word.rects.first else { return true }
                if rect.maxY > 1 - edge { cutAtBottom = true; return true }
                return rect.minY < edge
            }
            return block.words.isEmpty ? nil : block
        }
        let body = Self.bodyHeight(blocks)
        if skipsSmallPrint { blocks.removeAll { Self.isSmallPrint($0, body: body) } }
        blocks = Self.joined(Self.inReadingOrder(blocks).map(Self.withoutHyphens))
        for (index, block) in blocks.enumerated() { append(block, isLast: index == blocks.count - 1, cut: cutAtBottom, body: body, isWord: isWord) }
    }

    /// Aus fertigem Text (markiert in einer anderen App), ohne Lage auf dem Bildschirm.
    init(plain: String) {
        for paragraph in plain.components(separatedBy: .newlines) {
            for part in SentenceSplitter.split(paragraph) where part.contains(where: { $0.isLetter || $0.isNumber }) {
                sentences.append(Sentence(text: part, spoken: nil, words: 0..<0, kind: Self.isFormula(part) ? .formula : .text))
            }
        }
    }

    private mutating func append(_ block: Block, isLast: Bool, cut: Bool, body: CGFloat, isWord: (String) -> Bool) {
        var block = block
        for i in block.words.indices { block.words[i].text = Self.withCapitalI(block.words[i].text, isWord: isWord) }
        let start = words.count
        words += block.words
        if let rows = block.rows {
            var at = start
            for (index, row) in rows.enumerated() {
                let count = row.reduce(0) { $0 + $1.split(separator: " ").count }
                let range = at..<min(words.count, at + count)
                at = range.upperBound
                let cells = row.map { $0.split(separator: " ").map { Self.withCapitalI(String($0), isWord: isWord) }.joined(separator: " ") }
                sentences.append(Sentence(text: cells.joined(separator: " | "), spoken: Self.spokenRow(cells, header: index == 0 ? nil : rows[0]), words: range, kind: .table))
            }
            return
        }
        if Self.isFormula(block.text) {
            sentences.append(Sentence(text: block.text, spoken: nil, words: start..<words.count, kind: .formula))
            return
        }
        let isItem = block.words.first.map { Self.isBullet($0.text) } ?? false
        let first = isItem && block.words.count > 1 && !(block.words[0].text.first?.isNumber ?? false) ? 1 : 0
        let parts = SentenceSplitter.split(block.words.dropFirst(first).map(\.text).joined(separator: " "))
        var at = start + first
        for (index, part) in parts.enumerated() {
            let count = part.split(separator: " ").count
            let range = at..<(index == parts.count - 1 ? words.count : min(words.count, at + count))
            at = range.upperBound
            // Ohne Satzende ganz unten: Da kommt noch etwas.
            let ends = part.last.map { ".!?:;…“”\"»)".contains($0) } ?? true
            let bottom = words[range].flatMap(\.rects).map(\.maxY).max() ?? 0
            let isOpen = isLast && index == parts.count - 1 && !ends && !isItem && (cut || bottom > 1 - 1.8 * body)
            guard part.contains(where: { $0.isLetter || $0.isNumber }) else { continue }
            sentences.append(Sentence(text: part, spoken: nil, words: range, kind: isItem ? .item : .text, isComplete: !isOpen))
        }
    }

    /// Schriftgröße des Fließtexts: der Median über alle Wörter.
    static func bodyHeight(_ blocks: [Block]) -> CGFloat {
        let heights = blocks.filter { $0.rows == nil }.flatMap { block in Array(repeating: block.lineHeight, count: block.words.count) }.sorted()
        return heights.isEmpty ? 0 : heights[heights.count / 2]
    }

    /// Kopf-, Fußzeile oder Fußnote: deutlich kleiner als der Fließtext und kurz. Die gemessene Höhe
    /// schwankt je Zeile um ein Fünftel, deshalb die niedrige Grenze.
    static func isSmallPrint(_ block: Block, body: CGFloat) -> Bool {
        guard block.rows == nil, body > 0, block.words.count < 40, let first = block.words.first?.text else { return false }
        if block.lineHeight < body * 0.72 { return true }
        // Fußnote: Ziffer ohne Punkt am Anfang, in der unteren Hälfte.
        return first.count < 3 && first.allSatisfy(\.isNumber) && block.words.count > 2 && block.words[1].text.first?.isUppercase == true
            && block.rect.minY > 0.5 && block.lineHeight < body * 0.95
    }

    static func isBullet(_ word: String) -> Bool {
        ["•", "-", "–", "*", "▪", "◦", "·", "■", "‣"].contains(word) || word.wholeMatch(of: /\(?\d{1,2}[.)]/) != nil
    }

    static func isFormula(_ text: String) -> Bool {
        guard text.count < 160, text.contains(where: { "=≈≤≥∑∫√".contains($0) }) else { return false }
        let words = text.split(whereSeparator: { !$0.isLetter }).filter { $0.count > 3 }
        return words.count <= max(1, text.count / 30)
    }

    /// Eine Tabellenzeile zum Hören: „Kalium: innen 140 mM, außen 4 mM“.
    static func spokenRow(_ row: [String], header: [String]?) -> String {
        guard let header, header.count == row.count, row.count > 1 else { return row.filter { !$0.isEmpty }.joined(separator: ", ") + "." }
        let values = zip(header, row).dropFirst().filter { !$0.1.isEmpty }.map { "\($0) \($1)" }
        return row[0] + ": " + values.joined(separator: ", ") + "."
    }

    // MARK: Lesereihenfolge

    /// Spalten nacheinander, breite Überschriften und Absätze dazwischen an ihrer Stelle. Die Erkennung
    /// selbst springt, sobald unter Spalten noch einspaltiger Text steht.
    static func inReadingOrder(_ blocks: [Block]) -> [Block] {
        let items = blocks.map { (block: $0, rect: $0.rect) }.sorted { ($0.rect.minY, $0.rect.minX) < ($1.rect.minY, $1.rect.minX) }
        return order(items).map(\.block)
    }

    private typealias Placed = (block: Block, rect: CGRect)

    private static func order(_ items: [Placed]) -> [Placed] {
        guard items.count > 1 else { return items }
        if let x = gutter(items) { return order(items.filter { $0.rect.midX < x }) + order(items.filter { $0.rect.midX >= x }) }
        // Waagerechte Streifen, zwischen denen nichts durchläuft.
        var rows: [[Placed]] = [], bottom: CGFloat = -1
        for item in items {
            if rows.isEmpty || item.rect.minY >= bottom - 0.002 { rows.append([item]) } else { rows[rows.count - 1].append(item) }
            bottom = max(bottom, item.rect.maxY)
        }
        guard rows.count > 1 else { return items }
        // Aufeinanderfolgende Streifen mit gemeinsamer Spaltenlücke gehören zusammen.
        var result: [Placed] = [], index = 0
        while index < rows.count {
            var end = index, band = rows[index], best: Int?
            while end + 1 < rows.count {
                let wider = band + rows[end + 1]
                // Eine Zeile allein hat keine Lücke; ob sie zu Spalten gehört, zeigt sich erst mit den nächsten.
                if gutter(wider) == nil, wider.contains(where: { $0.rect.width > 0.55 }) || end + 1 - index > 3 && best == nil { break }
                end += 1
                band = wider
                if gutter(band) != nil { best = end }
            }
            if gutter(rows[index]) != nil { best = max(best ?? index, index) }
            guard var last = best else { result += order(rows[index].count < items.count ? rows[index] : []); index += 1; continue }
            // Kurze Zeilen am Ende, die nur links stehen, sind meist schon die nächste Überschrift.
            while last > index, let x = gutter(rows[index...last].flatMap { $0 }) {
                let left = rows[index...last].flatMap { $0 }.filter { $0.rect.maxX <= x }.map(\.rect.width).max() ?? 0
                guard rows[last].allSatisfy({ $0.rect.maxX <= x && $0.rect.width < left * 0.5 }) else { break }
                last -= 1
            }
            result += order(rows[index...last].flatMap { $0 })
            index = last + 1
        }
        return result
    }

    /// Senkrechte Lücke, die kein Absatz kreuzt und neben der auf beiden Seiten Spalten stehen.
    private static func gutter(_ items: [Placed]) -> CGFloat? {
        let sorted = items.map(\.rect).sorted { $0.minX < $1.minX }
        var right = sorted.first?.maxX ?? 0, best: (x: CGFloat, width: CGFloat)?
        for (index, rect) in sorted.enumerated().dropFirst() {
            let gap = rect.minX - right
            if gap > 0.012, gap > best?.width ?? 0 {
                let left = sorted[..<index], others = sorted[index...]
                let isBeside = left.contains { a in others.contains { min(a.maxY, $0.maxY) - max(a.minY, $0.minY) > min(a.height, $0.height) * 0.4 } }
                // Links oben eine Abbildung, darunter Text: Dann stehen die Absätze nicht nebeneinander, sind aber breit und mehrzeilig.
                let areColumns = gap < 0.2 && left.contains { $0.width > 0.2 && $0.height > 0.07 } && others.contains { $0.width > 0.2 && $0.height > 0.07 }
                if isBeside || areColumns { best = (right + gap / 2, gap) }
            }
            right = max(right, rect.maxX)
        }
        return best?.x
    }

    /// Trennstriche am Zeilenende: „Sauer-“ + „stoff“ → „Sauerstoff“ (mit beiden Lagen).
    static func withoutHyphens(_ block: Block) -> Block {
        guard block.rows == nil else { return block }
        var result: [Word] = []
        for word in block.words {
            if let last = result.last, last.text.count > 1, let end = last.text.last, "-‐¬".contains(end), last.text.dropLast().last?.isLetter == true,
               word.text.first?.isLowercase == true, !["und", "oder", "bzw.", "and", "or"].contains(word.text),
               let a = last.rects.last, let b = word.rects.first, b.minY > a.midY {
                result[result.count - 1] = Word(text: last.text.dropLast() + word.text, rects: last.rects + word.rects)
            } else { result.append(word) }
        }
        return Block(words: result)
    }

    /// Absätze, die über einen Spaltenwechsel laufen oder die die Erkennung mitten im Satz geteilt hat, wieder zusammenfügen.
    static func joined(_ blocks: [Block]) -> [Block] {
        var result: [Block] = []
        for block in blocks {
            if let last = result.last, last.rows == nil, block.rows == nil, let end = last.words.last?.text.last, !".!?:;…".contains(end),
               last.words.count > 3, startsNextColumn(block, after: last) || continuesBelow(block, last),
               let next = block.words.first?.text, !isBullet(next), next.first?.isLowercase == true || abs(block.lineHeight - last.lineHeight) < last.lineHeight * 0.12 {
                result[result.count - 1] = withoutHyphens(Block(words: last.words + block.words.map { $0 }))
            } else { result.append(block) }
        }
        return result
    }

    private static func startsNextColumn(_ block: Block, after last: Block) -> Bool {
        block.rect.minY < last.rect.minY && block.rect.minX > last.rect.minX
    }

    /// Direkt darunter, gleich eingerückt, und die Zeile davor war voll.
    private static func continuesBelow(_ block: Block, _ last: Block) -> Bool {
        let gap = block.rect.minY - last.rect.maxY, right = max(block.rect.maxX, last.rect.maxX), width = max(block.rect.width, last.rect.width)
        return abs(block.rect.minX - last.rect.minX) < 0.02 && gap > -last.lineHeight && gap < last.lineHeight * 0.8
            && (last.words.last?.rects.last?.maxX ?? 0) > right - width * 0.2
    }

    /// Die Erkennung verwechselt „I“ und „l“ am Wortanfang.
    static func withCapitalI(_ word: String, isWord: (String) -> Bool) -> String {
        guard word.first == "l", word.count > 2 else { return word }
        let core = word.trimmingCharacters(in: .punctuationCharacters)
        guard core.first == "l", core.allSatisfy(\.isLetter), !isWord(core) else { return word }
        let fixed = "I" + core.dropFirst()
        // Zusammengesetzt („Ionensorte“): Anfang und Rest müssen für sich Wörter sein.
        let isCompound = core.count > 7 && (4...(core.count - 3)).contains { cut in
            isWord(String(fixed.prefix(cut))) && !isWord(String(core.prefix(cut))) && isWord(String(fixed.dropFirst(cut)).capitalized)
        }
        return isWord(fixed) || isCompound ? word.replacingOccurrences(of: core, with: fixed) : word
    }

    // MARK: Fürs Vorlesen

    /// Ein Satz je Eintrag, in derselben Reihenfolge wie `sentences`.
    func segments(_ sentences: [Sentence]? = nil, fixedLanguage: SpeechLanguage?, fallback: SpeechLanguage) -> [ReadAloudSegment] {
        var previous: SpeechLanguage?
        let list = sentences ?? self.sentences
        return list.enumerated().map { index, sentence in
            // Kurze Sätze allein verraten ihre Sprache nicht: die Nachbarn mitlesen.
            let around = list[max(0, index - 1)...min(list.count - 1, index + 1)].map(\.text).joined(separator: " ")
            let language = fixedLanguage ?? SpeechLanguageDetector.detect(around, previous: previous, fallback: fallback)
            previous = language
            let spoken = sentence.kind == .formula ? Self.formulaWord(language) : sentence.spoken ?? sentence.text
            return ReadAloudSegment(index: index, spoken: spoken, display: sentence.text, language: language)
        }
    }

    static func formulaWord(_ language: SpeechLanguage) -> String {
        switch language {
        case .de: "Hier steht eine Formel."
        case .en: "There is a formula here."
        case .fr: "Ici se trouve une formule."
        case .es: "Aquí hay una fórmula."
        case .it: "Qui c'è una formula."
        }
    }

    /// Wort des Satzes zu einem gezählten Wortteil („ATP-Spiegel“ zählt beim Vorlesen als zwei).
    func word(at piece: Int, in sentence: Sentence) -> Int? {
        var count = 0
        for index in sentence.words where words.indices.contains(index) {
            count += words[index].text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).count
            if piece < count { return index }
        }
        return sentence.words.last
    }

    /// Zeilenweise zusammengefasste Flächen, zum Hinterlegen.
    func rects(_ range: Range<Int>) -> [CGRect] {
        var lines: [CGRect] = []
        for rect in words[range.clamped(to: 0..<words.count)].flatMap(\.rects) {
            if let last = lines.last, abs(last.midY - rect.midY) < max(last.height, rect.height) * 0.5, rect.minX >= last.minX { lines[lines.count - 1] = last.union(rect) }
            else { lines.append(rect) }
        }
        return lines
    }
}

// MARK: - Beim Scrollen weiterlesen

/// Weiß, welche Sätze schon vorgelesen oder vorgemerkt sind, und findet auf der neuen Ansicht den Anschluss.
nonisolated struct PageTrail: Equatable, Sendable {
    private(set) var keys: [String] = []

    static func key(_ text: String) -> String { String(text.lowercased().filter { $0.isLetter || $0.isNumber }) }

    /// Dieselbe Stelle, auch wenn die Erkennung ein paar Zeichen anders liest.
    static func isSame(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        let shorter = min(a.count, b.count), longer = max(a.count, b.count)
        guard shorter >= 12, longer - shorter <= longer / 4 else { return false }
        // „Aufgabe 4“ ist nicht „Aufgabe 5“.
        let numbers = (a.filter(\.isNumber), b.filter(\.isNumber))
        if !numbers.0.isEmpty, !numbers.1.isEmpty, numbers.0 != numbers.1 { return false }
        if a.prefix(24) == b.prefix(24), abs(a.count - b.count) < max(a.count, b.count) / 4 { return true }
        func pairs(_ text: String) -> [String: Int] { zip(text, text.dropFirst()).reduce(into: [:]) { $0["\($1.0)\($1.1)", default: 0] += 1 } }
        let left = pairs(a), right = pairs(b)
        let shared = left.reduce(0) { $0 + min($1.value, right[$1.key] ?? 0) }
        return Double(2 * shared) / Double(a.count + b.count - 2) > 0.86
    }

    /// Wo die Seite an das Bekannte anschließt. Verglichen wird die ganze Satzfolge (Smith-Waterman), nicht ein einzelner
    /// Satz: In Aufgaben, Listen und Tabellen steht derselbe Satz oft mehrmals auf einer Seite.
    private func anchor(on page: [String]) -> (known: Int, page: Int)? {
        let first = max(0, keys.count - 120)
        var above = Array(repeating: 0, count: page.count + 1), best = 0, found: (known: Int, page: Int)?
        for known in first..<keys.count {
            var row = Array(repeating: 0, count: page.count + 1)
            for (index, text) in page.enumerated() {
                let match = Self.isSame(text, keys[known])
                row[index + 1] = max(0, above[index] + (match ? 2 : -2), above[index + 1] - 2, row[index] - 2)
                // Gleich gut: der spätere bekannte Satz, auf der Seite aber die erste Stelle – lieber etwas doppelt als übersprungen.
                if match, row[index + 1] > best || (row[index + 1] == best && known > (found?.known ?? -1)) { best = row[index + 1]; found = (known, index) }
            }
            above = row
        }
        return found
    }

    /// Neue Sätze der Ansicht. `isWaiting`: Alles Bekannte ist gelesen, also zählt auch eine Seite ohne Anschluss.
    mutating func additions(from page: PageText, isWaiting: Bool) -> [PageText.Sentence] {
        let visible = page.sentences.filter(\.isComplete)
        let start: Int
        if let anchor = anchor(on: visible.map { Self.key($0.text) }) {
            // Unter dem Anschluss kann noch Bekanntes stehen: zurückgescrollt, oder der letzte Satz wurde diesmal anders erkannt.
            start = anchor.page + 1 + (keys.count - 1 - anchor.known)
        } else {
            guard isWaiting || keys.isEmpty else { return [] }
            start = 0
        }
        let new = Array(visible.dropFirst(start))
        keys += new.map { Self.key($0.text) }
        return new
    }

    /// Satz der Ansicht, der zum vorgemerkten Satz `index` gehört.
    func sentence(for index: Int, on page: PageText) -> PageText.Sentence? {
        guard keys.indices.contains(index) else { return nil }
        let texts = page.sentences.map { Self.key($0.text) }
        let hits = texts.indices.filter { Self.isSame(texts[$0], keys[index]) }
        guard hits.count > 1 else { return hits.first.map { page.sentences[$0] } }
        // Mehrere Stellen: die, deren Nachbarn auch passen.
        func fit(_ hit: Int) -> Int {
            func run(_ step: Int) -> Int {
                var count = 0
                while count < 4, keys.indices.contains(index + step * (count + 1)), texts.indices.contains(hit + step * (count + 1)),
                      Self.isSame(texts[hit + step * (count + 1)], keys[index + step * (count + 1)]) { count += 1 }
                return count
            }
            return (run(-1) + run(1)) * 2 + (texts[hit] == keys[index] ? 1 : 0)
        }
        let best = hits.map(fit).max()
        return hits.first { fit($0) == best }.map { page.sentences[$0] }
    }

    mutating func reset() { keys = [] }
}

// MARK: - Erkennung

nonisolated enum PageRecognizer {
    /// Absätze eines Bildes in Lesereihenfolge (auf dem Gerät).
    static func blocks(in image: CGImage) async throws -> [PageText.Block] {
        var request = RecognizeDocumentsRequest()
        request.textRecognitionOptions.automaticallyDetectLanguage = true
        request.textRecognitionOptions.useLanguageCorrection = true
        request.textRecognitionOptions.recognitionLanguages = TextRecognizer.languages.map { Locale.Language(identifier: $0) }
        guard let document = try await request.perform(on: image).first?.document else { return [] }
        func rect(_ region: NormalizedRegion) -> CGRect {
            let box = region.boundingBox.cgRect
            return CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
        }
        func words(_ text: DocumentObservation.Container.Text) -> [PageText.Word] {
            (text.words ?? text.lines).flatMap { item in
                item.transcript.split(whereSeparator: \.isWhitespace).map { PageText.Word(text: String($0), rects: [rect(item.boundingRegion)]) }
            }
        }
        var tables = document.tables.map { table in
            let rows = table.rows.map { row in row.map { $0.content.text.transcript.split(whereSeparator: \.isWhitespace).joined(separator: " ") } }
            return (rect: rect(table.boundingRegion), block: PageText.Block(words: table.rows.flatMap { $0.flatMap { words($0.content.text) } }, rows: rows))
        }
        var result: [PageText.Block] = []
        for paragraph in document.paragraphs {
            let area = rect(paragraph.boundingRegion), center = CGPoint(x: area.midX, y: area.midY)
            // Zellen stehen auch als Absätze da: an ihrer Stelle kommt einmal die ganze Tabelle.
            if let index = tables.firstIndex(where: { $0.rect.insetBy(dx: -0.005, dy: -0.005).contains(center) }) {
                if !tables[index].block.words.isEmpty { result.append(tables[index].block); tables[index].block.words = [] }
                continue
            }
            result.append(PageText.Block(words: words(paragraph)))
        }
        return result
    }
}
