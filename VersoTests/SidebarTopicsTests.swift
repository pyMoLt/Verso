import XCTest
import SwiftUI
import AppKit
@testable import Verso

/// Themenliste der Seitenleiste: zuletzt genutzt, angepinnt, volle Liste, Suche.
@MainActor
final class SidebarTopicsTests: XCTestCase {
    private let now = Date()

    private func daysAgo(_ days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }

    private func chat(_ topic: Topic?, days: Double, title: String = "Chat") -> ChatSession {
        var message = ChatMessage(role: "user", content: "Frage")
        message.timestamp = daysAgo(days)
        var session = ChatSession(title: title, messages: [message])
        session.topicId = topic?.id
        return session
    }

    /// Leeres ViewModel ohne Daten anderer Tests.
    private func makeViewModel(topics: [Topic]) -> ChatViewModel {
        let vm = ChatViewModel()
        vm.sessions = []
        vm.archivedSessions = []
        vm.reviewLog = []
        vm.topics = topics
        vm.recentTopicSlots = 5
        vm.topicSortOrder = .name
        return vm
    }

    func testRecentTopicsCountChatsReviewsAndPlanSteps() {
        let chatTopic = Topic(name: "Chat", color: .violet)
        let archivedChat = Topic(name: "Archivierter Chat", color: .violet)
        let reviewed = Topic(name: "Gelernt", color: .ocean)
        var planned = Topic(name: "Plan", color: .teal)
        var step = PlanStep(title: "Schritt", isDone: true)
        step.doneAt = daysAgo(1)
        planned.plan = StudyPlan(title: "Plan", steps: [step])
        let unused = Topic(name: "Unbenutzt", color: .rose)
        let vm = makeViewModel(topics: [unused, archivedChat, chatTopic, planned, reviewed])
        vm.sessions = [chat(chatTopic, days: 2)]
        vm.archivedSessions = [chat(archivedChat, days: 9)]
        vm.reviewLog = [ReviewLogEntry(date: now, cardId: UUID(), topicId: reviewed.id, rating: "good", wasNew: false)]

        let recent = vm.recentTopics(activity: vm.topicActivity())
        XCTAssertEqual(recent.map(\.name), ["Gelernt", "Plan", "Chat", "Archivierter Chat"], "unbenutzte Themen belegen keinen Platz")
    }

    func testSubtopicUseCountsForItsParent() {
        let parent = Topic(name: "Biochemie", color: .violet)
        let sub = Topic(name: "Enzyme", parentId: parent.id, color: .teal)
        let other = Topic(name: "Physik", color: .ocean)
        let vm = makeViewModel(topics: [parent, sub, other])
        vm.sessions = [chat(sub, days: 0), chat(other, days: 1)]
        XCTAssertEqual(vm.recentTopics(activity: vm.topicActivity()).map(\.name), ["Biochemie", "Physik"])
    }

    func testSlotsPinsAndArchivedTopics() {
        var topics = (0..<8).map { Topic(name: "Thema \($0)", color: .violet) }
        topics[0].isArchived = true
        let vm = makeViewModel(topics: topics)
        vm.sessions = topics.enumerated().map { chat($1, days: Double($0)) }

        XCTAssertEqual(vm.recentTopics(activity: vm.topicActivity()).map(\.name), (1...5).map { "Thema \($0)" })

        vm.toggleTopicPin(topics[7].id)
        vm.toggleTopicPin(topics[1].id)
        XCTAssertEqual(vm.pinnedTopics.map(\.name), ["Thema 7", "Thema 1"], "Reihenfolge des Anpinnens")
        XCTAssertEqual(vm.recentTopics(activity: vm.topicActivity()).map(\.name), (2...6).map { "Thema \($0)" },
                       "angepinnte Themen stehen nicht doppelt und belegen keinen automatischen Platz")

        vm.recentTopicSlots = 0
        XCTAssertTrue(vm.recentTopics(activity: vm.topicActivity()).isEmpty)
        vm.toggleTopicPin(topics[7].id)
        XCTAssertEqual(vm.pinnedTopics.map(\.name), ["Thema 1"])
        XCTAssertFalse(vm.allTopicsSorted(activity: [:]).contains { $0.isArchived })
    }

    func testNewTopicAppearsOnTopButEmptyChatDoesNotCount() throws {
        let old = Topic(name: "Alt", color: .violet)
        let vm = makeViewModel(topics: [old])
        vm.sessions = [chat(old, days: 1)]
        let created = try XCTUnwrap(vm.createTopic(name: "Neu"))
        XCTAssertEqual(vm.recentTopics(activity: vm.topicActivity()).first?.id, created.id)

        let quiet = Topic(name: "Still", color: .teal)
        vm.topics = [quiet]
        var empty = ChatSession(title: "Neuer Chat")
        empty.topicId = quiet.id
        vm.sessions = [empty]
        XCTAssertNil(vm.topicActivity()[quiet.id])
    }

    func testAllTopicsSortOrder() {
        let a = Topic(name: "Anatomie", color: .violet), b = Topic(name: "Biologie", color: .teal), c = Topic(name: "Chemie", color: .rose)
        let vm = makeViewModel(topics: [c, a, b])
        vm.sessions = [chat(b, days: 0)]
        let activity = vm.topicActivity()
        XCTAssertEqual(vm.allTopicsSorted(activity: activity).map(\.name), ["Anatomie", "Biologie", "Chemie"])
        vm.topicSortOrder = .recent
        XCTAssertEqual(vm.allTopicsSorted(activity: activity).map(\.name), ["Biologie", "Anatomie", "Chemie"])
    }

