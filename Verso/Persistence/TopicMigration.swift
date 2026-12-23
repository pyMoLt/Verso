import Foundation
import os

/// Übernahme aus älteren Fassungen: Fach-Etiketten und Archiv-Ordner werden zu Themen, alle Chats
/// (aktiv, archiviert, Papierkorb) bekommen ihre `topicId`. Gleiche Namen (Groß/Klein,
/// Leerzeichen) werden zusammengelegt; angezeigt wird die häufigste Schreibweise.
enum TopicMigration {
    /// Baut die Themen und ordnet die Chats zu. Chats mit schon gesetzter `topicId` bleiben unberührt.
    static func migrate(active: inout [ChatSession], archived: inout [ChatSession], trashed: inout [ChatSession],
                        customFolders: [String] = []) -> [Topic] {
        // 1. Namen sammeln (mit Häufigkeit je Schreibweise).
        var spellings: [String: [String: Int]] = [:]
        var order: [String] = []
        func note(_ raw: String?, weight: Int = 1) {
            guard let raw else { return }
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = Topic.normalizedName(name)
            guard !key.isEmpty else { return }
            if spellings[key] == nil { order.append(key) }
            spellings[key, default: [:]][name, default: 0] += weight
        }
        for session in active + archived + trashed where session.topicId == nil {
            note(session.subject)
            note(session.archiveFolder)
        }
        for folder in customFolders { note(folder, weight: 0) }

        // 2. Themen anlegen, häufigste zuerst.
        func total(_ key: String) -> Int { spellings[key]?.values.reduce(0, +) ?? 0 }
        let keys = order.sorted { total($0) == total($1) ? order.firstIndex(of: $0)! < order.firstIndex(of: $1)! : total($0) > total($1) }
        var topics: [Topic] = []
        var byKey: [String: Topic] = [:]
        for key in keys {
            let names = spellings[key] ?? [:]
            let display = names.max { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }?.key ?? key
            let topic = Topic(name: display, color: TopicColor.next(after: topics.map(\.color)))
            topics.append(topic)
            byKey[key] = topic
        }

        // 3. Chats zuordnen. Etikett vor Ordner.
        func assign(_ session: inout ChatSession) {
            guard session.topicId == nil else { return }
            if let subject = session.subject, let topic = byKey[Topic.normalizedName(subject)] {
                session.topicId = topic.id
                session.topicSource = session.subjectSetByUser == true ? .manual : .auto
                session.subject = topic.name
            } else if let folder = session.archiveFolder, let topic = byKey[Topic.normalizedName(folder)] {
                session.topicId = topic.id
                session.topicSource = .manual
                session.subject = topic.name
            }
        }
        for index in active.indices { assign(&active[index]) }
        for index in archived.indices { assign(&archived[index]) }
        for index in trashed.indices { assign(&trashed[index]) }
        return topics
    }

    /// Sicherung vor dem Umzug: Chats, Fehlerprotokoll und Einstellungen nach
    /// `Backups/vor-5.0-<Datum>/` kopieren (nur einmal je Tag).
    @discardableResult
    static func backup(root: URL, now: Date = Date(), fileManager fm: FileManager = .default) -> URL? {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let target = root.appendingPathComponent("Backups/vor-5.0-\(formatter.string(from: now))", isDirectory: true)
        guard !fm.fileExists(atPath: target.path) else { return target }
        do {
            try fm.createDirectory(at: target, withIntermediateDirectories: true)
            for name in ["sessions", "archive", "trash", "mistakes.json", "settings.json"] {
                let source = root.appendingPathComponent(name)
                if fm.fileExists(atPath: source.path) {
                    try fm.copyItem(at: source, to: target.appendingPathComponent(name))
                }
            }
            return target
        } catch {
            AppLog.persistence.error("Sicherung vor dem Themen-Umzug fehlgeschlagen: \(error.localizedDescription)")
            return nil
        }
    }
}
