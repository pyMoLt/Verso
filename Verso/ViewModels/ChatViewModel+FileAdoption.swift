import Foundation

/// Dateien aus dem Arbeitsordner in Verso übernehmen: Lernplan und Karten. Immer erst nach einem
/// Klick des Nutzers – das Modell selbst kann Themen, Pläne und Karten nicht verändern.
nonisolated enum FileAdoption {
    /// Schritte aus einer Plan-Datei: JSON (`steps`), Tabelle (Spalten für Tag, Titel, Inhalt) oder Liste.
    static func planSteps(name: String, text: String) -> [StudyPlanParser.RawStep] {
        switch (name as NSString).pathExtension.lowercased() {
        case "json":
            return StudyPlanParser.steps(from: text.hasPrefix("[") ? "{\"steps\":\(text)}" : text)
        case "csv", "tsv":
            let rows = table(text)
            guard rows.count >= 3, let header = rows.first?.map({ $0.lowercased() }) else { return [] }
            func column(_ words: [String]) -> Int? { header.firstIndex { cell in words.contains { cell.contains($0) } } }
            let day = column(["tag", "day", "woche", "week", "datum", "date"])
            let title = column(["titel", "title", "thema", "topic", "schritt", "step", "aufgabe", "task", "inhalt"]) ?? (day == 0 ? 1 : 0)
            return rows.dropFirst().prefix(20).compactMap { row in
                guard row.indices.contains(title), !row[title].isEmpty else { return nil }
                let rest = row.indices.filter { $0 != title && $0 != day && !row[$0].isEmpty }.map { row[$0] }
                return StudyPlanParser.RawStep(title: String(row[title].prefix(120)), detail: String(rest.joined(separator: " · ").prefix(400)),
                                               day: day.flatMap { row.indices.contains($0) ? Int(row[$0].filter(\.isNumber)) : nil }.map { max(1, min($0, 400)) },
                                               kind: PlanStepKind.parse(nil))
            }
        default:
            let steps = StudyPlanParser.steps(fromAnswer: text)
            return steps.count >= 2 ? steps : []
        }
    }

    /// Vorder- und Rückseiten aus einer Kartendatei: Tabelle mit zwei Spalten oder „Frage: … / Antwort: …“.
    static func cardPairs(name: String, text: String) -> [(front: String, back: String)] {
        if ["csv", "tsv"].contains((name as NSString).pathExtension.lowercased()) {
            let rows = table(text)
            guard let header = rows.first?.map({ $0.lowercased() }), header.count >= 2 else { return [] }
            let front = header.firstIndex { cell in ["frage", "vorder", "front", "question", "begriff", "term"].contains { cell.contains($0) } }
            let back = header.firstIndex { cell in ["antwort", "rück", "back", "answer", "definition", "erklärung"].contains { cell.contains($0) } }
            guard let front, let back else { return [] }
            return rows.dropFirst().compactMap { row in
                guard row.indices.contains(max(front, back)), !row[front].isEmpty, !row[back].isEmpty else { return nil }
                return (row[front], row[back])
            }
        }
        var pairs: [(String, String)] = [], question: String?
        for line in text.components(separatedBy: .newlines) {
            let bare = line.replacingOccurrences(of: "*", with: "").trimmingCharacters(in: CharacterSet(charactersIn: "-•#> ").union(.whitespaces))
            if let match = bare.firstMatch(of: /^(?:\d+[.)]\s*)?(?:Frage|F|Vorderseite|Question|Q)\s*\d*\s*:\s*(.+)$/.ignoresCase()) {
                question = String(match.1)
            } else if let current = question, let match = bare.firstMatch(of: /^(?:Antwort|A|Rückseite|Answer)\s*\d*\s*:\s*(.+)$/.ignoresCase()) {
                pairs.append((current, String(match.1)))
                question = nil
            }
        }
        return pairs
    }

    /// Kleine CSV-Zerlegung mit Anführungszeichen; das Trennzeichen verrät die Kopfzeile.
    static func table(_ text: String) -> [[String]] {
        let first = text.prefix { !$0.isNewline }
        let separator: Character = [Character(";"), "\t", ","].max { a, b in first.filter { $0 == a }.count < first.filter { $0 == b }.count } ?? ","
        guard first.contains(separator) else { return [] }
        var rows: [[String]] = [], row: [String] = [], cell = "", quoted = false
        for character in text {
            if character == "\"" { quoted.toggle(); continue }
            if !quoted, character == separator { row.append(cell.trimmingCharacters(in: .whitespaces)); cell = ""; continue }
            if !quoted, character.isNewline {
                row.append(cell.trimmingCharacters(in: .whitespaces))
                if row.contains(where: { !$0.isEmpty }) { rows.append(row) }
                row = []; cell = ""
                continue
            }
            cell.append(character)
        }
        row.append(cell.trimmingCharacters(in: .whitespaces))
        if row.contains(where: { !$0.isEmpty }) { rows.append(row) }
        return rows
    }
}

