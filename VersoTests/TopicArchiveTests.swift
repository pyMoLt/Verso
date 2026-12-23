import XCTest
import SwiftUI
@testable import Verso

/// Themen archivieren (von Hand, automatisch), Papierkorb, Wiederherstellen, Zuordnung.
@MainActor
final class TopicArchiveTests: XCTestCase {
    private let now = Date()
    private func daysAgo(_ days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }

    private func chat(_ topic: Topic, days: Double, title: String = "Chat") -> ChatSession {
        var message = ChatMessage(role: "user", content: "Frage")
        message.timestamp = daysAgo(days)
        var session = ChatSession(title: title, messages: [message])
        session.topicId = topic.id
        session.subject = topic.name
        return session
    }

    private func card(_ topic: Topic, _ front: String, suspended: Bool = false) -> Flashcard {
        var card = Flashcard(front: front, back: "b")
        card.topicId = topic.id
        card.suspended = suspended
        card.createdAt = now
        return card
    }

    private func makeViewModel(_ topics: [Topic]) -> ChatViewModel {
        let vm = ChatViewModel()
        vm.sessions = []; vm.archivedSessions = []; vm.trashedSessions = []
        vm.reviewLog = []; vm.cards = []; vm.trashedTopics = []; vm.mistakes = []
        vm.topics = topics
        vm.topicArchiveAfterExamDays = 30
        vm.topicArchiveInactiveDays = 90
        return vm
    }

    private func topic(_ name: String, parent: Topic? = nil, created: Double = 200) -> Topic {
        Topic(name: name, parentId: parent?.id, color: .violet, createdAt: daysAgo(created))
    }

    func testArchiveMovesFamilyAndPausesCardsAndRestoreBringsBoth() {
        let bio = topic("Biochemie"), other = topic("Physik")
        let sub = topic("Enzyme", parent: bio)
        let vm = makeViewModel([bio, sub, other])
        let old = chat(bio, days: 40, title: "schon archiviert")
        vm.archivedSessions = [old]
        let a = chat(bio, days: 1), b = chat(sub, days: 2), c = chat(other, days: 0)
        vm.sessions = [a, b, c]
        vm.activeSessionId = a.id
        vm.cards = [card(bio, "1"), card(sub, "2"), card(bio, "von Hand pausiert", suspended: true), card(other, "3")]
        vm.sidebarScope = .topic(bio.id)
        vm.learnScope = .topic(bio.id)

        vm.archiveTopic(bio.id)
        XCTAssertEqual(vm.sessions.map(\.id), [c.id])
        XCTAssertEqual(vm.activeSessionId, c.id)
        XCTAssertEqual(Set(vm.archivedSessions.map(\.id)), [a.id, b.id, old.id])
        XCTAssertEqual(vm.archivedRootTopics.map(\.id), [bio.id], "Unterthema steht unter dem Oberthema")
        XCTAssertEqual(vm.activeRootTopics.map(\.id), [other.id])
        XCTAssertEqual(vm.studyQueue(.all).map(\.front), ["3"])
        XCTAssertTrue(vm.studyQueue(.topic(bio.id)).isEmpty)
        XCTAssertEqual(vm.dueCount(topic: bio.id), 0)
        XCTAssertEqual(vm.sidebarScope, .all)
        XCTAssertEqual(vm.learnScope, .all)

        vm.restoreTopic(bio.id)
        XCTAssertEqual(Set(vm.sessions.map(\.id)), [a.id, b.id, c.id], "nur die zusammen archivierten Chats kommen zurück")
        XCTAssertEqual(vm.archivedSessions.map(\.id), [old.id])
        XCTAssertEqual(vm.activeSessionId, c.id, "der aktive Chat bleibt")
        XCTAssertTrue(vm.topics.allSatisfy { !$0.isArchived })
        XCTAssertEqual(Set(vm.studyQueue(.all).map(\.front)), ["1", "2", "3"], "von Hand pausierte Karte bleibt pausiert")
        XCTAssertFalse(vm.topicsDueForArchive().contains { $0.id == bio.id })
    }

