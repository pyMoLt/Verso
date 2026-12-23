import XCTest
@testable import Verso

/// Lernplan, Probeklausur, Erklär's mir zurück, Glossar, Erinnerung, Lernzettel.
@MainActor
final class LearningToolsTests: XCTestCase {

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return calendar
    }

    private func date(_ day: Int, _ hour: Int = 9) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))!
    }

    // MARK: Lernplan lesen (7.2)

    func testPlanParserReadsJSONAndClampsDays() {
        let raw = """
        ```json
        {"steps": [
          {"title": "Glykolyse Bilanz", "detail": "Netto 2 ATP", "day": 1, "kind": "learn"},
          {"title": "Karten wiederholen", "detail": "", "day": "3", "kind": "review"},
          {"title": "", "detail": "leer", "day": 4, "kind": "learn"},
          {"title": "Probeklausur", "detail": "", "day": 0, "kind": "exam"}
        ]}
        ```
        """
        let steps = StudyPlanParser.steps(from: raw)
        XCTAssertEqual(steps.map(\.title), ["Glykolyse Bilanz", "Karten wiederholen", "Probeklausur"], "leere Titel fallen weg")
        XCTAssertEqual(steps.map(\.day), [1, 3, 1], "Tag als Text wird gelesen, Tag 0 wird zu Tag 1")
        XCTAssertEqual(steps.map(\.kind), [.learn, .review, .exam])
    }

    func testPlanParserFallsBackToListInBrokenJSON() {
        let raw = """
        Hier ist dein Plan:
        1. **Tag 1: Glykolyse** – Ablauf und Bilanz
        2. Tag 2: Regulation
           - Pyruvatkinase
           - PFK-1
        3. Wiederholung der Karten
        {"steps": [ kaputt
        """
        let steps = StudyPlanParser.steps(from: raw)
        XCTAssertEqual(steps.map(\.title), ["Glykolyse", "Regulation", "Wiederholung der Karten"])
        XCTAssertEqual(steps.map(\.day), [1, 2, nil])
        XCTAssertEqual(steps[0].detail, "Ablauf und Bilanz")
        XCTAssertEqual(steps[1].detail, "Pyruvatkinase · PFK-1", "Unterpunkte werden zur Beschreibung")
        XCTAssertEqual(steps[2].kind, .review)
    }

    func testAnswerListNeedsTwoItemsAndIgnoresCode() {
        XCTAssertTrue(ChatViewModel.planCandidates(in: "Nur ein Satz ohne Liste.").isEmpty)
        XCTAssertTrue(ChatViewModel.planCandidates(in: "- einziger Punkt").isEmpty)
        let text = """
        ```
        - kein Schritt
        - auch keiner
        ```
        - [ ] Testosteron-Synthese lernen
        - [x] Steroidhormone im Überblick
        """
        let steps = ChatViewModel.planCandidates(in: text)
        XCTAssertEqual(steps.map(\.title), ["Testosteron-Synthese lernen", "Steroidhormone im Überblick"])
        XCTAssertEqual(steps[0].kind, .learn, "„Test“ im Wort macht keinen Klausur-Schritt")
    }

    // MARK: Planschritte (Datum, Abhaken, Verknüpfen)

    func testDatesEndBeforeExamAndFillGaps() {
        let start = date(1)
        let exam = date(5)
        let dates = StudyPlan.dates(forDays: [1, nil, 3, 10], start: start, examDate: exam, calendar: calendar)
        let days = dates.map { calendar.component(.day, from: $0) }
        XCTAssertEqual(days, [1, 2, 3, 4], "ohne Tag folgt der Vortag + 1, nach der Prüfung wird auf den Vortag begrenzt")
    }

    func testStepLogicDoneMoveLinkAndDue() {
        var plan = StudyPlan(title: "Plan", steps: [
            PlanStep(title: "A", dueDate: date(1)),
            PlanStep(title: "B", dueDate: date(2)),
            PlanStep(title: "C", dueDate: date(5)),
            PlanStep(title: "D")
        ])
        let ids = plan.steps.map(\.id)
        XCTAssertEqual(plan.nextStep?.title, "A")

        plan.setDone(ids[0], true, at: date(1, 12))
        XCTAssertEqual(plan.doneCount, 1)
        XCTAssertNotNil(plan.steps[0].doneAt)
        XCTAssertEqual(plan.nextStep?.title, "B")

        let due = plan.stepsDue(on: date(3), calendar: calendar).map(\.title)
        XCTAssertEqual(due, ["B"], "überfällig zählt, erledigt, zukünftig und ohne Datum nicht")

        plan.move(ids[3], by: -10)
        XCTAssertEqual(plan.steps.map(\.title), ["D", "A", "B", "C"])

        let session = UUID()
        plan.link(ids[2], session: session)
        XCTAssertEqual(plan.steps.first { $0.id == ids[2] }?.linkedSessionId, session)

        plan.setDone(ids[0], false)
        XCTAssertNil(plan.steps.first { $0.id == ids[0] }?.doneAt, "wieder öffnen löscht den Zeitpunkt")
        for id in ids { plan.setDone(id, true) }
        XCTAssertTrue(plan.isComplete)
        XCTAssertNil(plan.nextStep)
    }

    func testPlanSurvivesTopicFileRoundTrip() throws {
        var topic = Topic(name: "Biochemie", color: .violet)
        topic.plan = StudyPlan(title: "Plan", steps: [PlanStep(title: "A", dueDate: date(1), kind: .explainBack)])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("topics-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        TopicStore.save([topic], to: url)
        let loaded = try XCTUnwrap(TopicStore.load(from: url))
        XCTAssertEqual(loaded.first?.plan?.steps.first?.kind, .explainBack)
        XCTAssertEqual(loaded.first?.plan?.steps.first?.title, "A")

        // Ältere Pläne ohne neue Felder bleiben lesbar.
        let minimal = #"{"title": "Alt", "steps": [{"title": "Schritt"}]}"#
        let decoded = try JSONDecoder().decode(StudyPlan.self, from: Data(minimal.utf8))
        XCTAssertTrue(decoded.isPinned)
        XCTAssertEqual(decoded.steps.first?.kind, .learn)
    }

    func testPinAnswerAsPlanAndSubtopicsUseParentPlan() {
        let vm = ChatViewModel()
        vm.topics = []
        let topic = try! XCTUnwrap(vm.createTopic(name: "Biochemie"))
        let sub = try! XCTUnwrap(vm.createTopic(name: "Enzyme", parentId: topic.id))
        vm.createNewChat(inTopic: topic.id)
        let index = try! XCTUnwrap(vm.sessions.firstIndex { $0.id == vm.activeSessionId })
        let message = ChatMessage(role: "assistant", content: "Plan:\n1. Überblick: Zehn Schritte\n2. Bilanz\n3. Regulation")
        vm.sessions[index].messages.append(message)

        vm.pinMessageAsPlan(messageId: message.id)
        let plan = try! XCTUnwrap(vm.topic(id: topic.id)?.plan)
        XCTAssertEqual(plan.steps.map(\.title), ["Überblick", "Bilanz", "Regulation"])
        XCTAssertEqual(plan.steps.first?.detail, "Zehn Schritte")
        XCTAssertEqual(plan.sources, [.chatAnswer])
        XCTAssertTrue(plan.showsInChat)
        XCTAssertEqual(vm.planOwner(for: sub.id)?.id, topic.id, "Unterthema ohne eigenen Plan zeigt den des Oberthemas")
        XCTAssertNil(vm.planOwner(for: nil))

        vm.setPlanStepDone(topicId: topic.id, stepId: plan.steps[0].id, done: true)
        XCTAssertEqual(vm.topic(id: topic.id)?.plan?.doneCount, 1)
    }

    func testPretestQuestionsFromJSONOrList() {
        XCTAssertEqual(StudyPlanParser.pretestQuestions(from: #"{"questions": ["Was ist ATP?", " ", "Wozu dient NADH?"]}"#),
                       ["Was ist ATP?", "Wozu dient NADH?"])
        XCTAssertEqual(StudyPlanParser.pretestQuestions(from: "1. Was ist ATP?\n2. Wozu dient NADH?"),
                       ["Was ist ATP?", "Wozu dient NADH?"])
    }

    // MARK: Probeklausur (7.4, 7.5, Bewertungssumme)

    func testExamQuestionsParserRepairsMultipleChoice() {
        let raw = """
        {"questions": [
          {"q": "Erkläre die Glykolyse.", "kind": "explain", "rubric": "Ablauf", "model_answer": "…", "choices": [], "answer_index": -1},
          {"q": "Welches Enzym?", "kind": "choice", "rubric": "", "model_answer": "PFK-1", "choices": ["PFK-1", "Hexokinase"], "answer_index": 0},
          {"q": "MC ohne Optionen", "kind": "choice", "rubric": "", "model_answer": "x", "choices": [], "answer_index": 3},
          {"q": "", "kind": "short", "rubric": "", "model_answer": "", "choices": [], "answer_index": -1}
        ]}
        """
        let questions = ExamParser.questions(from: raw)
        XCTAssertEqual(questions.count, 3, "leere Frage fällt weg")
        XCTAssertEqual(questions[1].kind, .choice)
        XCTAssertEqual(questions[1].correctChoice, 0)
        XCTAssertEqual(questions[2].kind, .short, "Multiple Choice ohne gültige Auswahl wird Kurzantwort")
        XCTAssertNil(questions[2].choices)
        XCTAssertTrue(ExamParser.questions(from: "keine Fragen").isEmpty)

        let restricted = ExamParser.questions(from: raw, allowed: [.explain])
        XCTAssertTrue(restricted.allSatisfy { $0.kind == .explain }, "nicht gewählte Arten werden zu Erklären-Fragen")
    }

    func testExamGradeParserClampsAndRejectsBrokenAnswers() {
        let grade = ExamParser.grade(from: #"{"score": 7, "feedback": "Gut", "missing": ["Bilanz", ""]}"#)
        XCTAssertEqual(grade?.score, 4, "höchstens 4 Punkte")
        XCTAssertEqual(grade?.missing, ["Bilanz"])
        XCTAssertEqual(ExamParser.grade(from: #"{"score": "2 Punkte", "feedback": "", "missing": []}"#)?.score, 2)
        XCTAssertNil(ExamParser.grade(from: #"{"feedback": "ohne Punkte"}"#))
        XCTAssertNil(ExamParser.grade(from: "Das war ganz gut."))
    }

    func testExamScoreSumPercentAndGrade() {
        let questions = (0..<4).map { ExamQuestion(prompt: "F\($0)", kind: .explain, rubric: "", modelAnswer: "") }
        var exam = ExamSession(title: "Test", questions: questions)
        exam.grades[questions[0].id.uuidString] = ExamGrade(score: 4, feedback: "")
        exam.grades[questions[1].id.uuidString] = ExamGrade(score: 3, feedback: "")
        exam.grades[questions[2].id.uuidString] = ExamGrade(score: 1, feedback: "")
        exam.grades[questions[3].id.uuidString] = ExamGrade(score: 0, feedback: "", failed: true)
        XCTAssertEqual(exam.totalScore, 8, "gescheiterte Bewertung zählt nicht")
        XCTAssertEqual(exam.maxScore, 12, "auch nicht bei der Höchstpunktzahl")
        XCTAssertEqual(exam.percent, 67)
        XCTAssertTrue(exam.hasFailedGrades)
        XCTAssertEqual(exam.weakQuestions.map(\.prompt), ["F2"], "bis 2 Punkte schwach, gescheitert nicht")
        XCTAssertEqual(ExamScoring.total([ExamGrade(score: -3, feedback: ""), ExamGrade(score: 9, feedback: "")]), 4)
        XCTAssertEqual(ExamScoring.percent(score: 0, max: 0), 0)

        let previous = Loc.current
        defer { Loc.current = previous }
        Loc.current = .german
        XCTAssertEqual(ExamScoring.grade(percent: 100), "1,0")
        XCTAssertEqual(ExamScoring.grade(percent: 72), "2,7")
        XCTAssertEqual(ExamScoring.grade(percent: 50), "4,0")
        XCTAssertEqual(ExamScoring.grade(percent: 49), "5,0")
        Loc.current = .english
        XCTAssertEqual(ExamScoring.grade(percent: 72), "2.7")
    }

    func testMultipleChoiceAndEmptyAnswersAreGradedWithoutModel() async {
        let vm = ChatViewModel()
        let choice = ExamQuestion(prompt: "?", kind: .choice, rubric: "", modelAnswer: "B", choices: ["A", "B"], correctChoice: 1)
        let right = await vm.gradeExamAnswer(choice, answer: "1")
        let wrong = await vm.gradeExamAnswer(choice, answer: "0")
        XCTAssertEqual(right.score, 4)
        XCTAssertEqual(wrong.score, 0)
        let empty = await vm.gradeExamAnswer(ExamQuestion(prompt: "?", kind: .explain, rubric: "", modelAnswer: ""), answer: "")
        XCTAssertEqual(empty.score, 0)
        XCTAssertFalse(empty.failed)
    }

    func testExamStoreRoundTrip() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("exams-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let question = ExamQuestion(prompt: "F", kind: .short, rubric: "R", modelAnswer: "M")
        var exam = ExamSession(title: "Klausur", questions: [question])
        exam.answers[question.id.uuidString] = "Antwort"
        exam.status = .done
        ExamStore.save(exam, to: directory)
        let loaded = ExamStore.loadAll(from: directory)
        XCTAssertEqual(loaded.first?.answer(for: question), "Antwort")
        XCTAssertEqual(loaded.first?.status, .done)
        ExamStore.delete(exam.id, from: directory)
        XCTAssertTrue(ExamStore.loadAll(from: directory).isEmpty)
    }

    // MARK: Erklär's mir zurück (7.6)

    func testExplainBackParser() {
        let feedback = ExplainBackParser.feedback(from: #"{"correct": ["Netto 2 ATP"], "missing": ["NADH", " "], "wrong": [], "followUp": "Was passiert ohne Sauerstoff?"}"#)
        XCTAssertEqual(feedback?.correct, ["Netto 2 ATP"])
        XCTAssertEqual(feedback?.gaps, ["NADH"])
        XCTAssertEqual(feedback?.followUp, "Was passiert ohne Sauerstoff?")
        XCTAssertTrue(feedback?.markdown.contains("NADH") ?? false)
        XCTAssertNil(ExplainBackParser.feedback(from: "Gute Erklärung, aber NADH fehlt."), "Freitext bleibt Freitext")
        XCTAssertNil(ExplainBackParser.feedback(from: #"{"correct": [], "missing": [], "wrong": [], "followUp": ""}"#))
    }

    func testExplainBackChatIsMarkedAndAnswersAreChecked() {
        let vm = ChatViewModel()
        vm.topics = []
        let topic = try! XCTUnwrap(vm.createTopic(name: "Biochemie"))
        let id = try! XCTUnwrap(vm.startExplainBack(term: "Glykolyse", topicId: topic.id))
        let session = try! XCTUnwrap(vm.sessions.first { $0.id == id })
        XCTAssertEqual(session.kind, .explainBack)
        XCTAssertEqual(session.explainTerm, "Glykolyse")
        XCTAssertEqual(session.topicId, topic.id)
        XCTAssertEqual(session.messages.map(\.role), ["assistant"], "Verso nennt den Begriff zuerst")
        XCTAssertNil(vm.startExplainBack(term: "  ", topicId: nil), "ohne Begriff kein Chat")
    }

    // MARK: Glossar (7.7)

    func testGlossaryParserAndMerge() {
        let raw = #"{"terms": [{"term": "**ATP**", "definition": "Energieträger."}, {"term": "", "definition": "x"}, {"term": "NADH", "definition": "Reduktionsäquivalent."}]}"#
        let terms = GlossaryParser.terms(from: raw)
        XCTAssertEqual(terms.map(\.term), ["ATP", "NADH"])
        let source = UUID()
        let existing = [GlossaryEntry(term: "atp", definition: "alt")]
        let merged = GlossaryParser.merge(terms, into: existing) { $0 == "NADH" ? source : nil }
        XCTAssertEqual(merged.map(\.term), ["atp", "NADH"], "vorhandener Begriff bleibt, alphabetisch")
        XCTAssertEqual(merged.first?.definition, "alt")
        XCTAssertEqual(merged.last?.sourceSessionId, source)
        XCTAssertTrue(GlossaryParser.terms(from: "keine").isEmpty)
    }

    // MARK: Erinnerung

    func testReminderOnlyOnDaysWithDueCards() {
        let now = date(1, 10)
        let reviews = [date(1, 8), date(3, 20), date(4, 9)]
        let plan = LearningReminder.plan(reviewDueDates: reviews, newCards: 0, minutes: 18 * 60, now: now, days: 5, calendar: calendar)
        XCTAssertEqual(plan.map { calendar.component(.day, from: $0.fireDate) }, [1, 2, 3, 4, 5],
                       "überfällige Karte bleibt fällig, bis sie gelernt ist")
        XCTAssertEqual(plan.map(\.count), [1, 1, 1, 3, 3])

        let none = LearningReminder.plan(reviewDueDates: [date(10)], newCards: 0, minutes: 18 * 60, now: now, days: 5, calendar: calendar)
        XCTAssertTrue(none.isEmpty, "keine fälligen Karten, keine Erinnerung")

        let late = LearningReminder.plan(reviewDueDates: [], newCards: 2, minutes: 8 * 60, now: now, days: 2, calendar: calendar)
        XCTAssertEqual(late.map { calendar.component(.day, from: $0.fireDate) }, [2], "heute ist die Uhrzeit schon vorbei")
    }

    // MARK: Lernzettel

    func testStudySheetContainsAllParts() {
        var plan = StudyPlan(title: "Plan", steps: [PlanStep(title: "Glykolyse", detail: "Bilanz"), PlanStep(title: "Regulation")])
        plan.setDone(plan.steps[0].id, true)
        var suspended = Flashcard(front: "Ausgesetzt", back: "x")
        suspended.suspended = true
        let markdown = TopicStudySheet.markdown(
            topicName: "Biochemie", examDate: nil, plan: plan,
            glossary: [GlossaryEntry(term: "ATP", definition: "Energieträger.")],
            cards: [Flashcard(front: "Was ist ATP?", back: "Energieträger"), suspended],
            chats: [.init(title: "Glykolyse", answers: ["Antworttext"]), .init(title: "Leer", answers: [])])
        XCTAssertTrue(markdown.contains("- [x] **Glykolyse**"))
        XCTAssertTrue(markdown.contains("- [ ] **Regulation**"))
        XCTAssertTrue(markdown.contains("**ATP**: Energieträger."))
        XCTAssertTrue(markdown.contains("Was ist ATP?"))
        XCTAssertFalse(markdown.contains("Ausgesetzt"), "pausierte Karten fehlen")
        XCTAssertTrue(markdown.contains("### Glykolyse"))
        XCTAssertFalse(markdown.contains("### Leer"))
        XCTAssertEqual(TopicStudySheet.trimmedAnswer(String(repeating: "a", count: 20), limit: 10), "aaaaaaaaaa …")
    }
}
