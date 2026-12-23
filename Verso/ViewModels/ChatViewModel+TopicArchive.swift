import Foundation
import os

/// Themen archivieren, in den Papierkorb legen und wiederherstellen.
extension ChatViewModel {

    // MARK: Abfragen

    /// Archivierte Themen für die Archiv-Ansicht: Unterthemen eines archivierten Themas stehen dort
    /// mit unter ihrem Oberthema. Zuletzt archivierte zuerst.
    var archivedRootTopics: [Topic] {
        topics.filter { topic in
            topic.isArchived && !(self.topic(id: topic.parentId)?.isArchived ?? false)
        }
        .sorted { ($0.archivedAt ?? .distantPast, $1.name) > ($1.archivedAt ?? .distantPast, $0.name) }
    }

    /// Themen, deren Karten pausieren (archiviert). Die Karten selbst bleiben unverändert, damit
    /// von Hand pausierte Karten nach dem Wiederherstellen pausiert bleiben.
    var pausedTopicIds: Set<UUID> { Set(topics.filter(\.isArchived).map(\.id)) }

    /// Karten, die an Lernrunde, Zählern und Erinnerung teilnehmen.
    func withoutPausedTopics(_ list: [Flashcard]) -> [Flashcard] {
        let paused = pausedTopicIds
        guard !paused.isEmpty else { return list }
        return list.filter { card in !(card.topicId.map(paused.contains) ?? false) }
    }

    // MARK: Archivieren und wiederherstellen

    /// Archiviert ein Thema mit seinen Unterthemen; die aktiven Chats wandern ins Archiv.
    func archiveTopic(_ id: UUID, now: Date = Date()) {
        guard let root = topic(id: id), !root.isArchived else { return }
        let family = topicFamily(id).filter { !(topic(id: $0)?.isArchived ?? true) }
        let chats = sessions.filter { $0.topicId.map(family.contains) ?? false }
        for index in topics.indices where family.contains(topics[index].id) {
            topics[index].isArchived = true
            topics[index].archivedAt = now
        }
        if let index = topics.firstIndex(where: { $0.id == id }) { topics[index].archivedSessionIds = chats.map(\.id) }
        saveTopics()
        // Leere Chats wären im Archiv nur Ballast: Sie bleiben aktiv und verlieren das Thema.
        for chat in chats {
            if chat.messages.isEmpty { assignTopic(nil, toSession: chat.id, source: .auto) } else { archiveSession(id: chat.id) }
        }
        leaveTopics(family)
        refreshFlashcardIndex()
    }

    /// Holt ein archiviertes Thema zurück: Unterthemen und Chats, die mit ihm archiviert wurden,
    /// und seine Karten. Gilt als Nutzung, damit es nicht gleich wieder automatisch verschwindet.
    func restoreTopic(_ id: UUID, now: Date = Date()) {
        guard let root = topic(id: id), root.isArchived else { return }
        // Ein Unterthema ist nur mit seinem Oberthema sichtbar.
        if let parent = topic(id: root.parentId), parent.isArchived { restoreTopic(parent.id, now: now) }
        guard let current = topic(id: id), current.isArchived else { return }
        let together = topicFamily(id).filter { $0 == id || topic(id: $0)?.archivedAt == current.archivedAt }
        for index in topics.indices where together.contains(topics[index].id) && topics[index].isArchived {
            topics[index].isArchived = false
            topics[index].archivedAt = nil
            topics[index].startedAt = now
            topics[index].archivedSessionIds = nil
        }
        saveTopics()
        // Nur Chats, die noch im Archiv und noch in diesem Thema liegen.
        let chatIds = Set(current.archivedSessionIds ?? [])
        for chat in archivedSessions where chatIds.contains(chat.id) && (chat.topicId.map(together.contains) ?? false) {
            unarchiveQuietly(chat.id)
        }
        refreshFlashcardIndex()
    }

    /// Wie `unarchiveSession`, aber ohne den aktiven Chat zu wechseln.
    private func unarchiveQuietly(_ id: UUID) {
        guard let index = archivedSessions.firstIndex(where: { $0.id == id }) else { return }
        let session = archivedSessions.remove(at: index)
        sessions.append(session)
        SessionStore.shared.unarchive(session)
        reviveWorkspace(id)
    }

    /// Seitenleiste, Lernbereich und Hauptfenster zeigen kein Thema mehr, das gerade verschwunden ist.
    func leaveTopics(_ ids: Set<UUID>) {
        if case .topic(let shown) = sidebarScope, ids.contains(shown) { sidebarScope = .all }
        if case .topic(let shown) = learnScope, ids.contains(shown) { learnScope = .all }
        if case .topic(let shown) = route, ids.contains(shown) { showChat() }
    }

    // MARK: Automatisch archivieren

    /// Themen, die heute automatisch ins Archiv gehören. Angepinnte bleiben immer; Unterthemen
    /// folgen ihrem Oberthema.
    func topicsDueForArchive(now: Date = Date()) -> [Topic] {
        let activity = topicActivity()
        let day: TimeInterval = 86_400
        return activeRootTopics.filter { topic in
            guard topic.pinnedAt == nil else { return false }
            let family = topicFamily(topic.id)
            // Beim Umzug entstandene Themen haben noch keine Nutzung: Dann zählt das Anlegen.
            let lastUse = max(activity[topic.id] ?? .distantPast, topic.createdAt)
            if let exam = topics.filter({ family.contains($0.id) }).compactMap(\.examDate).max() {
                // Vor der Prüfung nie; danach nach der Frist, solange das Thema nicht mehr benutzt wird.
                guard topicArchiveAfterExamDays > 0, exam < now else {
                    return exam < now && isInactive(since: lastUse, now: now)
                }
                let start = max(exam, topic.startedAt ?? .distantPast)
                let quiet = Double(min(7, topicArchiveAfterExamDays))
                if now.timeIntervalSince(start) > Double(topicArchiveAfterExamDays) * day,
                   now.timeIntervalSince(lastUse) > quiet * day { return true }
            }
            return isInactive(since: lastUse, now: now)
        }
    }

