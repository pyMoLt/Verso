import Foundation

/// Statistik für „Lernen“ – reine Funktionen über Protokoll und Karten.
enum LearnStats {
    /// Tage in Folge (bis heute oder gestern) mit mindestens einer Wiederholung.
    static func streak(_ log: [ReviewLogEntry], now: Date = Date(), calendar: Calendar = .current) -> Int {
        let days = Set(log.map { calendar.startOfDay(for: $0.date) })
        var day = calendar.startOfDay(for: now)
        if !days.contains(day) {
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: day), days.contains(yesterday) else { return 0 }
            day = yesterday
        }
        var count = 0
        while days.contains(day) {
            count += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = previous
        }
        return count
    }

    /// Wiederholungen je Tag, ältester Tag zuerst (`days` Einträge, heute zuletzt).
    static func reviewsPerDay(_ log: [ReviewLogEntry], days: Int, now: Date = Date(), calendar: Calendar = .current) -> [Int] {
        let today = calendar.startOfDay(for: now)
        let counts = Dictionary(grouping: log, by: { calendar.startOfDay(for: $0.date) }).mapValues(\.count)
        return (0..<days).reversed().map { offset in
            calendar.date(byAdding: .day, value: -offset, to: today).flatMap { counts[$0] } ?? 0
        }
    }

    /// Anteil „gewusst“ (nicht „Nochmal“) der letzten `days` Tage; nil ohne Wiederholungen.
    static func retention(_ log: [ReviewLogEntry], days: Int = 30, now: Date = Date()) -> Double? {
        let since = now.addingTimeInterval(-Double(days) * 86_400)
        let recent = log.filter { $0.date >= since }
        guard !recent.isEmpty else { return nil }
        return Double(recent.filter { $0.rating != FlashcardRating.again.rawValue }.count) / Double(recent.count)
    }

    /// Fällige Karten je Tag für die nächsten `days` Tage (Tag 0 = heute inkl. Überfälliger).
    static func forecast(_ cards: [Flashcard], days: Int, now: Date = Date(), calendar: Calendar = .current) -> [Int] {
        let today = calendar.startOfDay(for: now)
        var result = Array(repeating: 0, count: days)
        for card in cards where !card.suspended && !card.isNew {
            let offset = calendar.dateComponents([.day], from: today, to: calendar.startOfDay(for: card.dueDate)).day ?? 0
            let index = max(0, offset)
            if index < days { result[index] += 1 }
        }
        return result
    }

    /// Geschätzte Sekunden je Karte aus den letzten Bewertungen (Start: 8 s).
    static func secondsPerCard(_ log: [ReviewLogEntry]) -> Double {
        let samples = log.suffix(200).compactMap(\.seconds).filter { $0 > 0 }
        guard samples.count >= 5 else { return 8 }
        let sorted = samples.sorted()
        return min(60, max(3, sorted[sorted.count / 2]))
    }
}