    func testTopicSearchFindsSubtopicsUmlautsAndMarksArchivedLast() {
        let parent = Topic(name: "Physiologie", color: .violet)
        let sub = Topic(name: "Säure-Basen-Haushalt", parentId: parent.id, color: .teal)
        var archived = Topic(name: "Altphysik", color: .rose)
        archived.isArchived = true
        let vm = makeViewModel(topics: [archived, parent, sub])
        XCTAssertEqual(vm.topics(matching: "saure").map(\.name), ["Säure-Basen-Haushalt"])
        XCTAssertEqual(vm.topics(matching: " PHYSI ").map(\.name), ["Physiologie", "Altphysik"])
        XCTAssertEqual(vm.topics(matching: "physi", includeArchived: false).map(\.name), ["Physiologie"])
        XCTAssertTrue(vm.topics(matching: "  ").isEmpty)
    }

    func testTopicsFromOlderVersionsStillLoadAndPinSurvives() throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let old = #"{"id":"11111111-1111-1111-1111-111111111111","name":"Alt","color":"violet","newCardsPerDay":20,"createdAt":"2026-12-01T10:00:00Z","isArchived":false}"#
        var topic = try decoder.decode(Topic.self, from: Data(old.utf8))
        XCTAssertNil(topic.pinnedAt)
        XCTAssertNil(topic.startedAt)

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("topics-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        topic.pinnedAt = Date(timeIntervalSince1970: 1_700_000_000)
        TopicStore.save([topic], to: url)
        XCTAssertEqual(TopicStore.load(from: url)?.first?.pinnedAt, topic.pinnedAt)
    }

    func testSettingsKeepSlotsAndSortOrder() throws {
        var settings = try JSONDecoder().decode(PersistedSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(settings.recentTopicSlots, 5)
        settings.recentTopicSlots = 3
        settings.topicSortOrder = .recent
        let decoded = try JSONDecoder().decode(PersistedSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded.recentTopicSlots, 3)
        XCTAssertEqual(decoded.topicSortOrder, .recent)
        let old = try JSONDecoder().decode(PersistedSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(old.recentTopicSlots, 5)
        XCTAssertEqual(old.topicSortOrder, .name)
    }

    // MARK: Bildschirmbild (nur mit TEST_RUNNER_VERSO_SNAPSHOT_DIR, siehe ChatPolishTests)

    /// Vier Seitenleisten nebeneinander: Übersicht, alle Themen, Suche Themen, Suche Chats (dunkel).
    func testSidebarSnapshotWindow() async throws {
        guard let dir = ProcessInfo.processInfo.environment["VERSO_SNAPSHOT_DIR"] else {
            throw XCTSkip("VERSO_SNAPSHOT_DIR nicht gesetzt")
        }
        let language = Loc.current
        defer { Loc.current = language }
        func demo(expanded: Bool = false) -> ChatViewModel {
            let names = ["Biochemie", "Informatik", "Physik", "Physiologie", "Geochemie", "Anatomie", "Botanik", "Chemie",
                         "Genetik", "Mathematik", "Ökologie", "Pharmakologie", "Statistik", "Zoologie"]
            var topics = names.enumerated().map { Topic(name: $1, color: TopicColor.allCases[$0 % 8]) }
            topics[0].pinnedAt = daysAgo(3)
            topics.append(Topic(name: "Enzyme", parentId: topics[0].id, color: .teal))
            var archived = Topic(name: "Biophysik", color: .rose)
            archived.isArchived = true
            topics.append(archived)
            let vm = makeViewModel(topics: topics)
            vm.sessions = [chat(topics[4], days: 0, title: "Was ist der Klimawandel?"), chat(topics[1], days: 0.01, title: "Rekursion in Python"),
                           chat(topics[2], days: 1, title: "Zentripetalkraft"), chat(topics[3], days: 2, title: "Nernst-Gleichung"),
                           chat(topics[5], days: 4, title: "Plexus brachialis"), chat(nil, days: 5, title: "Einkaufsliste")]
            vm.activeSessionId = vm.sessions[0].id
            vm.sidebarShowsAllTopics = expanded
            vm.appLanguage = .german
            return vm
        }
        let models = [demo(), demo(expanded: true), demo(), demo()]
        models[1].toggleTopicPin(models[1].topics[14].id)
        models[3].sidebarSearchMode = .chats
        let content = HStack(spacing: 12) {
            SidebarView(viewModel: models[0]).frame(width: 260)
            SidebarView(viewModel: models[1]).frame(width: 260)
            SidebarView(viewModel: models[2], initialSearch: "physi").frame(width: 260)
            SidebarView(viewModel: models[3], initialSearch: "frage").frame(width: 260).environment(\.colorScheme, .dark)
        }
        .padding(12)
        let window = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 1120, height: 780),
                              styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: content)
        window.orderFrontRegardless()
        defer { window.close() }
        try await Task.sleep(nanoseconds: 1_500_000_000)
        // Erst jetzt: Der Karten-Index setzt die Zähler beim Start zurück.
        for vm in models {
            vm.dueCountsByTopic = Dictionary(uniqueKeysWithValues: vm.topics.prefix(4).enumerated().map { ($1.id, [6, 9, 3, 12][$0]) })
        }
        try await Task.sleep(nanoseconds: 1_500_000_000)
        try "\(window.windowNumber)".write(toFile: dir + "/window-id", atomically: true, encoding: .utf8)
        let captured = dir + "/captured"
        let deadline = Date().addingTimeInterval(60)
        while !FileManager.default.fileExists(atPath: captured), Date() < deadline {
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: captured))
    }
}
