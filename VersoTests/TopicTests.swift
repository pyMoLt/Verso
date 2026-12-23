import XCTest
@testable import Verso

/// Themen: Umzug aus Fach-Etiketten und Archiv-Ordnern, Zuordnung von Chats.
@MainActor
final class TopicTests: XCTestCase {

    private func chat(_ title: String, subject: String? = nil, folder: String? = nil, byUser: Bool = false) -> ChatSession {
        var session = ChatSession(title: title, archiveFolder: folder)
        session.subject = subject
        session.subjectSetByUser = byUser ? true : nil
        return session
    }

    // MARK: Umzug M2

    func testMigrationMergesSpellingsAndAssignsAllChats() {
        var active = [chat("A", subject: "Biochemie"), chat("B", subject: "biochemie "), chat("C", subject: "Biochemie", byUser: true), chat("D")]
        var archived = [chat("E", folder: "Semester 3"), chat("F", subject: "Physiologie", folder: "Semester 3")]
        var trashed = [chat("G", subject: "Physiologie")]

        let topics = TopicMigration.migrate(active: &active, archived: &archived, trashed: &trashed, customFolders: ["Leer"])

        // Biochemie 3×, Semester 3 und Physiologie je 2× (bei Gleichstand zählt das erste Vorkommen),
        // der leere Ordner zuletzt.
        XCTAssertEqual(topics.map(\.name), ["Biochemie", "Semester 3", "Physiologie", "Leer"],
                       "häufigste zuerst, gleiche Schreibweisen zusammengelegt")
        let byName = Dictionary(uniqueKeysWithValues: topics.map { ($0.name, $0.id) })
        XCTAssertEqual(active.prefix(3).map(\.topicId), Array(repeating: byName["Biochemie"], count: 3))
        XCTAssertEqual(active[1].subject, "Biochemie", "Etikett übernimmt die Schreibweise des Themas")
        XCTAssertEqual(active[0].topicSource, .auto)
        XCTAssertEqual(active[2].topicSource, .manual, "selbst gesetztes Fach bleibt manuell")
        XCTAssertNil(active[3].topicId, "ohne Etikett bleibt der Chat ohne Thema")
        XCTAssertEqual(archived[0].topicId, byName["Semester 3"])
        XCTAssertEqual(archived[0].topicSource, .manual, "Ordner war eine Entscheidung des Nutzers")
        XCTAssertEqual(archived[1].topicId, byName["Physiologie"], "Etikett vor Ordner")
        XCTAssertEqual(trashed[0].topicId, byName["Physiologie"], "auch Chats im Papierkorb behalten ihr Thema")
        XCTAssertEqual(Set(topics.map(\.color)).count, topics.count, "neue Themen bekommen verschiedene Farben")
    }

    func testMigrationIsIdempotent() {
        var active = [chat("A", subject: "Biochemie")]
        var archived: [ChatSession] = [], trashed: [ChatSession] = []
        _ = TopicMigration.migrate(active: &active, archived: &archived, trashed: &trashed)
        let second = TopicMigration.migrate(active: &active, archived: &archived, trashed: &trashed)
        XCTAssertTrue(second.isEmpty, "bereits zugeordnete Chats erzeugen keine weiteren Themen")
    }

