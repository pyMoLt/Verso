import Foundation
import os

// MARK: - Glossar je Thema

nonisolated struct GlossaryEntry: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id = UUID()
    var term: String
    var definition: String
    var sourceSessionId: UUID?
    var createdAt = Date()
}

nonisolated enum GlossaryParser {
    static let schema: [String: Any] = [
        "type": "object",
        "properties": [
            "terms": [
                "type": "array",
                "items": [
                    "type": "object",
                    "properties": ["term": ["type": "string"], "definition": ["type": "string"]],
                    "required": ["term", "definition"],
                    "additionalProperties": false
                ]
            ]
        ],
        "required": ["terms"],
        "additionalProperties": false
    ]

    /// Begriffe aus 7.7; leere und zu lange Einträge fallen weg.
    static func terms(from raw: String) -> [(term: String, definition: String)] {
        guard let object = StudyPlanParser.jsonObject(in: raw) else { return [] }
        let items = (object["terms"] as? [[String: Any]]) ?? []
        return items.compactMap { item in
            let term = StudyPlanParser.clean(item["term"] as? String ?? "")
            let definition = (item["definition"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty, term.count <= 60, !definition.isEmpty else { return nil }
            return (term, String(definition.prefix(400)))
        }
    }

    /// Fügt neue Begriffe hinzu; vorhandene (gleicher Name, Groß/Klein egal) bleiben unverändert.
    static func merge(_ new: [(term: String, definition: String)], into entries: [GlossaryEntry],
                      source: (String) -> UUID? = { _ in nil }, now: Date = Date()) -> [GlossaryEntry] {
        var result = entries
        var known = Set(entries.map { Topic.normalizedName($0.term) })
        for item in new {
            let key = Topic.normalizedName(item.term)
            guard known.insert(key).inserted else { continue }
            result.append(GlossaryEntry(term: item.term, definition: item.definition,
                                        sourceSessionId: source(item.term), createdAt: now))
        }
        return result.sorted { $0.term.localizedCaseInsensitiveCompare($1.term) == .orderedAscending }
    }
}

/// Ablage `glossary/<topicId>.json`.
nonisolated enum GlossaryStore {
    static var directory: URL { AppStorageLocation.root.appendingPathComponent("glossary", isDirectory: true) }

    static func fileURL(_ topicId: UUID, in directory: URL = directory) -> URL {
        directory.appendingPathComponent("\(topicId.uuidString).json")
    }

    static func load(_ topicId: UUID, from directory: URL = directory) -> [GlossaryEntry] {
        guard let data = try? Data(contentsOf: fileURL(topicId, in: directory)) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([GlossaryEntry].self, from: data)) ?? []
    }

    static func save(_ entries: [GlossaryEntry], for topicId: UUID, to directory: URL = directory) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try AppStorageLocation.writeAtomically(encoder.encode(entries), to: fileURL(topicId, in: directory))
        } catch {
            AppLog.persistence.error("Glossar konnte nicht gespeichert werden: \(error.localizedDescription)")
        }
    }
}
