import Foundation

// MARK: - Lernplan je Thema

/// Art eines Planschritts.
nonisolated enum PlanStepKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case learn
    case review
    case explainBack
    case exam

    var id: String { rawValue }

    var title: String {
        switch self {
        case .learn: L("Lernen")
        case .review: L("Wiederholung")
        case .explainBack: L("Erklär's mir zurück")
        case .exam: L("Probeklausur")
        }
    }

    var symbol: String {
        switch self {
        case .learn: "book"
        case .review: "arrow.counterclockwise"
        case .explainBack: "graduationcap"
        case .exam: "doc.text.magnifyingglass"
        }
    }

    /// Liest die Art aus einer Modell-Antwort (deutsche und englische Schreibweisen).
    static func parse(_ raw: String?) -> PlanStepKind {
        let value = (raw ?? "").lowercased().filter { $0.isLetter }
        if value.contains("review") || value.contains("wiederhol") || value.contains("repeat") { return .review }
        if value.contains("explain") || value.contains("erkl") || value.contains("teach") { return .explainBack }
        if value.contains("exam") || value.contains("klausur") || value.contains("test") || value.contains("prüf") { return .exam }
        return .learn
    }

    /// Vorsichtige Schätzung aus einem Listenpunkt: nur eindeutige Wörter zählen.
    static func guess(fromTitle title: String) -> PlanStepKind {
        let value = title.lowercased()
        if value.contains("probeklausur") || value.contains("mock exam") || value.contains("practice exam") { return .exam }
        if value.contains("zurück erklär") || value.contains("erklär's mir zurück") || value.contains("explain back")
            || value.contains("feynman") { return .explainBack }
        if value.hasPrefix("wiederhol") || value.contains("karten wiederholen") || value.hasPrefix("review") { return .review }
        return .learn
    }
}

/// Woraus ein Plan entstanden ist (nur zur Anzeige und für „Neu erstellen“).
nonisolated enum PlanSource: String, Codable, CaseIterable, Sendable {
    case examScope, documents, chats, web, pretest, chatAnswer
}

nonisolated struct PlanStep: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id = UUID()
    var title: String
    var detail: String = ""
    var dueDate: Date?
    var kind: PlanStepKind = .learn
    var isDone = false
    var doneAt: Date?
    /// Chat, der beim Start des Schritts angelegt wurde.
    var linkedSessionId: UUID?

    init(id: UUID = UUID(), title: String, detail: String = "", dueDate: Date? = nil,
         kind: PlanStepKind = .learn, isDone: Bool = false) {
        self.id = id
        self.title = title
        self.detail = detail
        self.dueDate = dueDate
        self.kind = kind
        self.isDone = isDone
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, detail, dueDate, kind, isDone, doneAt, linkedSessionId
    }

    /// Fehlende Felder bekommen Standardwerte, damit spätere Erweiterungen alte Pläne lesen.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        detail = try c.decodeIfPresent(String.self, forKey: .detail) ?? ""
        dueDate = try c.decodeIfPresent(Date.self, forKey: .dueDate)
        kind = (try? c.decodeIfPresent(PlanStepKind.self, forKey: .kind)) ?? .learn
        isDone = try c.decodeIfPresent(Bool.self, forKey: .isDone) ?? false
        doneAt = try c.decodeIfPresent(Date.self, forKey: .doneAt)
        linkedSessionId = try c.decodeIfPresent(UUID.self, forKey: .linkedSessionId)
    }
}