    func testBackupCopiesOnceAndKeepsOriginals() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TopicBackup-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("sessions"), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: root.appendingPathComponent("sessions/a.json"))
        try Data("{}".utf8).write(to: root.appendingPathComponent("settings.json"))

        let target = try XCTUnwrap(TopicMigration.backup(root: root))
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.appendingPathComponent("sessions/a.json").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.appendingPathComponent("settings.json").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("sessions/a.json").path))

        try Data("geändert".utf8).write(to: root.appendingPathComponent("settings.json"))
        _ = TopicMigration.backup(root: root)
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("settings.json"), encoding: .utf8), "{}",
                       "eine Sicherung pro Tag wird nicht überschrieben")
    }

    func testTopicFileRoundTrip() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("topics-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertNil(TopicStore.load(from: url), "ohne Datei steht der Umzug noch aus")
        // Ganze Sekunden: ISO-8601 speichert keine Sekundenbruchteile.
        var topic = Topic(name: "Biochemie", color: .teal, createdAt: Date(timeIntervalSince1970: 1_790_000_000))
        topic.examDate = Date(timeIntervalSince1970: 1_800_000_000)
        TopicStore.save([topic], to: url)
        XCTAssertEqual(TopicStore.load(from: url), [topic])
    }

    // MARK: Zuordnung im ViewModel

    func testCreateAssignMergeAndDelete() {
        let vm = ChatViewModel()
        vm.topics = []
        let session = vm.sessions[0]

        let bio = try! XCTUnwrap(vm.createTopic(name: "Biochemie"))
        XCTAssertEqual(vm.createTopic(name: "  biochemie ")?.id, bio.id, "gleicher Name legt kein zweites Thema an")
        let sub = try! XCTUnwrap(vm.createTopic(name: "Glykolyse", parentId: bio.id))
        let deeper = try! XCTUnwrap(vm.createTopic(name: "Pyruvatkinase", parentId: sub.id))
        XCTAssertEqual(deeper.parentId, bio.id, "höchstens zwei Ebenen")

        vm.assignTopic(sub.id, toSession: session.id)
        XCTAssertEqual(vm.sessions[0].topicId, sub.id)
        XCTAssertEqual(vm.sessions[0].subject, "Glykolyse")
        XCTAssertEqual(vm.sessions(inTopic: bio.id).map(\.id), [session.id], "Thema zeigt Chats der Unterthemen")
        XCTAssertTrue(vm.sessions(inTopic: bio.id, includeSubtopics: false).isEmpty)

        vm.mergeTopic(sub.id, into: bio.id)
        XCTAssertEqual(vm.sessions[0].topicId, bio.id)
        XCTAssertNil(vm.topic(id: sub.id))

        vm.deleteTopic(bio.id, trashChats: false)
        XCTAssertNil(vm.sessions[0].topicId, "Chat wandert nach „Ohne Thema“")
        XCTAssertNil(vm.sessions[0].subject)
        XCTAssertEqual(vm.topic(id: deeper.id)?.parentId, nil, "Unterthemen werden eigenständig")
    }

    func testModelAssignmentRespectsManualChoiceAndSuggestsNewTopics() {
        let vm = ChatViewModel()
        vm.topics = []
        let id = vm.sessions[0].id
        let physio = try! XCTUnwrap(vm.createTopic(name: "Physiologie"))

        vm.applyModelTopic("physiologie", toSession: id)
        XCTAssertEqual(vm.sessions[0].topicId, physio.id)
        XCTAssertEqual(vm.sessions[0].topicSource, .auto)

        vm.assignTopic(nil, toSession: id)
        vm.applyModelTopic("Physiologie", toSession: id)
        XCTAssertNil(vm.sessions[0].topicId, "„Ohne Thema“ von Hand gewählt bleibt stehen")

        vm.createNewChat()
        let fresh = vm.activeSessionId
        vm.applyModelTopic("Enzymkinetik", toSession: fresh)
        let freshSession = try! XCTUnwrap(vm.sessions.first { $0.id == fresh })
        XCTAssertNil(freshSession.topicId, "neues Thema wird nur vorgeschlagen")
        XCTAssertEqual(freshSession.suggestedTopicName, "Enzymkinetik")

        vm.acceptSuggestedTopic(for: fresh)
        let accepted = try! XCTUnwrap(vm.sessions.first { $0.id == fresh })
        XCTAssertEqual(vm.topic(for: accepted)?.name, "Enzymkinetik")
        XCTAssertNil(accepted.suggestedTopicName)
        XCTAssertEqual(accepted.topicSource, .manual)
    }

    /// ⌘N mehrmals: ein leerer Chat je Thema genügt; benutzte und angepinnte Chats bleiben.
    func testNewChatReusesUnusedEmptyChat() throws {
        let vm = ChatViewModel()
        vm.topics = []
        let bio = try XCTUnwrap(vm.createTopic(name: "Biochemie"))
        vm.createNewChat()
        let first = vm.activeSessionId
        let count = vm.sessions.count
        vm.createNewChat()
        XCTAssertEqual(vm.activeSessionId, first)
        XCTAssertEqual(vm.sessions.count, count)

        vm.createNewChat(inTopic: bio.id)
        XCTAssertNotEqual(vm.activeSessionId, first, "anderes Thema, eigener Chat")
        let inTopic = vm.activeSessionId
        vm.createNewChat(inTopic: bio.id)
        XCTAssertEqual(vm.activeSessionId, inTopic)
        XCTAssertEqual(vm.activeSession?.topicSource, .manual)

        let index = try XCTUnwrap(vm.sessions.firstIndex { $0.id == first })
        vm.sessions[index].messages = [ChatMessage(role: "user", content: "Frage")]
        vm.createNewChat()
        XCTAssertNotEqual(vm.activeSessionId, first, "Chat mit Inhalt wird nie wiederverwendet")
    }

    /// Seitenleiste: „Neuer Chat“ landet im geöffneten Thema.
    func testNewChatHereFollowsSidebarScope() {
        let vm = ChatViewModel()
        vm.topics = []
        let bio = try! XCTUnwrap(vm.createTopic(name: "Biochemie"))

        vm.sidebarScope = .topic(bio.id)
        vm.createNewChatHere()
        let inTopic = try! XCTUnwrap(vm.activeSession)
        XCTAssertEqual(inTopic.topicId, bio.id, "geöffnetes Thema wird übernommen")
        XCTAssertEqual(inTopic.topicSource, .manual, "automatische Zuordnung überschreibt die Wahl nicht")
        XCTAssertTrue(vm.route.isChat)

        vm.sidebarScope = .all
        vm.createNewChatHere()
        XCTAssertNil(vm.activeSession?.topicId, "in „Alle“ ordnet das Modell später zu")

        vm.sidebarScope = .topic(UUID())
        vm.createNewChatHere()
        XCTAssertNil(vm.activeSession?.topicId, "gelöschtes Thema fällt auf automatische Zuordnung zurück")
    }

    func testNextColorPrefersUnused() {
        XCTAssertEqual(TopicColor.next(after: []), .violet)
        XCTAssertEqual(TopicColor.next(after: [.violet]), .indigo)
        XCTAssertEqual(TopicColor.next(after: TopicColor.allCases + [.violet]), .indigo)
    }
}
