import SwiftUI

// MARK: - Themen
//
// Ein Thema bündelt Chats (aktiv und archiviert), Karten, Lernplan, Quizze und Material.
// Höchstens zwei Ebenen: Thema → Unterthema. „Ohne Thema“ ist kein Eintrag, sondern der Zustand
// `topicId == nil`.

/// Farbe eines Themas: Punkt, Chip, Tönung des Farbfelds.
nonisolated enum TopicColor: String, Codable, CaseIterable, Identifiable, Sendable {
    case violet, indigo, ocean, teal, green, amber, coral, rose

    var id: String { rawValue }

    var color: Color {
        switch self {
        case .violet: Color(red: 0.49, green: 0.36, blue: 0.93)
        case .indigo: Color(red: 0.35, green: 0.38, blue: 0.90)
        case .ocean:  Color(red: 0.12, green: 0.52, blue: 0.90)
        case .teal:   Color(red: 0.07, green: 0.62, blue: 0.56)
        case .green:  Color(red: 0.30, green: 0.66, blue: 0.24)
        case .amber:  Color(red: 0.88, green: 0.58, blue: 0.08)
        case .coral:  Color(red: 0.89, green: 0.40, blue: 0.24)
        case .rose:   Color(red: 0.89, green: 0.29, blue: 0.49)
        }
    }

    var displayName: String {
        switch self {
        case .violet: L("Violett")
        case .indigo: L("Indigo")
        case .ocean: L("Ozean")
        case .teal: L("Türkis")
        case .green: L("Grün")
        case .amber: L("Bernstein")
        case .coral: L("Koralle")
        case .rose: L("Rose")
        }
    }

    /// Nächste Farbe für ein neues Thema: die am seltensten benutzte, bei Gleichstand in Reihenfolge.
    static func next(after used: [TopicColor]) -> TopicColor {
        let counts = Dictionary(used.map { ($0, 1) }, uniquingKeysWith: +)
        return allCases.min { (counts[$0] ?? 0, index($0)) < (counts[$1] ?? 0, index($1)) } ?? .violet
    }

    private static func index(_ color: TopicColor) -> Int { allCases.firstIndex(of: color) ?? 0 }
}

/// Graphit für „Ohne Thema“.
nonisolated enum NoTopicStyle {
    static let color = Color(red: 0.55, green: 0.56, blue: 0.60)
}

nonisolated struct Topic: Identifiable, Codable, Equatable, Hashable, Sendable {
    let id: UUID
    var name: String
    /// Oberthema (nur eine Ebene).
    var parentId: UUID?
    var color: TopicColor
    var symbol: String?
    var examDate: Date?
    /// Neue Karten pro Tag.
    var newCardsPerDay: Int = 20
    /// Höchstens so viele Wiederholungen pro Tag; nil = unbegrenzt.
    var reviewsPerDay: Int?
    var createdAt: Date
    var isArchived: Bool = false
    var archivedAt: Date?
    /// Chats, die mit dem Thema ins Archiv gewandert sind (kommen beim Wiederherstellen zurück).
    var archivedSessionIds: [UUID]?
    /// Von Hand angepinnt (steht oben in der Seitenleiste); der Zeitpunkt gibt die Reihenfolge.
    var pinnedAt: Date?
    /// Von Hand angelegt: zählt als erste Nutzung, damit ein neues Thema oben erscheint.
    /// Beim Umzug entstandene Themen haben keinen Wert.
    var startedAt: Date?
    /// Lernplan des Themas.
    var plan: StudyPlan?

    init(id: UUID = UUID(), name: String, parentId: UUID? = nil, color: TopicColor,
         symbol: String? = nil, examDate: Date? = nil, createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.parentId = parentId
        self.color = color
        self.symbol = symbol
        self.examDate = examDate
        self.createdAt = createdAt
    }

    /// Tage bis zur Prüfung (nil ohne Datum, negativ nach der Prüfung).
    func daysUntilExam(from now: Date = Date()) -> Int? {
        guard let examDate else { return nil }
        let calendar = Calendar.current
        return calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: examDate)).day
    }

    /// Vergleichsschlüssel für Namen: Groß/Klein und Leerzeichen egal.
    static func normalizedName(_ name: String) -> String {
        name.lowercased()
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

/// Wählbare Symbole für Themen (statt des Farbpunkts).
nonisolated enum TopicSymbol: String, CaseIterable, Identifiable {
    case book = "book.closed", atom, flask, leaf, heart, brain, bones = "figure.stand", pills
    case function, chart = "chart.bar", code = "chevron.left.forwardslash.chevron.right", gear = "gearshape"
    case globe, building = "building.columns", scale = "scalemass", music = "music.note", palette = "paintpalette", language = "character.bubble"
    var id: String { rawValue }

    var title: String {
        switch self {
        case .book: L("Buch")
        case .atom: L("Atom")
        case .flask: L("Kolben")
        case .leaf: L("Blatt")
        case .heart: L("Herz")
        case .brain: L("Gehirn")
        case .bones: L("Körper")
        case .pills: L("Tabletten")
        case .function: L("Formel")
        case .chart: L("Diagramm")
        case .code: L("Code")
        case .gear: L("Technik")
        case .globe: L("Globus")
        case .building: L("Geschichte")
        case .scale: L("Gewicht")
        case .music: L("Musik")
        case .palette: L("Kunst")
        case .language: L("Sprache")
        }
    }
}

/// Wie ein Chat zu seinem Thema kam.
nonisolated enum TopicSource: String, Codable, Sendable {
    /// Vom Modell einem bestehenden Thema zugeordnet.
    case auto
    /// Vom Nutzer gewählt (oder im Thema gestartet) – wird nie automatisch überschrieben.
    case manual
}

// MARK: - Ähnliche Themen (Vorschläge zum Zusammenlegen)

extension Topic {
    /// Paare mit fast gleichem Namen („Biochem“ und „Biochemie“): das zweite ist das mit mehr Chats.
    static func similarPairs(_ topics: [Topic], chats: (UUID) -> Int) -> [(from: Topic, into: Topic)] {
        var result: [(Topic, Topic)] = []
        var used = Set<UUID>()
        let active = topics.filter { !$0.isArchived }
        for (index, first) in active.enumerated() where !used.contains(first.id) {
            for second in active[(index + 1)...] where !used.contains(second.id) && isSimilar(first.name, second.name) {
                let (small, large) = chats(first.id) <= chats(second.id) ? (first, second) : (second, first)
                result.append((small, large))
                used.formUnion([first.id, second.id])
                break
            }
        }
        return result.map { (from: $0.0, into: $0.1) }
    }

    static func isSimilar(_ a: String, _ b: String) -> Bool {
        let x = normalizedName(a), y = normalizedName(b)
        guard x != y else { return true }
        let (short, long) = x.count <= y.count ? (x, y) : (y, x)
        guard short.count >= 5 else { return false }
        // Gleicher Anfang und höchstens drei Zeichen mehr – oder ein Tippfehler.
        if long.hasPrefix(short), long.count - short.count <= 3 { return true }
        return long.count - short.count <= 1 && distance(Array(short), Array(long)) <= 1
    }

    private static func distance(_ a: [Character], _ b: [Character]) -> Int {
        var row = Array(0...b.count)
        for i in 1...max(1, a.count) where i <= a.count {
            var previous = row[0]
            row[0] = i
            for j in 1...b.count {
                let current = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, previous + (a[i - 1] == b[j - 1] ? 0 : 1))
                previous = current
            }
        }
        return row[b.count]
    }
}