nonisolated struct StudyPlan: Codable, Equatable, Hashable, Sendable {
    var id = UUID()
    var title: String
    var createdAt = Date()
    var examDate: Date?
    var minutesPerDay: Int?
    var sources: [PlanSource] = []
    var steps: [PlanStep]
    /// Als Kachel auf der Themenseite angeheftet (sonst nur eine schmale Zeile).
    var isPinned = true
    /// Schmale Leiste mit dem nächsten Schritt über den Chats des Themas.
    var showsInChat = true

    init(title: String, steps: [PlanStep], examDate: Date? = nil, minutesPerDay: Int? = nil,
         sources: [PlanSource] = []) {
        self.title = title
        self.steps = steps
        self.examDate = examDate
        self.minutesPerDay = minutesPerDay
        self.sources = sources
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, createdAt, examDate, minutesPerDay, sources, steps, isPinned, showsInChat
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        examDate = try c.decodeIfPresent(Date.self, forKey: .examDate)
        minutesPerDay = try c.decodeIfPresent(Int.self, forKey: .minutesPerDay)
        sources = (try? c.decodeIfPresent([PlanSource].self, forKey: .sources)) ?? []
        steps = try c.decodeIfPresent([PlanStep].self, forKey: .steps) ?? []
        isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? true
        showsInChat = try c.decodeIfPresent(Bool.self, forKey: .showsInChat) ?? true
    }

    // MARK: Ablauf

    var doneCount: Int { steps.filter(\.isDone).count }

    /// Erster offener Schritt in Planreihenfolge.
    var nextStep: PlanStep? { steps.first { !$0.isDone } }

    var isComplete: Bool { !steps.isEmpty && steps.allSatisfy(\.isDone) }

    /// Offene Schritte, die bis zum Ende des Tages fällig sind (auch überfällige).
    func stepsDue(on day: Date = Date(), calendar: Calendar = .current) -> [PlanStep] {
        guard let endOfDay = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: day)) else { return [] }
        return steps.filter { !$0.isDone && ($0.dueDate.map { $0 < endOfDay } ?? false) }
    }

    /// Hakt einen Schritt ab oder öffnet ihn wieder.
    mutating func setDone(_ stepId: UUID, _ done: Bool, at date: Date = Date()) {
        guard let index = steps.firstIndex(where: { $0.id == stepId }) else { return }
        steps[index].isDone = done
        steps[index].doneAt = done ? date : nil
    }

    mutating func link(_ stepId: UUID, session sessionId: UUID) {
        guard let index = steps.firstIndex(where: { $0.id == stepId }) else { return }
        steps[index].linkedSessionId = sessionId
    }

    /// Verschiebt einen Schritt um `offset` Plätze (−1 = nach oben).
    mutating func move(_ stepId: UUID, by offset: Int) {
        guard let index = steps.firstIndex(where: { $0.id == stepId }) else { return }
        let target = min(max(0, index + offset), steps.count - 1)
        guard target != index else { return }
        let step = steps.remove(at: index)
        steps.insert(step, at: target)
    }

    /// Verteilt Tagesnummern (1 = heute) als Datum. Liegt eine Prüfung fest, endet der Plan
    /// spätestens am Vortag; Schritte ohne Tag bekommen den Tag ihres Vorgängers.
    static func dates(forDays days: [Int?], start: Date = Date(), examDate: Date? = nil,
                      calendar: Calendar = .current) -> [Date] {
        let today = calendar.startOfDay(for: start)
        var lastDay = 0
        var maxOffset = Int.max
        if let examDate, let until = calendar.dateComponents([.day], from: today, to: calendar.startOfDay(for: examDate)).day {
            maxOffset = max(0, until - 1)
        }
        return days.map { day in
            let offset = min(max(0, (day ?? (lastDay + 1)) - 1), maxOffset)
            lastDay = offset + 1
            return calendar.date(byAdding: .day, value: offset, to: today) ?? today
        }
    }
}

// MARK: - Antworten des Modells lesen („Als Lernplan anheften“)

