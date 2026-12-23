import Foundation

/// Inhalt der Startseite. Leere Blöcke zeigt die Ansicht nicht.
struct StartPageContent {
    /// „Weiter, wo du warst“: die letzten Chats mit Nachrichten.
    var recentChats: [ChatSession] = []
    var dueCards = 0
    /// Nächster Lernplan-Schritt für heute.
    var planStep: (topic: Topic, step: PlanStep)?
    /// Die zuletzt genutzten Themen zur Auswahl.
    var topics: [Topic] = []
    var hasMoreTopics = false

    var showsToday: Bool { dueCards > 0 || planStep != nil }
}

extension ChatViewModel {
    static var startPageChats: Int { Tuning.current.startPageChats }
    static var startPageTopics: Int { Tuning.current.startPageTopics }

    func startPageContent() -> StartPageContent {
        let current = activeSessionId
        var content = StartPageContent()
        content.recentChats = Array(sessions
            .filter { $0.id != current && !$0.messages.isEmpty }
            .sorted { $0.lastActivityDate > $1.lastActivityDate }
            .prefix(Self.startPageChats))
        content.dueCards = dueFlashcardsCount
        content.planStep = nextPlanStep()
        // Schon zugeordnet: Die Auswahl entfällt, die Startseite nennt das Thema.
        if activeSession.flatMap({ topic(for: $0) }) == nil {
            let activity = topicActivity()
            let used = activeRootTopics.filter { activity[$0.id] != nil }
                .sorted { (activity[$0.id] ?? .distantPast) > (activity[$1.id] ?? .distantPast) }
            let unused = activeRootTopics.filter { activity[$0.id] == nil }
            content.topics = Array((used + unused).prefix(Self.startPageTopics))
            content.hasMoreTopics = activeRootTopics.count > content.topics.count
        }
        return content
    }

    /// Zuerst heute fällige Schritte (älteste zuerst), sonst der nächste Schritt eines Plans ohne Termine.
    private func nextPlanStep() -> (topic: Topic, step: PlanStep)? {
        if let due = planStepsDueToday().min(by: { ($0.step.dueDate ?? .distantFuture) < ($1.step.dueDate ?? .distantFuture) }) {
            return due
        }
        for topic in topics where !topic.isArchived {
            if let step = topic.plan?.nextStep, step.dueDate == nil { return (topic, step) }
        }
        return nil
    }

    /// Thema auf der Startseite gewählt: Der leere Chat gehört dazu, ohne Chat entsteht einer.
    func chooseStartTopic(_ topicId: UUID) {
        if let session = activeSession { assignTopic(topicId, toSession: session.id) } else { createNewChat(inTopic: topicId) }
    }

    /// „Alle Themen …“: volle Liste in der Seitenleiste, Eingabe im Filter.
    func showAllTopicsInSidebar() {
        sidebarSearchMode = .topics
        sidebarShowsAllTopics = true
        focusesTopicFilter = true
    }
}