    func testRestoringSubtopicBringsItsParentBack() {
        let bio = topic("Biochemie")
        let sub = topic("Enzyme", parent: bio)
        let vm = makeViewModel([bio, sub])
        vm.archiveTopic(sub.id)
        XCTAssertFalse(vm.topic(id: bio.id)!.isArchived, "nur das Unterthema")
        vm.archiveTopic(bio.id, now: now.addingTimeInterval(60))
        vm.restoreTopic(bio.id)
        XCTAssertTrue(vm.topic(id: sub.id)!.isArchived, "vorher einzeln archiviert, bleibt archiviert")
        vm.archiveTopic(bio.id, now: now.addingTimeInterval(120))
        vm.restoreTopic(sub.id)
        XCTAssertFalse(vm.topic(id: sub.id)!.isArchived)
        XCTAssertFalse(vm.topic(id: bio.id)!.isArchived)
    }

    func testAutoArchiveAfterExam() {
        var passed = topic("Vorbei"), fresh = topic("Gerade vorbei"), coming = topic("Kommt"), used = topic("Noch benutzt")
        var pinned = topic("Angepinnt")
        passed.examDate = daysAgo(31); fresh.examDate = daysAgo(10); coming.examDate = daysAgo(-20)
        used.examDate = daysAgo(40); pinned.examDate = daysAgo(40); pinned.pinnedAt = now
        let vm = makeViewModel([passed, fresh, coming, used, pinned])
        vm.sessions = [chat(passed, days: 35), chat(fresh, days: 12), chat(used, days: 1)]
        XCTAssertEqual(vm.topicsDueForArchive(now: now).map(\.name), ["Vorbei"],
                       "vor der Prüfung nie, auch nicht wegen Inaktivität („Kommt“ ohne Chat seit 200 Tagen)")
        vm.topicArchiveAfterExamDays = 0
        XCTAssertTrue(vm.topicsDueForArchive(now: now).isEmpty)
        vm.topicArchiveAfterExamDays = 7
        XCTAssertEqual(Set(vm.topicsDueForArchive(now: now).map(\.name)), ["Vorbei", "Gerade vorbei"])
    }

    func testAutoArchiveInactiveAndNotice() {
        let idle = topic("Still"), active = topic("Aktiv"), migrated = topic("Frisch umgezogen", created: 1)
        let vm = makeViewModel([idle, active, migrated])
        vm.archivedSessions = [chat(idle, days: 95), chat(migrated, days: 300)]
        vm.sessions = [chat(active, days: 3)]
        XCTAssertEqual(vm.topicsDueForArchive(now: now).map(\.name), ["Still"],
                       "beim Umzug entstandene Themen bekommen die volle Frist")
        vm.autoArchiveTopics(now: now)
        XCTAssertEqual(vm.autoArchivedTopicNames, ["Still"])
        XCTAssertTrue(vm.topic(id: idle.id)!.isArchived)
        vm.restoreTopic(idle.id)
        XCTAssertTrue(vm.topicsDueForArchive(now: now).isEmpty, "wiederhergestellt zählt als benutzt")
        vm.topicArchiveInactiveDays = 0
        XCTAssertTrue(vm.topicsDueForArchive(now: now.addingTimeInterval(400 * 86_400)).isEmpty)
    }

    func testModelNeverAssignsArchivedTopicSilently() {
        let bio = topic("Biochemie")
        let vm = makeViewModel([bio])
        vm.archiveTopic(bio.id)
        XCTAssertTrue(vm.knownSubjects.isEmpty)
        XCTAssertTrue(vm.topicHint.contains("Archivierte Themen") && vm.topicHint.contains("Biochemie"))
        vm.createNewChat()
        let id = vm.activeSessionId
        vm.autoAssignTopics = true
        vm.applyModelTopic("biochemie", toSession: id)
        XCTAssertNil(vm.activeSession?.topicId)
        XCTAssertEqual(vm.activeSession?.suggestedTopicName, "Biochemie")
        vm.acceptSuggestedTopic(for: id)
        XCTAssertEqual(vm.activeSession?.topicId, bio.id)
        XCTAssertFalse(vm.topic(id: bio.id)!.isArchived, "Annehmen stellt das Thema wieder her")
        XCTAssertEqual(vm.topics.count, 1)
    }

