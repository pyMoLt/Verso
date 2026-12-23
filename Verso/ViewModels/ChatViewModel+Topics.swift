import Foundation
import os

/// Themen: Laden und Umzug, Anlegen/Ändern/Löschen, Zuordnung von Chats.
extension ChatViewModel {

    // MARK: Laden und Umzug

    /// Lädt `topics.json`; fehlt sie, laufen Sicherung und Umzug aus Fach-Etiketten und
    /// Archiv-Ordnern (einmalig, danach gibt es die Datei).
    func loadOrMigrateTopics() {
        if let stored = TopicStore.load() {
            topics = stored
            return
        }
        TopicMigration.backup(root: AppStorageLocation.root)
        var active = sessions, archived = archivedSessions, trashed = trashedSessions
        let created = TopicMigration.migrate(active: &active, archived: &archived, trashed: &trashed,
                                             customFolders: customArchiveFolders)
        for (old, new) in zip(sessions, active) where old.topicId != new.topicId { SessionStore.shared.save(new) }
        for (old, new) in zip(archivedSessions, archived) where old.topicId != new.topicId { SessionStore.shared.save(new, archived: true) }
        for (old, new) in zip(trashedSessions, trashed) where old.topicId != new.topicId { SessionStore.shared.saveTrashedSession(new) }
        sessions = active
        archivedSessions = archived
        trashedSessions = trashed
        topics = created
        TopicStore.save(created)
        if !created.isEmpty { topicMigrationNotice = created.count }
        AppLog.persistence.notice("Themen-Umzug: \(created.count) Themen angelegt")
    }

    // MARK: Abfragen

    func topic(id: UUID?) -> Topic? {
        guard let id else { return nil }
        return topics.first { $0.id == id }
    }

    func topic(for session: ChatSession) -> Topic? { topic(id: session.topicId) }

