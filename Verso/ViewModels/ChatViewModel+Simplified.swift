import Foundation

// Schlichte Oberfläche und temporäre Chats.
extension ChatViewModel {
    var isSimplified: Bool { interfaceMode == .simplified }

    /// Das Overlay ruht in der schlichten Oberfläche; der Schalter selbst bleibt, wie er ist.
    var isOverlayAvailable: Bool { overlayEnabled && !isSimplified }

    var createsTemporaryChats: Bool { isSimplified && simplifiedChatMode == .temporary }

    /// Umgeschaltet: weg von Seiten, die es nicht mehr gibt, auch aus dem Verlauf für „Zurück“.
    func interfaceModeChanged() {
        if isSimplified {
            routeHistory.removeAll { !$0.isAvailableWhenSimplified }
            if !route.isAvailableWhenSimplified { showChat() }
            overlay = nil
            sidebarScope = .all
        }
        updateUnusedChat()
        rescheduleLearningReminder()
    }

    /// Von „Temporär“ zu „Speichern“: Der laufende Chat soll ebenfalls bleiben.
    func simplifiedChatModeChanged() {
        if simplifiedChatMode == .save {
            for chat in sessions where chat.isTemporary && !chat.messages.isEmpty { keepTemporaryChat(id: chat.id) }
        }
        updateUnusedChat()
    }

    /// Ein noch leerer Chat richtet sich nach der aktuellen Wahl.
    private func updateUnusedChat() {
        for index in sessions.indices where sessions[index].messages.isEmpty && sessions[index].isTemporary != createsTemporaryChats {
            guard sessions[index].id == activeSessionId || sessions[index].isTemporary else { continue }
            sessions[index].isTemporary = createsTemporaryChats
        }
    }

    /// „Speichern“ an einem temporären Chat: ab jetzt wie jeder andere, samt Titel und Thema.
    func keepTemporaryChat(id: UUID) {
        guard let index = sessions.firstIndex(where: { $0.id == id }), sessions[index].isTemporary else { return }
        sessions[index].isTemporary = false
        SessionStore.shared.save(sessions[index])
        if !(isStreaming && streamingSessionId == id) { runBackgroundJobsIfNeeded(sessionId: id) }
    }

    /// Verwirft temporäre Chats samt ihren Dateien. War der offene dabei, beginnt ein leerer.
    func discardTemporaryChats(where isAffected: (ChatSession) -> Bool = { _ in true }) {
        let discarded = sessions.filter { $0.isTemporary && isAffected($0) }
        guard !discarded.isEmpty else { return }
        for chat in discarded {
            if isStreaming, chat.id == activeSessionId || streamingSessionId == chat.id { cancelStreaming() }
            queuedMessages.removeAll { $0.sessionId == chat.id }
        }
        if discarded.contains(where: { $0.id == activeSessionId }) {
            if ReadAloudController.shared.sessionId == activeSessionId { ReadAloudController.shared.stop() }
            let fresh = newEmptyChat()
            sessions.insert(fresh, at: 0)
            activeSessionId = fresh.id
        }
        sessions.removeAll { chat in discarded.contains { $0.id == chat.id } }
        for chat in discarded { eraseFiles(of: chat) }
    }

    func newEmptyChat() -> ChatSession {
        var chat = ChatSession(title: "Neuer Chat")
        chat.isTemporary = createsTemporaryChats
        return chat
    }

    /// Fenster geschlossen oder per Kurzbefehl ausgeblendet.
    func mainWindowClosed() {
        guard isSimplified, sessions.contains(where: { $0.isTemporary && !$0.messages.isEmpty }) else { return }
        discardTemporaryChats()
    }

    /// Aufnahme oder Frage von außen, während kein Fenster offen war: Temporär beginnt sie immer einen neuen Chat,
    /// sonst nur, wenn der letzte schon eine Weile her ist.
    func prepareForQuickQuestion() {
        guard isSimplified, !isStreaming else { return }
        if let chat = activeSession, !chat.messages.isEmpty, createsTemporaryChats || !MenuBarController.isFresh(chat) {
            createNewChat(inTopic: nil)
        }
        showChat()
    }
}
