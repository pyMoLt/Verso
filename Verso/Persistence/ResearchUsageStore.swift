import Foundation
import Combine

/// Zählt die Suchen pro Recherche-Quelle und die Aufrufe pro Werkzeug (heute, dieser Monat, insgesamt)
/// und merkt sich den letzten Fehler.
/// Die App sieht nur, was sie selbst geschickt hat – das Restkontingent einer Quelle (z. B. der
/// kostenlosen Exa-Stufe) lässt sich nicht abfragen. Ablage: `research-usage.json`.
@MainActor
final class ResearchUsageStore: ObservableObject {
    static let shared = ResearchUsageStore()

    struct Entry: Codable, Equatable {
        var day = ""
        var dayCount = 0
        var month = ""
        var monthCount = 0
        /// Seit Beginn der Zählung. Ältere Dateien kennen nur Tag und Monat: Dann beginnt die Summe beim
        /// letzten bekannten Monat.
        var totalCount: Int?
        var total: Int { max(totalCount ?? 0, monthCount) }
        var lastUsedAt: Date?
        var lastError: String?
        var lastErrorAt: Date?
    }

    @Published private(set) var entries: [String: Entry] = [:]

    private static var fileURL: URL { AppStorageLocation.root.appendingPathComponent("research-usage.json") }

    private init() {
        if let data = try? Data(contentsOf: Self.fileURL),
           let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) {
            entries = decoded
        }
    }

    static func dayKey(_ date: Date = Date()) -> String { String(ISO8601DateFormatter.localDay.string(from: date).prefix(10)) }
    static func monthKey(_ date: Date = Date()) -> String { String(dayKey(date).prefix(7)) }

    func record(_ source: ResearchSource, error: String? = nil, now: Date = Date()) {
        record(key: source.rawValue, error: error, now: now)
    }

    /// Aufruf eines Werkzeugs (`web_search`, `run_file`, `mcp_…`).
    func record(tool name: String, error: String? = nil, now: Date = Date()) {
        record(key: Self.toolKey(name), error: error, now: now)
    }

    static func toolKey(_ name: String) -> String {
        "tool." + (["coding_sandbox", "python"].contains(name) ? "run_file" : name)
    }

    private func record(key: String, error: String?, now: Date) {
        var entry = entries[key] ?? Entry()
        let total = entry.total
        let day = Self.dayKey(now), month = Self.monthKey(now)
        if entry.day != day { entry.day = day; entry.dayCount = 0 }
        if entry.month != month { entry.month = month; entry.monthCount = 0 }
        entry.totalCount = total + 1
        entry.dayCount += 1
        entry.monthCount += 1
        entry.lastUsedAt = now
        if let error {
            entry.lastError = String(error.prefix(200))
            entry.lastErrorAt = now
        }
        entries[key] = entry
        save()
    }

    func counts(_ source: ResearchSource, now: Date = Date()) -> UsageCounts { counts(key: source.rawValue, now: now) }
    func counts(tool name: String, now: Date = Date()) -> UsageCounts { counts(key: Self.toolKey(name), now: now) }

    private func counts(key: String, now: Date) -> UsageCounts {
        guard let entry = entries[key] else { return UsageCounts() }
        return UsageCounts(today: entry.day == Self.dayKey(now) ? entry.dayCount : 0,
                           month: entry.month == Self.monthKey(now) ? entry.monthCount : 0, total: entry.total)
    }

    func today(_ source: ResearchSource, now: Date = Date()) -> Int { counts(source, now: now).today }
    func thisMonth(_ source: ResearchSource, now: Date = Date()) -> Int { counts(source, now: now).month }

    // MARK: Frühere Werkzeug-Aufrufe

    private static let historyKey = "tool.history"

    /// Verso zählt Werkzeuge ab 5.0. Ältere Aufrufe stehen in den gespeicherten Chats: einmal
    /// zusammenzählen, damit „gesamt“ stimmt.
    func adoptToolHistory(folders: [URL] = [AppStorageLocation.sessionsDir, AppStorageLocation.archiveDir, AppStorageLocation.trashDir]) async {
        guard entries[Self.historyKey] == nil else { return }
        let found = await Task.detached(priority: .utility) { Self.toolHistory(in: folders) }.value
        guard entries[Self.historyKey] == nil else { return }
        for (name, count) in found {
            let key = Self.toolKey(name)
            var entry = entries[key] ?? Entry()
            entry.totalCount = max(entry.total, count)
            entries[key] = entry
        }
        entries[Self.historyKey] = Entry(day: Self.dayKey(), month: Self.monthKey())
        save()
    }

    nonisolated static func toolHistory(in folders: [URL]) -> [String: Int] {
        var result: [String: Int] = [:]
        for folder in folders {
            let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
            for file in files where file.pathExtension == "json" {
                autoreleasepool {
                    guard let data = try? Data(contentsOf: file),
                          let chat = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
                    for message in chat["messages"] as? [[String: Any]] ?? [] {
                        for call in message["toolCalls"] as? [[String: Any]] ?? [] {
                            guard let name = call["name"] as? String, !name.isEmpty else { continue }
                            result[["coding_sandbox", "python"].contains(name) ? "run_file" : name, default: 0] += 1
                        }
                    }
                }
            }
        }
        return result
    }

    func entry(_ source: ResearchSource) -> Entry? { entries[source.rawValue] }

    private func save() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: Self.fileURL, options: .atomic)
    }
}

struct UsageCounts: Equatable {
    var today = 0
    var month = 0
    var total = 0
}

/// Aufruf aus beliebigen Threads (Recherche-Pipeline).
nonisolated enum ResearchUsage {
    static func record(_ source: ResearchSource, error: String? = nil) {
        Task { @MainActor in ResearchUsageStore.shared.record(source, error: error) }
    }

    static func record(tool name: String, error: String? = nil) {
        Task { @MainActor in ResearchUsageStore.shared.record(tool: name, error: error) }
    }
}

private extension ISO8601DateFormatter {
    /// Datum in der lokalen Zeitzone („2026-10-14“) – der Tageszähler springt um Mitternacht.
    nonisolated(unsafe) static let localDay: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate, .withDashSeparatorInDate]
        formatter.timeZone = .current
        return formatter
    }()
}
