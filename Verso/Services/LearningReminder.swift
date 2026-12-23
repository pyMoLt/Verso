import Foundation
@preconcurrency import UserNotifications

// MARK: - Erinnerung ans Lernen
//
// Mitteilungen lassen sich beim Auslösen nicht mehr prüfen. Darum plant Verso die nächsten sieben
// Tage einzeln vor – nur Tage, an denen zur gewählten Uhrzeit Karten fällig sind – und plant neu,
// sobald sich Karten ändern.

nonisolated enum LearningReminder {
    static let identifierPrefix = "verso-learning-reminder-"

    struct Planned: Equatable, Sendable {
        var fireDate: Date
        var count: Int
    }

    /// Tage, an denen eine Erinnerung kommt. `reviewDueDates`: Fälligkeiten der schon gelernten
    /// Karten; `newCards`: neue Karten, die täglich dazukommen dürfen (zählen jeden Tag mit).
    static func plan(reviewDueDates: [Date], newCards: Int, minutes: Int, now: Date = Date(),
                     days: Int = 7, calendar: Calendar = .current) -> [Planned] {
        let today = calendar.startOfDay(for: now)
        return (0..<days).compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: offset, to: today),
                  let fire = calendar.date(byAdding: .minute, value: minutes, to: day),
                  fire > now else { return nil }
            let count = reviewDueDates.filter { $0 <= fire }.count + max(0, newCards)
            return count > 0 ? Planned(fireDate: fire, count: count) : nil
        }
    }

    /// Ersetzt alle geplanten Erinnerungen.
    static func schedule(_ planned: [Planned], secondsPerCard: Double) {
        let center = UNUserNotificationCenter.current()
        center.getPendingNotificationRequests { requests in
            let old = requests.map(\.identifier).filter { $0.hasPrefix(identifierPrefix) }
            center.removePendingNotificationRequests(withIdentifiers: old)
            for item in planned {
                let content = UNMutableNotificationContent()
                content.title = L("Zeit zum Lernen")
                let minutes = max(1, Int((Double(item.count) * secondsPerCard / 60).rounded(.up)))
                content.body = item.count == 1 ? L("1 Karte ist fällig – ca. 1 min.")
                                               : L("\(item.count) Karten sind fällig – ca. \(minutes) min.")
                content.sound = .default
                let components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: item.fireDate)
                let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
                let id = identifierPrefix + ISO8601DateFormatter().string(from: item.fireDate)
                center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
            }
        }
    }

    static func cancelAll() {
        let center = UNUserNotificationCenter.current()
        center.getPendingNotificationRequests { requests in
            let old = requests.map(\.identifier).filter { $0.hasPrefix(identifierPrefix) }
            center.removePendingNotificationRequests(withIdentifiers: old)
        }
    }

    /// Fragt einmal nach der Erlaubnis; das Ergebnis kommt auf dem Hauptthread zurück.
    static func requestAuthorization(_ completion: @escaping @MainActor @Sendable (Bool) -> Void) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            Task { @MainActor in completion(granted) }
        }
    }
}
