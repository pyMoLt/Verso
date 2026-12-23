import XCTest
@testable import Verso

/// Themen-Stapel, Umzug der Karten, Lernrunde, Lückentext, Statistik, Anki-Export.
@MainActor
final class CardDeckTests: XCTestCase {

    // MARK: Lückentext

    func testClozePromptAnswerAndDetection() {
        let text = "Die {{c1::Hexokinase}} phosphoryliert {{c2::Glucose::Zucker}}."
        XCTAssertTrue(Cloze.isCloze(text))
        XCTAssertFalse(Cloze.isCloze("Keine Lücke"))
        XCTAssertEqual(Cloze.prompt(text), "Die […] phosphoryliert [Zucker].")
        XCTAssertEqual(Cloze.answer(text), "Die Hexokinase phosphoryliert Glucose.")
        XCTAssertEqual(Cloze.answers(text), ["Hexokinase", "Glucose"])
    }

    // MARK: Umzug M3

    func testMigrationTakesCardsFromAllChatsAndPausesTrash() {
        let topic = UUID()
        var active = ChatSession(title: "A")
        active.topicId = topic
        active.flashcardSets = [FlashcardSet(title: "Gemerkte Karten", cards: [Flashcard(front: "F1", back: "B1")])]
        var archived = ChatSession(title: "B")
        let shared = Flashcard(front: "Lücke {{c1::x}}", back: "")
        archived.flashcardSets = [FlashcardSet(title: "Eigene Karten", cards: [shared])]
        var trashed = ChatSession(title: "C")
        trashed.flashcardSets = [FlashcardSet(title: "Gemerkte Karten", cards: [Flashcard(front: "F3", back: "B3"), shared])]

        let cards = CardMigration.collect(active: [active], archived: [archived], trashed: [trashed])

        XCTAssertEqual(cards.map(\.front), ["F1", "Lücke {{c1::x}}", "F3"], "jede Karte genau einmal")
        XCTAssertEqual(cards[0].topicId, topic)
        XCTAssertEqual(cards[0].sourceSessionId, active.id)
        XCTAssertEqual(cards[0].sourceTitle, "A")
        XCTAssertEqual(cards[0].groupTitle, "Gemerkte Karten")
        XCTAssertEqual(cards[1].kind, .cloze, "Lückentext wird erkannt")
        XCTAssertFalse(cards[1].suspended)
        XCTAssertTrue(cards[2].suspended, "Karten aus dem Papierkorb werden pausiert übernommen")
    }