    /// Oberste Ebene, alphabetisch.
    var rootTopics: [Topic] {
        topics.filter { $0.parentId == nil || topic(id: $0.parentId) == nil }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func subtopics(of id: UUID) -> [Topic] {
        topics.filter { $0.parentId == id }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Thema und seine Unterthemen.
    func topicFamily(_ id: UUID) -> Set<UUID> {
        Set([id] + subtopics(of: id).map(\.id))
    }

    /// Chats eines Themas (mit Unterthemen); `nil` = ohne Thema. Neueste zuerst, angeheftete oben.
    func sessions(inTopic id: UUID?, includeSubtopics: Bool = true, archived: Bool = false) -> [ChatSession] {
        let pool = archived ? archivedSessions : sessions
        let family: Set<UUID>? = id.map { includeSubtopics ? topicFamily($0) : [$0] }
        return pool.filter { session in
            if let family { return session.topicId.map(family.contains) ?? false }
            return session.topicId == nil || topic(id: session.topicId) == nil
        }
        .sorted {
            let p0 = $0.isPinned ?? false, p1 = $1.isPinned ?? false
            return p0 != p1 ? p0 : $0.lastActivityDate > $1.lastActivityDate
        }
    }

    /// Fällige Karten eines Themas (mit Unterthemen).
    func dueCount(topic id: UUID?) -> Int {
        guard let id else { return dueCountsByTopic[nil] ?? 0 }
        return topicFamily(id).reduce(0) { $0 + (dueCountsByTopic[$1] ?? 0) }
    }

    // MARK: Anlegen und Ändern

    @discardableResult
    func createTopic(name: String, parentId: UUID? = nil) -> Topic? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let existing = topics.first(where: { Topic.normalizedName($0.name) == Topic.normalizedName(trimmed) }) {
            // Der Nutzer will dieses Thema benutzen: aus dem Archiv holen statt es unsichtbar zu lassen.
            if existing.isArchived { restoreTopic(existing.id) }
            return topic(id: existing.id)
        }
        // Nur eine Ebene: Unterthema eines Unterthemas hängt am Oberthema.
        let parent = topic(id: parentId).map { $0.parentId ?? $0.id }
        var topic = Topic(name: trimmed, parentId: parent, color: TopicColor.next(after: topics.map(\.color)))
        topic.startedAt = topic.createdAt
        topics.append(topic)
        saveTopics()
        return topic
    }

    func updateTopic(_ id: UUID, _ change: (inout Topic) -> Void) {
        guard let index = topics.firstIndex(where: { $0.id == id }) else { return }
        let oldName = topics[index].name
        change(&topics[index])
        saveTopics()
        // Fach-Etikett der Chats folgt dem neuen Namen (ältere Filter lesen es noch).
        if topics[index].name != oldName {
            let name = topics[index].name
            updateSessions(where: { $0.topicId == id }) { $0.subject = name }
        }
    }

    func renameTopic(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        updateTopic(id) { $0.name = trimmed }
    }

    /// Legt ein Thema in den Papierkorb. Chats (und damit ihre Karten) wandern nach „Ohne Thema“
    /// oder mit in den Papierkorb; Unterthemen werden zu eigenständigen Themen.
    func deleteTopic(_ id: UUID, trashChats: Bool) {
        guard let removed = topic(id: id) else { return }
        let family: Set<UUID> = [id]
        var entry = TrashedTopic(topic: removed, deletedAt: Date(), childIds: subtopics(of: id).map(\.id))
        entry.sessionIds = (sessions + archivedSessions + trashedSessions).filter { $0.topicId == id }.map(\.id)
        if trashChats {
            entry.trashedActiveSessionIds = sessions.filter { $0.topicId == id }.map(\.id)
            entry.trashedArchivedSessionIds = archivedSessions.filter { $0.topicId == id }.map(\.id)
        }
        if trashChats {
            for session in sessions where session.topicId.map(family.contains) ?? false { trashSession(id: session.id) }
            for session in archivedSessions where session.topicId.map(family.contains) ?? false { trashArchivedSession(id: session.id) }
        }
        updateSessions(where: { $0.topicId.map(family.contains) ?? false }) {
            $0.topicId = nil
            $0.topicSource = nil
            $0.subject = nil
        }
        // Karten bleiben erhalten: nach „Ohne Thema“, beim Wegwerfen der Chats pausiert.
        let topicCards = Set(cards.filter { $0.topicId == id }.map(\.id))
        entry.cardIds = Array(topicCards)
        if trashChats { entry.suspendedCardIds = cards.filter { $0.topicId == id && !$0.suspended }.map(\.id) }
        moveCards(topicCards, toTopic: nil)
        if trashChats { setSuspended(topicCards, true) }
        for index in topics.indices where topics[index].parentId == id { topics[index].parentId = nil }
        topics.removeAll { $0.id == id }
        saveTopics()
        trashedTopics.insert(entry, at: 0)
        saveTopicTrash()
        leaveTopics([id])
    }

    /// Legt `source` mit `target` zusammen: alle Chats wandern, das Quell-Thema verschwindet.
    func mergeTopic(_ source: UUID, into target: UUID) {
        guard source != target, let targetTopic = topic(id: target) else { return }
        updateSessions(where: { $0.topicId == source }) {
            $0.topicId = target
            $0.subject = targetTopic.name
        }
        moveCards(Set(cards.filter { $0.topicId == source }.map(\.id)), toTopic: target)
        for index in topics.indices where topics[index].parentId == source { topics[index].parentId = target }
        topics.removeAll { $0.id == source }
        saveTopics()
    }

    func saveTopics() { TopicStore.save(topics) }

    // MARK: Chats zuordnen

    /// Ordnet einen Chat einem Thema zu (`nil` = ohne Thema). Ein Vorschlag wird dabei verworfen.
    func assignTopic(_ topicId: UUID?, toSession sessionId: UUID, source: TopicSource = .manual) {
        let name = topic(id: topicId)?.name
        // Karten, die noch im alten Thema des Chats liegen, ziehen mit.
        let oldTopic = (sessions + archivedSessions + trashedSessions).first { $0.id == sessionId }?.topicId
        moveCardsOfSession(sessionId, from: oldTopic, to: topicId)
        updateSessions(where: { $0.id == sessionId }) {
            $0.topicId = topicId
            $0.topicSource = topicId == nil ? (source == .manual ? .manual : nil) : source
            $0.subject = name
            $0.subjectSetByUser = source == .manual
            $0.suggestedTopicName = nil
        }
    }

    /// Nimmt den Vorschlag des Modells an: Thema anlegen (oder vorhandenes nehmen) und zuordnen.
    func acceptSuggestedTopic(for sessionId: UUID) {
        guard let session = (sessions + archivedSessions).first(where: { $0.id == sessionId }),
              let name = session.suggestedTopicName,
              let topic = createTopic(name: name) else { return }
        assignTopic(topic.id, toSession: sessionId, source: .manual)
    }

    func dismissSuggestedTopic(for sessionId: UUID) {
        updateSessions(where: { $0.id == sessionId }) { $0.suggestedTopicName = nil }
    }

    /// Neuer Chat dort, wo die Seitenleiste steht: in einem geöffneten Thema fest in diesem
    /// Thema, sonst mit automatischer Zuordnung (Knopf „Neuer Chat“, ⌘N, Kurzbefehl).
    func createNewChatHere() {
        if case .topic(let id) = sidebarScope, topic(id: id) != nil {
            createNewChat(inTopic: id)
        } else {
            createNewChat(inTopic: nil)
        }
    }

    /// Neuer Chat, optional fest in einem Thema (z. B. „Chat hier“ auf der Themenseite).
    /// Ein archiviertes Thema kommt dabei aus dem Archiv zurück.
    func createNewChat(inTopic topicId: UUID?) {
        if let topicId, topic(id: topicId)?.isArchived == true { restoreTopic(topicId) }
        startEmptyChat(topicId: topicId)
        if let topicId, let index = sessions.firstIndex(where: { $0.id == activeSessionId }) {
            sessions[index].topicId = topicId
            sessions[index].topicSource = .manual
            sessions[index].subject = topic(id: topicId)?.name
            sessions[index].subjectSetByUser = true
        }
        showChat()
    }

    /// Ergebnis des Titel-Durchgangs übernehmen: bekanntes Thema → still zuordnen, neues → nur
    /// vorschlagen. Eine manuelle Wahl bleibt immer stehen.
    func applyModelTopic(_ name: String, toSession sessionId: UUID) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard autoAssignTopics, !trimmed.isEmpty,
              let session = sessions.first(where: { $0.id == sessionId }),
              session.topicSource != .manual else { return }
        if let match = topics.first(where: { Topic.normalizedName($0.name) == Topic.normalizedName(trimmed) }) {
            guard session.topicId != match.id else { return }
            // Archivierte Themen ordnet Verso nicht still zu: Der Chip fragt, ob es zurückkommen soll.
            if match.isArchived {
                if session.topicId == nil { updateSessions(where: { $0.id == sessionId }) { $0.suggestedTopicName = match.name } }
                return
            }
            assignTopic(match.id, toSession: sessionId, source: .auto)
        } else if session.topicId == nil {
            updateSessions(where: { $0.id == sessionId }) { $0.suggestedTopicName = String(trimmed.prefix(40)) }
        }
    }

    // MARK: Hilfen

    /// Ändert Chats in allen drei Ablagen und speichert sie dort, wo sie liegen.
    func updateSessions(where predicate: (ChatSession) -> Bool, _ change: (inout ChatSession) -> Void) {
        for index in sessions.indices where predicate(sessions[index]) {
            change(&sessions[index])
            SessionStore.shared.save(sessions[index])
        }
        for index in archivedSessions.indices where predicate(archivedSessions[index]) {
            change(&archivedSessions[index])
            SessionStore.shared.save(archivedSessions[index], archived: true)
        }
        for index in trashedSessions.indices where predicate(trashedSessions[index]) {
            change(&trashedSessions[index])
            SessionStore.shared.saveTrashedSession(trashedSessions[index])
        }
    }
}

/// Stand der Seitenleiste: Themen und alle Chats, oder ein Thema geöffnet wie ein Ordner.
enum SidebarScope: Equatable {
    case all
    case topic(UUID)
    case noTopic
}