nonisolated enum StudyPlanParser {
    struct RawStep: Equatable {
        var title: String
        var detail: String
        var day: Int?
        var kind: PlanStepKind
    }

    /// JSON-Schema für 7.2.
    static let planSchema: [String: Any] = [
        "type": "object",
        "properties": [
            "steps": [
                "type": "array",
                "items": [
                    "type": "object",
                    "properties": [
                        "title": ["type": "string"],
                        "detail": ["type": "string"],
                        "day": ["type": "integer"],
                        "kind": ["type": "string", "enum": ["learn", "review", "explainBack", "exam"]]
                    ],
                    "required": ["title", "detail", "day", "kind"],
                    "additionalProperties": false
                ]
            ]
        ],
        "required": ["steps"],
        "additionalProperties": false
    ]

    /// JSON-Schema für den Vortest (7.3).
    static let pretestSchema: [String: Any] = [
        "type": "object",
        "properties": [
            "questions": ["type": "array", "items": ["type": "string"]]
        ],
        "required": ["questions"],
        "additionalProperties": false
    ]

    /// Liest `{steps:[…]}`; fällt auf eine Liste im Text zurück. Höchstens 20 Schritte.
    static func steps(from raw: String) -> [RawStep] {
        if let object = jsonObject(in: raw) {
            let items = (object["steps"] as? [Any]) ?? (object["plan"] as? [Any]) ?? []
            let parsed: [RawStep] = items.compactMap { item in
                if let text = item as? String { return listStep(text) }
                guard let dict = item as? [String: Any] else { return nil }
                let title = clean(dict["title"] as? String ?? dict["name"] as? String ?? "")
                guard !title.isEmpty else { return nil }
                let day: Int? = (dict["day"] as? NSNumber)?.intValue ?? (dict["day"] as? String).flatMap { Int($0.filter(\.isNumber)) }
                return RawStep(title: String(title.prefix(120)),
                               detail: String((dict["detail"] as? String ?? dict["description"] as? String ?? "")
                                   .trimmingCharacters(in: .whitespacesAndNewlines).prefix(400)),
                               day: day.map { max(1, $0) },
                               kind: PlanStepKind.parse(dict["kind"] as? String))
            }
            if !parsed.isEmpty { return Array(parsed.prefix(20)) }
        }
        return Array(steps(fromAnswer: raw).prefix(20))
    }

    /// Liste aus einer normalen Antwort (nummeriert, Spiegelstriche, Kästchen). Unterpunkte und
    /// Folgezeilen werden zur Beschreibung des letzten Schritts.
    static func steps(fromAnswer text: String) -> [RawStep] {
        var result: [RawStep] = []
        var inCode = false
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") { inCode.toggle(); continue }
            if inCode || trimmed.isEmpty { continue }
            let indent = line.prefix { $0 == " " || $0 == "\t" }.count
            if indent < 2, let step = listStep(trimmed) {
                result.append(step)
            } else if !result.isEmpty, let marker = listMarkerEnd(trimmed) {
                // Unterpunkt → Beschreibung
                let sub = clean(String(trimmed[marker...]))
                appendDetail(sub, to: &result)
            } else if !result.isEmpty, indent >= 2 {
                appendDetail(clean(trimmed), to: &result)
            }
        }
        return result
    }

    /// Fragen des Vortests (7.3): JSON oder nummerierte Liste, 3–10 Stück.
    static func pretestQuestions(from raw: String) -> [String] {
        var questions: [String] = []
        if let object = jsonObject(in: raw) {
            let items = (object["questions"] as? [Any]) ?? []
            questions = items.compactMap { item in
                if let text = item as? String { return clean(text) }
                if let dict = item as? [String: Any] { return clean(dict["q"] as? String ?? dict["question"] as? String ?? "") }
                return nil
            }
        }
        if questions.isEmpty { questions = steps(fromAnswer: raw).map(\.title) }
        return Array(questions.filter { !$0.isEmpty }.prefix(10))
    }

    // MARK: Hilfen

    static func jsonObject(in raw: String) -> [String: Any]? {
        var text = raw.replacingOccurrences(of: "```json", with: "").replacingOccurrences(of: "```", with: "")
        if let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end {
            text = String(text[start...end])
        } else {
            return nil
        }
        guard let data = text.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// Ein Listenpunkt der obersten Ebene → Schritt. „Titel: Beschreibung“ wird getrennt,
    /// „Tag 3“ / „Day 3“ am Anfang wird zur Tagesnummer.
    private static func listStep(_ line: String) -> RawStep? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let markerEnd = listMarkerEnd(trimmed) else { return nil }
        var body = clean(String(trimmed[markerEnd...]))
        guard !body.isEmpty else { return nil }
        var day: Int?
        if let match = body.range(of: #"^(Tag|Day|Woche|Week)\s*(\d+)\s*[:\-–—.)]\s*"#, options: [.regularExpression, .caseInsensitive]) {
            let prefix = String(body[match])
            let number = Int(prefix.filter(\.isNumber))
            let isWeek = prefix.lowercased().hasPrefix("w")
            day = number.map { isWeek ? ($0 - 1) * 7 + 1 : $0 }
            body = String(body[match.upperBound...]).trimmingCharacters(in: .whitespaces)
        }
        var title = body
        var detail = ""
        for separator in [": ", " – ", " — ", " - "] {
            if let range = body.range(of: separator), body.distance(from: body.startIndex, to: range.lowerBound) <= 80 {
                title = String(body[..<range.lowerBound])
                detail = String(body[range.upperBound...])
                break
            }
        }
        title = title.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return nil }
        return RawStep(title: String(title.prefix(120)), detail: String(detail.prefix(400)), day: day,
                       kind: PlanStepKind.guess(fromTitle: title))
    }

    /// Ende des Listenzeichens („1.“, „2)“, „-“, „*“, „•“, „- [ ]“, „☐“), sonst nil.
    private static func listMarkerEnd(_ line: String) -> String.Index? {
        let patterns = [#"^\d{1,2}[.)]\s+"#, #"^[-*•]\s+(\[[ xX]\]\s+)?"#, #"^[☐☑✓✔]\s*"#]
        for pattern in patterns {
            if let range = line.range(of: pattern, options: .regularExpression) { return range.upperBound }
        }
        return nil
    }

    private static func appendDetail(_ text: String, to steps: inout [RawStep]) {
        guard !text.isEmpty, let last = steps.indices.last else { return }
        let joined = steps[last].detail.isEmpty ? text : steps[last].detail + " · " + text
        steps[last].detail = String(joined.prefix(400))
    }

    /// Markdown-Hervorhebungen und Anführungszeichen entfernen.
    static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "`", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"„“”"))
            .trimmingCharacters(in: .whitespaces)
    }
}