extension ChatViewModel {
    /// Was sich aus einer Datei übernehmen lässt.
    struct FileOffer: Equatable { var planSteps = 0; var cards = 0 }

    static func offer(for file: ChatFileRef) -> FileOffer {
        guard file.bytes < 1_048_576, ["md", "txt", "csv", "tsv", "json"].contains(file.url.pathExtension.lowercased()),
              let text = FileTools.text(of: file.url) else { return FileOffer() }
        let cards = FileAdoption.cardPairs(name: file.name, text: text).count
        guard cards < 2 else { return FileOffer(cards: cards) }
        let steps = FileAdoption.planSteps(name: file.name, text: text)
        // Eine beliebige Tabelle oder Liste ist kein Lernplan: Name oder Tagesangaben müssen dafür sprechen.
        let named = file.name.range(of: #"plan|schedule|lern"#, options: [.regularExpression, .caseInsensitive]) != nil
        let looksLikePlan = steps.count >= 2 && (named || steps.filter { $0.day != nil }.count >= 2)
        return FileOffer(planSteps: looksLikePlan ? steps.count : 0)
    }

    /// „Als Lernplan übernehmen“ an einer Datei: legt den Plan im Thema des Chats an und öffnet ihn zum Prüfen.
    func adoptPlan(from file: ChatFileRef, messageId: UUID) {
        guard let session = sessions.first(where: { $0.messages.contains { $0.id == messageId } }),
              let text = FileTools.text(of: file.url) else { return }
        let raw = FileAdoption.planSteps(name: file.name, text: text)
        guard !raw.isEmpty else { return }
        if let topicId = adoptPlan(raw, session: session) { overlay = .studyPlan(topicId: topicId, edit: true) }
    }

    /// „Als Karten übernehmen“ an einer Datei. Rückgängig geht wie bei „Als Karte merken“.
    func adoptCards(from file: ChatFileRef, messageId: UUID) {
        guard let session = sessions.first(where: { $0.messages.contains { $0.id == messageId } }),
              let text = FileTools.text(of: file.url) else { return }
        let new = FileAdoption.cardPairs(name: file.name, text: text).prefix(200).map { Flashcard(front: $0.front, back: $0.back) }
        let ids = addCards(Array(new), fromSession: session.id, group: (file.name as NSString).deletingPathExtension)
        guard !ids.isEmpty else { return }
        flashcardNotice = FlashcardNotice(text: ids.count == 1 ? L("1 Karte gemerkt") : L("\(ids.count) Karten gemerkt"),
                                          sessionId: session.id, cardIds: ids)
    }

    /// Dokument eines anderen Chats in diesem Chat verwenden (Material des Themas).
    func reuseDocument(_ attachment: DocumentAttachment) {
        guard FileManager.default.isReadableFile(atPath: attachment.url.path) else {
            addSystemMessage(text: L("Das Original von „\(attachment.url.lastPathComponent)“ ist nicht mehr da."))
            return
        }
        addDocument(url: attachment.url)
    }

    /// Dokumente des Themas aus anderen Chats, je Name das neueste.
    func topicDocuments(excluding sessionId: UUID?) -> [DocumentAttachment] {
        guard let sessionId, let topicId = sessions.first(where: { $0.id == sessionId })?.topicId else { return [] }
        let family = Set(topicFamily(topicId))
        let here = Set(sessions.first { $0.id == sessionId }?.messages.compactMap { $0.documentAttachment?.url.lastPathComponent } ?? [])
        let all = (sessions + archivedSessions).filter { $0.id != sessionId && $0.topicId.map(family.contains) == true }
            .flatMap(\.messages).compactMap(\.documentAttachment)
            .filter { $0.status == .completed && !here.contains($0.url.lastPathComponent) }
        return Self.latestByName(all, name: { $0.url.lastPathComponent })
    }
}