    func testNewChatInArchivedTopicRestoresIt() {
        let bio = topic("Biochemie")
        let vm = makeViewModel([bio])
        vm.archiveTopic(bio.id)
        vm.createNewChat(inTopic: bio.id)
        XCTAssertFalse(vm.topic(id: bio.id)!.isArchived)
        XCTAssertEqual(vm.activeSession?.topicId, bio.id)
    }

    func testDeletedTopicComesBackWithChatsCardsAndSubtopics() throws {
        let bio = topic("Biochemie")
        let sub = topic("Enzyme", parent: bio)
        let vm = makeViewModel([bio, sub])
        let a = chat(bio, days: 1), archived = chat(bio, days: 20), moved = chat(bio, days: 2)
        vm.sessions = [a, moved]
        vm.archivedSessions = [archived]
        vm.cards = [card(bio, "1"), card(bio, "2", suspended: true)]

        vm.deleteTopic(bio.id, trashChats: false)
        XCTAssertNil(vm.topic(id: bio.id))
        XCTAssertNil(vm.topic(id: sub.id)?.parentId)
        XCTAssertEqual(vm.trashedTopics.count, 1)
        XCTAssertEqual(TopicTrashStore.load().map(\.id), [bio.id], "übersteht den Neustart")
        vm.assignTopic(sub.id, toSession: moved.id)

        vm.restoreTrashedTopic(bio.id)
        XCTAssertTrue(vm.trashedTopics.isEmpty)
        XCTAssertEqual(vm.topic(id: sub.id)?.parentId, bio.id)
        XCTAssertEqual(vm.sessions.first { $0.id == a.id }?.topicId, bio.id)
        XCTAssertEqual(vm.archivedSessions.first?.topicId, bio.id)
        XCTAssertEqual(vm.sessions.first { $0.id == moved.id }?.topicId, sub.id, "inzwischen neu zugeordnet bleibt so")
        XCTAssertEqual(vm.cards(in: .topic(bio.id)).count, 2)
        XCTAssertEqual(vm.cards.filter(\.suspended).map(\.front), ["2"])
    }

    func testDeletedTopicWithTrashedChatsRestoresThemToTheirPlace() {
        let bio = topic("Biochemie"), other = topic("Physik")
        let vm = makeViewModel([bio, other])
        let a = chat(bio, days: 1), archived = chat(bio, days: 20), c = chat(other, days: 0)
        vm.sessions = [a, c]
        vm.archivedSessions = [archived]
        vm.cards = [card(bio, "1"), card(bio, "2", suspended: true)]
        vm.deleteTopic(bio.id, trashChats: true)
        XCTAssertEqual(vm.trashedSessions.count, 2)
        XCTAssertTrue(vm.cards.allSatisfy(\.suspended))

        vm.restoreTrashedTopic(bio.id)
        XCTAssertTrue(vm.trashedSessions.isEmpty)
        XCTAssertEqual(vm.sessions.first { $0.id == a.id }?.topicId, bio.id)
        XCTAssertEqual(vm.archivedSessions.map(\.id), [archived.id])
        XCTAssertEqual(vm.cards.filter(\.suspended).map(\.front), ["2"], "nur was das Löschen pausiert hat, läuft wieder")
    }

    func testArchiveViewSnapshot() async throws {
        let bio = topic("Biochemie"), geo = topic("Geochemie"), sub = topic("Enzyme", parent: bio)
        let vm = makeViewModel([bio, geo, sub])
        vm.appLanguage = .german
        defer { vm.appLanguage = .english }
        vm.sessions = [chat(bio, days: 2, title: "Glykolyse"), chat(sub, days: 4, title: "Michaelis-Menten"), chat(geo, days: 3, title: "Klimawandel")]
        vm.cards = [card(bio, "1"), card(bio, "2")]
        vm.archiveTopic(bio.id); vm.archiveTopic(geo.id, now: now.addingTimeInterval(-86_400))
        try await SnapshotWindow.show(
            ArchiveBrowserView(viewModel: vm, mode: .archive, section: .topics, initialTopic: bio.id),
            size: NSSize(width: 980, height: 560))
    }
}