    private func isInactive(since lastUse: Date, now: Date) -> Bool {
        topicArchiveInactiveDays > 0 && now.timeIntervalSince(lastUse) > Double(topicArchiveInactiveDays) * 86_400
    }

    /// Beim App-Start: archiviert und merkt sich die Namen für den Hinweis.
    func autoArchiveTopics(now: Date = Date()) {
        let due = topicsDueForArchive(now: now)
        guard !due.isEmpty else { return }
        for topic in due { archiveTopic(topic.id, now: now) }
        autoArchivedTopicNames = due.map(\.name)
    }

    // MARK: Papierkorb

    /// Stellt ein gelöschtes Thema wieder her: Chats und Karten, die seither kein anderes Thema
    /// bekommen haben, kommen zurück.
    func restoreTrashedTopic(_ id: UUID, now: Date = Date()) {
        guard let index = trashedTopics.firstIndex(where: { $0.id == id }) else { return }
        let entry = trashedTopics.remove(at: index)
        var restored = entry.topic
        restored.startedAt = now
        restored.isArchived = false
        restored.archivedAt = nil
        restored.archivedSessionIds = nil
        // Oberthema inzwischen weg, archiviert oder selbst Unterthema: Das Thema steht für sich.
        if let parent = topic(id: restored.parentId), parent.parentId == nil, !parent.isArchived {} else { restored.parentId = nil }
        topics.append(restored)
        if restored.parentId == nil {
            for i in topics.indices where entry.childIds.contains(topics[i].id) && topics[i].parentId == nil
                && !topics.contains(where: { $0.parentId == topics[i].id }) {
                topics[i].parentId = restored.id
            }
        }
        saveTopics()
        saveTopicTrash()

        let active = Set(entry.trashedActiveSessionIds), archived = Set(entry.trashedArchivedSessionIds)
        for session in trashedSessions where session.topicId == nil && (active.contains(session.id) || archived.contains(session.id)) {
            restoreFromTrashQuietly(session.id, toArchive: archived.contains(session.id))
        }
        let ids = Set(entry.sessionIds)
        updateSessions(where: { ids.contains($0.id) && $0.topicId == nil }) {
            $0.topicId = restored.id
            $0.topicSource = .manual
            $0.subject = restored.name
        }
        let cardIds = Set(cards.filter { $0.topicId == nil && entry.cardIds.contains($0.id) }.map(\.id))
        if !cardIds.isEmpty { moveCards(cardIds, toTopic: restored.id) }
        let paused = cardIds.intersection(entry.suspendedCardIds)
        if !paused.isEmpty { setSuspended(paused, false) }
        refreshFlashcardIndex()
    }

    private func restoreFromTrashQuietly(_ id: UUID, toArchive: Bool) {
        guard let index = trashedSessions.firstIndex(where: { $0.id == id }) else { return }
        let session = trashedSessions.remove(at: index)
        SessionStore.shared.restoreFromTrash(session)
        if toArchive {
            SessionStore.shared.archive(session)
            archivedSessions.append(session)
        } else {
            reviveWorkspace(id)
            sessions.append(session)
        }
    }

    /// Entfernt ein Thema endgültig aus dem Papierkorb. Chats und Karten sind davon nicht betroffen.
    func deleteTrashedTopicPermanently(_ id: UUID) {
        trashedTopics.removeAll { $0.id == id }
        saveTopicTrash()
    }

    func emptyTopicTrash() {
        trashedTopics = []
        saveTopicTrash()
    }

    func saveTopicTrash() { TopicTrashStore.save(trashedTopics) }
}

/// Gelöschtes Thema mit allem, was zum Wiederherstellen nötig ist.
nonisolated struct TrashedTopic: Identifiable, Codable, Equatable, Sendable {
    var topic: Topic
    var deletedAt: Date
    var childIds: [UUID] = []
    /// Alle Chats, die beim Löschen in diesem Thema lagen.
    var sessionIds: [UUID] = []
    /// Davon mit in den Papierkorb gelegt (vorher aktiv bzw. archiviert).
    var trashedActiveSessionIds: [UUID] = []
    var trashedArchivedSessionIds: [UUID] = []
    var cardIds: [UUID] = []
    /// Karten, die erst das Löschen pausiert hat.
    var suspendedCardIds: [UUID] = []

    var id: UUID { topic.id }
}

/// `topics-trash.json`: eigene Datei, damit ältere Versionen sie beim Speichern der Themen nicht verlieren.
nonisolated enum TopicTrashStore {
    static var fileURL: URL { AppStorageLocation.root.appendingPathComponent("topics-trash.json") }

    static func load(from url: URL = fileURL) -> [TrashedTopic] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([TrashedTopic].self, from: data)) ?? []
    }

    static func save(_ topics: [TrashedTopic], to url: URL = fileURL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(topics) else { return }
        do {
            try AppStorageLocation.writeAtomically(data, to: url)
        } catch {
            AppLog.persistence.error("Themen-Papierkorb konnte nicht gespeichert werden: \(error.localizedDescription)")
        }
    }
}
