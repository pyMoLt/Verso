import Foundation
import os

/// Themen-Stapel: je Thema eine Datei `decks/<Themen-ID>.json`, Karten ohne Thema in
/// `decks/none.json`. Fehlt der Ordner, ist der Umzug aus den Chats noch nicht gelaufen.
enum DeckStore {
    static let schemaVersion = 1

    private struct FileFormat: Codable {
        var schemaVersion: Int
        var topicId: UUID?
        var cards: [Flashcard]
    }

    static var directory: URL { AppStorageLocation.root.appendingPathComponent("decks", isDirectory: true) }

    static func fileURL(topicId: UUID?, in dir: URL = directory) -> URL {
        dir.appendingPathComponent((topicId?.uuidString ?? "none") + ".json")
    }

    static func exists(in dir: URL = directory) -> Bool { FileManager.default.fileExists(atPath: dir.path) }

    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }

    private static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    /// Alle Karten; `topicId` kommt aus der Datei (maßgeblich). `nil`, wenn es den Ordner nicht gibt.
    static func loadAll(from dir: URL = directory) -> [Flashcard]? {
        guard exists(in: dir) else { return nil }
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        var cards: [Flashcard] = []
        for file in files where file.pathExtension == "json" {
            do {
                let deck = try decoder.decode(FileFormat.self, from: Data(contentsOf: file))
                cards += deck.cards.map { card in
                    var copy = card
                    copy.topicId = deck.topicId
                    return copy
                }
            } catch {
                AppLog.persistence.error("Stapel \(file.lastPathComponent) konnte nicht gelesen werden: \(error.localizedDescription)")
            }
        }
        return cards
    }

    /// Schreibt den Stapel eines Themas (leer = Datei entfernen).
    static func save(_ cards: [Flashcard], topicId: UUID?, in dir: URL = directory) {
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = fileURL(topicId: topicId, in: dir)
            guard !cards.isEmpty else {
                try? FileManager.default.removeItem(at: url)
                return
            }
            let data = try encoder.encode(FileFormat(schemaVersion: schemaVersion, topicId: topicId, cards: cards))
            try AppStorageLocation.writeAtomically(data, to: url)
        } catch {
            AppLog.persistence.error("Stapel konnte nicht gespeichert werden: \(error.localizedDescription)")
        }
    }

    /// Schreibt alle Stapel neu (nach dem Umzug).
    static func saveAll(_ cards: [Flashcard], in dir: URL = directory) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (topicId, group) in Dictionary(grouping: cards, by: \.topicId) {
            save(group, topicId: topicId, in: dir)
        }
    }

    /// Bilder, auf die Karten verweisen – das Aufräumen der Bilder lässt sie stehen.
    static func referencedImageIDs(in dir: URL = directory) -> Set<UUID> {
        Set((loadAll(from: dir) ?? []).compactMap(\.imageID)).union(CardTrashStore.load().compactMap(\.card.imageID))
    }
}

/// Gelöschte Karte; nach `trashDays` Tagen räumt Verso sie endgültig weg.
struct TrashedCard: Identifiable, Codable, Equatable {
    static var keepDays: Int { Tuning.current.trashDays }
    var card: Flashcard
    var deletedAt = Date()
    var id: UUID { card.id }

    func isExpired(now: Date) -> Bool { now.timeIntervalSince(deletedAt) > Double(Self.keepDays) * 86_400 }
    func daysLeft(now: Date = Date()) -> Int {
        max(0, Self.keepDays - Int(now.timeIntervalSince(deletedAt) / 86_400))
    }
}

/// `cards-trash.json`
enum CardTrashStore {
    static var fileURL: URL { AppStorageLocation.root.appendingPathComponent("cards-trash.json") }

    static func load(from url: URL = fileURL) -> [TrashedCard] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do { return try decoder.decode([TrashedCard].self, from: data) } catch {
            AppLog.persistence.error("Karten-Papierkorb konnte nicht gelesen werden: \(error.localizedDescription)")
            return []
        }
    }

    static func save(_ cards: [TrashedCard], to url: URL = fileURL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        do { try AppStorageLocation.writeAtomically(encoder.encode(cards), to: url) } catch {
            AppLog.persistence.error("Karten-Papierkorb konnte nicht gespeichert werden: \(error.localizedDescription)")
        }
    }
}

/// Wiederholungs-Protokoll (`reviews.jsonl`, eine Zeile je Bewertung) für Statistik und Tageslimits.
struct ReviewLogEntry: Codable, Equatable {
    var date: Date
    var cardId: UUID
    var topicId: UUID?
    var rating: String
    /// War die Karte vor dieser Bewertung neu? (zählt fürs Tageslimit neuer Karten)
    var wasNew: Bool
    /// Sekunden vom Zeigen bis zur Bewertung (Zeitschätzung „ca. n min“).
    var seconds: Double?
}

enum ReviewLogStore {
    static var fileURL: URL { AppStorageLocation.root.appendingPathComponent("reviews.jsonl") }

    static func append(_ entry: ReviewLogEntry, to url: URL = fileURL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard var line = try? encoder.encode(entry) else { return }
        line.append(0x0A)
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
        } else {
            try? line.write(to: url, options: .atomic)
        }
    }

    static func load(from url: URL = fileURL) -> [ReviewLogEntry] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return text.split(separator: "\n").compactMap { try? decoder.decode(ReviewLogEntry.self, from: Data($0.utf8)) }
    }
}

/// Übernimmt Karten aus den Chats in die Themen-Stapel. Karten aus dem Papierkorb werden pausiert
/// übernommen (nicht weggeworfen). Die Chat-Dateien bleiben unverändert.
enum CardMigration {
    static func collect(active: [ChatSession], archived: [ChatSession], trashed: [ChatSession]) -> [Flashcard] {
        var seen = Set<UUID>()
        var result: [Flashcard] = []
        func take(_ session: ChatSession, suspended: Bool) {
            for set in session.flashcardSets ?? [] {
                for card in set.cards where seen.insert(card.id).inserted {
                    var copy = card
                    copy.topicId = session.topicId
                    copy.sourceSessionId = session.id
                    copy.sourceTitle = session.title
                    copy.groupTitle = set.title
                    copy.createdAt = card.createdAt ?? set.createdAt
                    copy.suspended = card.suspended || suspended
                    if copy.kind == .basic, Cloze.isCloze(copy.front) { copy.kind = .cloze }
                    result.append(copy)
                }
            }
        }
        active.forEach { take($0, suspended: false) }
        archived.forEach { take($0, suspended: false) }
        trashed.forEach { take($0, suspended: true) }
        return result
    }
}
