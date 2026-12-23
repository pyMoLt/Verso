import XCTest
import SwiftUI
@testable import Verso

/// Startseite: Blöcke entfallen ohne Inhalt. Lernplan aus dem Chat.
@MainActor
final class StartPageTests: XCTestCase {
    private let now = Date()

    private func makeViewModel(_ topics: [Topic] = []) -> ChatViewModel {
        let vm = ChatViewModel()
        vm.sessions = []; vm.archivedSessions = []; vm.trashedSessions = []
        vm.reviewLog = []; vm.cards = []; vm.mistakes = []
        vm.dueFlashcardsCount = 0
        vm.topics = topics
        vm.createNewChat()
        return vm
    }

    private func chat(_ title: String, topic: Topic? = nil, hoursAgo: Double) -> ChatSession {
        var message = ChatMessage(role: "user", content: "Frage")
        message.timestamp = now.addingTimeInterval(-hoursAgo * 3600)
        var session = ChatSession(title: title, messages: [message])
        session.topicId = topic?.id
        return session
    }

    private func topic(_ name: String) -> Topic { Topic(name: name, color: .violet) }

    // MARK: 9d

    func testBlocksDisappearWithoutContent() {
        let content = makeViewModel().startPageContent()
        XCTAssertTrue(content.recentChats.isEmpty)
        XCTAssertFalse(content.showsToday)
        XCTAssertTrue(content.topics.isEmpty)
        XCTAssertFalse(content.hasMoreTopics)
    }

    func testShowsThreeLatestChatsAndFourLatestTopics() {
        let topics = ["A", "B", "C", "D", "E", "F"].map(topic)
        let vm = makeViewModel(topics)
        vm.sessions += [chat("alt", topic: topics[0], hoursAgo: 90), chat("neu", topic: topics[4], hoursAgo: 1),
                        chat("mittel", topic: topics[5], hoursAgo: 5), chat("ohne Thema", hoursAgo: 3), ChatSession(title: "leer")]
        let content = vm.startPageContent()
        XCTAssertEqual(content.recentChats.map(\.title), ["neu", "ohne Thema", "mittel"])
        XCTAssertEqual(content.topics.map(\.name), ["E", "F", "A", "B"], "Zuletzt genutzte zuerst, dann aufgefüllt")
        XCTAssertTrue(content.hasMoreTopics)
    }

    func testChosenTopicReplacesSelection() {
        let bio = topic("Biochemie")
        let vm = makeViewModel([bio, topic("Physik")])
        vm.chooseStartTopic(bio.id)
        XCTAssertEqual(vm.activeSession?.topicId, bio.id)
        XCTAssertTrue(vm.startPageContent().topics.isEmpty)
    }

    func testTodayPrefersDueStepAndIgnoresArchived() {
        var bio = topic("Biochemie"), physics = topic("Physik"), old = topic("Alt")
        bio.plan = StudyPlan(title: "P", steps: [PlanStep(title: "ohne Termin")])
        physics.plan = StudyPlan(title: "P", steps: [PlanStep(title: "heute", dueDate: now), PlanStep(title: "überfällig", dueDate: now.addingTimeInterval(-3 * 86_400))])
        old.plan = StudyPlan(title: "P", steps: [PlanStep(title: "archiviert", dueDate: now.addingTimeInterval(-9 * 86_400))])
        old.archivedAt = now; old.isArchived = true
        let vm = makeViewModel([bio, physics, old])
        XCTAssertEqual(vm.startPageContent().planStep?.step.title, "überfällig")
        vm.updateTopic(physics.id) { $0.plan = nil }
        XCTAssertEqual(vm.startPageContent().planStep?.step.title, "ohne Termin")
        vm.updateTopic(bio.id) { $0.plan = StudyPlan(title: "P", steps: [PlanStep(title: "später", dueDate: now.addingTimeInterval(5 * 86_400))]) }
        XCTAssertFalse(vm.startPageContent().showsToday)
    }

    func testAllTopicsOpensSidebarList() {
        let vm = makeViewModel([topic("A")])
        vm.sidebarSearchMode = .chats
        vm.showAllTopicsInSidebar()
        XCTAssertTrue(vm.sidebarShowsAllTopics)
        XCTAssertTrue(vm.focusesTopicFilter)
        XCTAssertEqual(vm.sidebarSearchMode, .topics)
    }

    // MARK: 9e

    private let list = "Hier:\n1. Überblick\n2. Bilanz\n3. Regulation"

    func testPlanChipOnlyForPlanLists() {
        XCTAssertTrue(ChatViewModel.isPlanList(list, question: "Mach mir einen Lernplan für Glykolyse"))
        XCTAssertTrue(ChatViewModel.isPlanList(list, question: "Create a study plan for me"))
        XCTAssertFalse(ChatViewModel.isPlanList(list, question: "Nenne drei Enzyme"))
        XCTAssertTrue(ChatViewModel.isPlanList("- Tag 1: Überblick\n- Tag 2: Bilanz\n- Tag 3: Test", question: "Wie lerne ich das?"))
        XCTAssertFalse(ChatViewModel.isPlanList("1. Überblick\n2. Bilanz", question: "Lernplan bitte"), "Zu kurz")
        XCTAssertFalse(ChatViewModel.isPlanList("Kein Plan.", question: "Lernplan bitte"))
    }

