import Foundation

/// Themenliste der Seitenleiste: angepinnte und zuletzt genutzte Themen oben, alle Themen darunter,
/// Suche nach Themen.
extension ChatViewModel {

    /// Themen, die im Alltag sichtbar sind (archivierte stehen im Archiv).
    var activeRootTopics: [Topic] { rootTopics.filter { !$0.isArchived } }

    /// Letzte Nutzung je Oberthema: Chat, Lernrunde, erledigter Planschritt oder von Hand angelegt.
    /// Ein Unterthema zählt für sein Oberthema.
    func topicActivity() -> [UUID: Date] {
        var roots: [UUID: UUID] = [:]
        for topic in topics { roots[topic.id] = topic.parentId.flatMap { self.topic(id: $0)?.id } ?? topic.id }
        var latest: [UUID: Date] = [:]
        func note(_ topicId: UUID?, _ date: Date?) {
            guard let topicId, let date, let root = roots[topicId] else { return }
            if latest[root].map({ date > $0 }) ?? true { latest[root] = date }
        }
        // Leere neue Chats zählen nicht: Erst eine Nachricht ist eine Nutzung.
        for session in sessions where !session.messages.isEmpty { note(session.topicId, session.lastActivityDate) }
        for session in archivedSessions where !session.messages.isEmpty { note(session.topicId, session.lastActivityDate) }
        for entry in reviewLog { note(entry.topicId, entry.date) }
        for topic in topics {
            note(topic.id, topic.startedAt)
            for step in topic.plan?.steps ?? [] { note(topic.id, step.doneAt) }
        }
        return latest
    }

    /// Von Hand angepinnte Themen in der Reihenfolge des Anpinnens (auch Unterthemen).
    var pinnedTopics: [Topic] {
        topics.filter { $0.pinnedAt != nil && !$0.isArchived }
            .sorted { ($0.pinnedAt ?? .distantPast) < ($1.pinnedAt ?? .distantPast) }
    }

    /// Automatische Plätze: die zuletzt genutzten Oberthemen, ohne die angepinnten.
    func recentTopics(activity: [UUID: Date]) -> [Topic] {
        guard recentTopicSlots > 0 else { return [] }
        let candidates = activeRootTopics.filter { $0.pinnedAt == nil && activity[$0.id] != nil }
        return Array(sortedByUse(candidates, activity: activity).prefix(recentTopicSlots))
    }

    /// Volle Liste der Oberthemen in der gewählten Reihenfolge.
    func allTopicsSorted(activity: [UUID: Date]) -> [Topic] {
        topicSortOrder == .recent ? sortedByUse(activeRootTopics, activity: activity) : activeRootTopics
    }

    /// Neueste zuerst; ohne Nutzung ans Ende, dort A–Z.
    private func sortedByUse(_ list: [Topic], activity: [UUID: Date]) -> [Topic] {
        list.enumerated().sorted { a, b in
            let da = activity[a.element.id] ?? .distantPast, db = activity[b.element.id] ?? .distantPast
            return da != db ? da > db : a.offset < b.offset
        }.map(\.element)
    }

    /// Themen und Unterthemen, deren Name den Text enthält (Umlaute und Groß/Klein egal).
    /// Aktive zuerst, dann archivierte; je A–Z.
    func topics(matching text: String, includeArchived: Bool = true) -> [Topic] {
        let query = Topic.normalizedName(text)
        guard !query.isEmpty else { return [] }
        return topics
            .filter { (includeArchived || !$0.isArchived)
                && Topic.normalizedName($0.name).range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
            .sorted {
                $0.isArchived != $1.isArchived ? !$0.isArchived
                    : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
    }

    func toggleTopicPin(_ id: UUID) {
        updateTopic(id) { $0.pinnedAt = $0.pinnedAt == nil ? Date() : nil }
    }
}

/// Was das Suchfeld der Seitenleiste durchsucht.
enum SidebarSearchMode: Hashable, CaseIterable {
    case topics, chats

    var title: String {
        switch self {
        case .topics: L("Themen")
        case .chats: L("Chats")
        }
    }
}

/// Reihenfolge der vollen Themenliste.
nonisolated enum TopicSortOrder: String, Codable, CaseIterable, Sendable {
    case name, recent
}