    func testDeckFilesRoundTripAndTopicComesFromFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Decks-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        XCTAssertNil(DeckStore.loadAll(from: dir), "ohne Ordner steht der Umzug aus")
        let topic = UUID()
        var card = Flashcard(front: "F", back: "B", dueDate: Date(timeIntervalSince1970: 1_800_000_000), topicId: UUID())
        card.imageID = UUID()
        DeckStore.save([card], topicId: topic, in: dir)
        DeckStore.save([Flashcard(front: "G", back: "C")], topicId: nil, in: dir)
        let loaded = try XCTUnwrap(DeckStore.loadAll(from: dir))
        XCTAssertEqual(Set(loaded.map(\.front)), ["F", "G"])
        XCTAssertEqual(loaded.first { $0.front == "F" }?.topicId, topic, "die Stapel-Datei bestimmt das Thema")
        XCTAssertEqual(DeckStore.referencedImageIDs(in: dir), [card.imageID!])
        DeckStore.save([], topicId: nil, in: dir)
        XCTAssertEqual(DeckStore.loadAll(from: dir)?.map(\.front), ["F"], "leerer Stapel entfernt die Datei")
    }

    // MARK: Lernrunde

    func testStudyQueueRespectsDailyNewLimitAndInterleaves() {
        let now = Date()
        let a = UUID(), b = UUID()
        func review(_ name: String, _ topic: UUID, dueHoursAgo: Double) -> Flashcard {
            var card = Flashcard(front: name, back: "", dueDate: now.addingTimeInterval(-dueHoursAgo * 3600), topicId: topic)
            card.stability = 3
            card.repetitionCount = 1
            return card
        }
        func new(_ name: String, _ topic: UUID, order: Double) -> Flashcard {
            var card = Flashcard(front: name, back: "", dueDate: now.addingTimeInterval(-60), topicId: topic)
            card.createdAt = now.addingTimeInterval(order)
            return card
        }
        var paused = review("P", a, dueHoursAgo: 5)
        paused.suspended = true
        var future = review("Z", a, dueHoursAgo: -24)
        future.topicId = a
        let cards = [review("A1", a, dueHoursAgo: 3), review("A2", a, dueHoursAgo: 2), new("AN1", a, order: 1),
                     new("AN2", a, order: 2), new("AN3", a, order: 3), review("B1", b, dueHoursAgo: 1),
                     paused, future]
        let queue = ChatViewModel.studyQueue(cards: cards, newLimit: { $0 == a ? 2 : 20 },
                                             introducedToday: { $0 == a ? 1 : 0 }, now: now)
        let names = queue.map(\.front)
        XCTAssertEqual(Set(names), ["A1", "A2", "AN1", "B1"], "1 neue Karte übrig (Limit 2, schon 1 eingeführt), pausiert/zukünftig nicht")
        let firstA = names.firstIndex(of: "A1")!, firstB = names.firstIndex(of: "B1")!
        XCTAssertLessThan(abs(firstA - firstB), 2, "Themen werden gemischt")
        XCTAssertLessThan(names.firstIndex(of: "A1")!, names.firstIndex(of: "AN1")!, "Wiederholungen vor neuen Karten")
    }

    func testCardsSurviveChatDeletionAndFollowTopicChanges() {
        let vm = ChatViewModel()
        vm.topics = []
        vm.cards = []
        vm.reviewLog = []
        let bio = vm.createTopic(name: "Biochemie")!
        let physio = vm.createTopic(name: "Physiologie")!
        vm.createNewChat(inTopic: bio.id)
        let chat = vm.activeSessionId
        vm.createNewChat()

        let ids = vm.addFlashcards([Flashcard(front: "F", back: "B")], to: chat, setTitle: "Gemerkte Karten")
        XCTAssertEqual(vm.cards.first { $0.id == ids[0] }?.topicId, bio.id, "Karte landet im Stapel des Chat-Themas")

        vm.assignTopic(physio.id, toSession: chat)
        XCTAssertEqual(vm.cards.first { $0.id == ids[0] }?.topicId, physio.id, "Karten ziehen mit dem Chat um")

        vm.trashSession(id: chat)
        vm.emptyTrash()
        XCTAssertNotNil(vm.cards.first { $0.id == ids[0] }, "Löschen des Chats lässt die Karte stehen")

        vm.deleteTopic(physio.id, trashChats: false)
        XCTAssertNil(vm.cards.first { $0.id == ids[0] }?.topicId, "Karte wandert nach „Ohne Thema“")
    }

    func testReviewWritesLogAndRecordsLapsedCardsAsMistakes() {
        let vm = ChatViewModel()
        vm.topics = []
        vm.cards = []
        vm.reviewLog = []
        let topic = vm.createTopic(name: "Biochemie")!
        var known = Flashcard(front: "Frage", back: "Antwort", topicId: topic.id)
        known.stability = 5
        known.difficulty = 5
        known.repetitionCount = 2
        known.lastReviewedAt = Date().addingTimeInterval(-6 * 86_400)
        vm.cards = [known]
        let mistakesBefore = vm.mistakes.count

        vm.recordReview(cardId: known.id, rating: .again, seconds: 4)

        XCTAssertEqual(vm.reviewLog.last?.cardId, known.id)
        XCTAssertEqual(vm.reviewLog.last?.wasNew, false)
        XCTAssertEqual(vm.mistakes.count, mistakesBefore + 1)
        XCTAssertEqual(vm.mistakes.first?.topicId, topic.id, "Fehler gehört zum Thema")
        XCTAssertEqual(vm.cards[0].lapses, 1)
    }

    // MARK: Anki-Export

    func testAnkiExportFormatsDecksMathAndSkipsImages() {
        let parent = Topic(name: "Biochemie", color: .violet)
        let child = Topic(name: "Glykolyse", parentId: parent.id, color: .teal)
        var image = Flashcard(front: "Bild", back: "x")
        image.imageID = UUID()
        let cards = [
            Flashcard(front: "Was ist $\\Delta G$?", back: "Freie Enthalpie\nin kJ <mol>", topicId: child.id),
            Flashcard(front: "Die {{c1::Hexokinase}} phosphoryliert Glucose.", back: "", topicId: parent.id, kind: .cloze),
            Flashcard(front: "Ohne", back: "$$x^2$$"),
            image,
        ]
        let result = AnkiExporter.export(cards, topics: [parent, child], noTopicName: "Ohne Thema")
        XCTAssertEqual(result.exported, 3)
        XCTAssertEqual(result.skipped, 1)
        let lines = result.text.split(separator: "\n").map(String.init)
        XCTAssertEqual(Array(lines.prefix(5)), ["#separator:tab", "#html:true", "#notetype column:1", "#deck column:2", "#tags column:5"])
        XCTAssertEqual(lines[5], "Basic\tVerso::Biochemie::Glykolyse\tWas ist \\(\\Delta G\\)?\tFreie Enthalpie<br>in kJ &lt;mol&gt;\tverso Biochemie Glykolyse")
        XCTAssertEqual(lines[6], "Cloze\tVerso::Biochemie\tDie {{c1::Hexokinase}} phosphoryliert Glucose.\t\tverso Biochemie")
        XCTAssertEqual(lines[7], "Basic\tVerso::Ohne Thema\tOhne\t\\[x^2\\]\tverso")
    }

    // MARK: Statistik

    func testStatsStreakPerDayRetentionAndForecast() {
        let calendar = Calendar.current
        let now = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: Date())!
        func entry(daysAgo: Int, rating: FlashcardRating) -> ReviewLogEntry {
            ReviewLogEntry(date: calendar.date(byAdding: .day, value: -daysAgo, to: now)!, cardId: UUID(), topicId: nil,
                           rating: rating.rawValue, wasNew: false, seconds: 6)
        }
        let log = [entry(daysAgo: 0, rating: .good), entry(daysAgo: 1, rating: .again), entry(daysAgo: 2, rating: .good),
                   entry(daysAgo: 4, rating: .easy)]
        XCTAssertEqual(LearnStats.streak(log, now: now), 3)
        XCTAssertEqual(LearnStats.streak(Array(log.dropFirst()), now: now), 2, "gestern zählt noch")
        XCTAssertEqual(LearnStats.reviewsPerDay(log, days: 5, now: now), [1, 0, 1, 1, 1])
        XCTAssertEqual(LearnStats.retention(log, now: now) ?? 0, 0.75, accuracy: 0.001)

        var tomorrow = Flashcard(front: "a", back: "", dueDate: calendar.date(byAdding: .day, value: 1, to: now)!)
        tomorrow.stability = 2
        var overdue = Flashcard(front: "b", back: "", dueDate: calendar.date(byAdding: .day, value: -3, to: now)!)
        overdue.stability = 2
        let fresh = Flashcard(front: "c", back: "")
        XCTAssertEqual(LearnStats.forecast([tomorrow, overdue, fresh], days: 3, now: now), [1, 1, 0], "neue Karten zählen nicht")
    }
}