    func testChipUsesTheQuestionBeforeTheAnswer() throws {
        let vm = makeViewModel()
        let index = try XCTUnwrap(vm.sessions.firstIndex { $0.id == vm.activeSessionId })
        let first = ChatMessage(role: "assistant", content: list), second = ChatMessage(role: "assistant", content: list)
        vm.sessions[index].messages = [ChatMessage(role: "user", content: "Nenne Enzyme"), first,
                                       ChatMessage(role: "user", content: "Mach daraus einen Lernplan"), second]
        XCTAssertFalse(vm.suggestsPlan(for: first))
        XCTAssertTrue(vm.suggestsPlan(for: second))
    }

    func testSlashCommandOpensDialogWithThisChat() throws {
        let bio = topic("Biochemie")
        let vm = makeViewModel([bio])
        let index = try XCTUnwrap(vm.sessions.firstIndex { $0.id == vm.activeSessionId })
        vm.sessions[index].messages = [ChatMessage(role: "user", content: "Was ist Glykolyse?")]
        vm.sessions[index].topicId = bio.id
        let command = try XCTUnwrap(vm.slashCommandRegistry.commands.first { $0.id == "lernplan" })
        command.action("")
        XCTAssertEqual(vm.overlay, .studyPlan(topicId: bio.id, edit: false, chatId: vm.activeSessionId))

        // Thema dahinter: wird genommen; ein schon zugeordneter Chat bleibt in seinem Thema.
        command.action("Physik")
        let physics = try XCTUnwrap(vm.topics.first { $0.name == "Physik" })
        XCTAssertEqual(vm.overlay, .studyPlan(topicId: physics.id, edit: false, chatId: vm.activeSessionId))
        XCTAssertEqual(vm.activeSession?.topicId, bio.id)
    }

    func testEmptyChatIsNoSource() {
        let vm = makeViewModel()
        vm.openPlanDialogForChat(topicName: "Biochemie")
        XCTAssertEqual(vm.activeSession.flatMap { vm.topic(for: $0) }?.name, "Biochemie", "Leerer Chat ohne Thema kommt dazu")
        guard case .studyPlan(_, false, nil) = vm.overlay else { return XCTFail("Dialog ohne Chat-Quelle erwartet") }
    }

    func testTranscriptKeepsTheEndAndCountsAsSource() {
        let vm = makeViewModel()
        var session = ChatSession(title: "Lang")
        session.messages = [ChatMessage(role: "user", content: "ANFANG " + String(repeating: "a", count: 1_500)),
                            ChatMessage(role: "tool", content: "WERKZEUG"),
                            ChatMessage(role: "assistant", content: String(repeating: "b", count: 1_500)),
                            ChatMessage(role: "user", content: "ENDE")]
        vm.sessions.append(session)
        let short = vm.chatTranscript(sessionId: session.id, limit: 1_000)
        XCTAssertTrue(short.hasSuffix("Lernender: ENDE"))
        XCTAssertFalse(short.contains("ANFANG"))
        let full = vm.chatTranscript(sessionId: session.id, limit: 10_000)
        XCTAssertTrue(full.hasPrefix("Lernender: ANFANG"))
        XCTAssertFalse(full.contains("WERKZEUG"))

        var request = StudyPlanRequest(topicId: UUID())
        request.useDocuments = false; request.useChats = false; request.chatId = session.id
        XCTAssertEqual(request.sources, [.chats])
    }

    // MARK: Bilder

    private func demo() -> ChatViewModel {
        var topics = ["Geochemie", "Informatik", "Physiologie", "Chemie", "Physik", "Anatomie"].enumerated()
            .map { Topic(name: $1, color: TopicColor.allCases[$0 % 8]) }
        topics[2].plan = StudyPlan(title: "P", steps: [PlanStep(title: "Regulation der Glykolyse", dueDate: now)])
        let vm = makeViewModel(topics)
        vm.appLanguage = .german
        vm.sessions += [chat("Was ist der Klimawandel?", topic: topics[0], hoursAgo: 2),
                        chat("Rekursion in Python – warum läuft meine Funktion endlos und was ist der Basisfall?", topic: topics[1], hoursAgo: 26),
                        chat("Nernst-Gleichung", topic: topics[2], hoursAgo: 60), chat("Säuren", topic: topics[3], hoursAgo: 90)]
        return vm
    }

    func testStartPageSnapshot() async throws {
        let language = Loc.current
        defer { Loc.current = language }
        let full = demo(), empty = makeViewModel()
        empty.appLanguage = .german
        func page(_ vm: ChatViewModel) -> some View {
            StartPageView(viewModel: vm, onPrefill: { _ in }, onScreenshot: {}, onShowAllTopics: {})
        }
        let view = HStack(alignment: .top, spacing: 0) {
            page(full).frame(width: 680)
            VStack(spacing: 0) {
                page(full).frame(width: 420).background(Color.black).environment(\.colorScheme, .dark)
                page(empty).frame(width: 420)
            }
        }
        try await SnapshotWindow.show(view, size: NSSize(width: 1100, height: 900)) { full.dueFlashcardsCount = 21 }
    }

    func testPlanDialogSnapshot() async throws {
        let language = Loc.current
        defer { Loc.current = language }
        let vm = demo()
        let session = vm.sessions[1]
        let view = StudyPlanDialog(viewModel: vm, topicId: session.topicId!, startInEditor: false, chatId: session.id)
        try await SnapshotWindow.show(view, size: NSSize(width: 600, height: 480))
    }
}
