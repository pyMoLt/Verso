import Foundation
import os

/// Ablage der Themen in `topics.json`. Fehlt die Datei, ist der Umzug aus den Fach-Etiketten noch
/// nicht gelaufen.
nonisolated enum TopicStore {
    static let schemaVersion = 1

    private struct FileFormat: Codable {
        var schemaVersion: Int
        var topics: [Topic]
    }

    static var fileURL: URL { AppStorageLocation.root.appendingPathComponent("topics.json") }

    /// Gespeicherte Themen; `nil`, wenn es noch keine Datei gibt (Umzug steht aus).
    static func load(from url: URL = fileURL) -> [Topic]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(FileFormat.self, from: data).topics
        } catch {
            // Beschädigte Datei nicht überschreiben: Kopie anlegen und mit leerer Liste weiter.
            let backup = url.deletingPathExtension().appendingPathExtension("damaged-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.copyItem(at: url, to: backup)
            AppLog.persistence.error("topics.json beschädigt – Kopie unter \(backup.lastPathComponent): \(error.localizedDescription)")
            return []
        }
    }

    static func save(_ topics: [Topic], to url: URL = fileURL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let data = try encoder.encode(FileFormat(schemaVersion: schemaVersion, topics: topics))
            try AppStorageLocation.writeAtomically(data, to: url)
        } catch {
            AppLog.persistence.error("Themen konnten nicht gespeichert werden: \(error.localizedDescription)")
        }
    }
}
