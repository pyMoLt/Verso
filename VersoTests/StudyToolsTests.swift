import XCTest
@testable import Verso

/// Tools: Fehlerkontext, quiz_card, recall_screenshot, Slash-Befehle.
@MainActor
final class StudyToolsTests: XCTestCase {

    func testRegistryHasNoTerminalAndStableOrder() {
        let names = ToolRegistry.shared.tools.map(\.name)
        XCTAssertEqual(names, ["web_search", "browse_url", "run_file", "write_file", "edit_file", "read_file", "quiz_card", "ask_user", "calculate", "recall_screenshot"])
    }

    /// Datei-Werkzeuge decken Rechner und Screenshot-Abruf mit ab; das alte Sammelwerkzeug läuft nur noch
    /// für Chats, in deren Verlauf es steht.
    func testFileToolsReplaceSmallerOnes() {
        let registry = ToolRegistry.shared
        let before = registry.enabledStates()
        defer { registry.loadEnabledStates(from: before) }
        registry.loadEnabledStates(from: ["coding_sandbox": true, "calculate": true, "recall_screenshot": true])
        var names = Set(registry.enabledTools.map(\.name))
        XCTAssertTrue(names.isSuperset(of: ["run_file", "write_file", "edit_file", "read_file"]))
        XCTAssertTrue(names.isDisjoint(with: ["calculate", "recall_screenshot", "coding_sandbox"]))
        XCTAssertEqual(registry.tool(named: "coding_sandbox")?.isEnabled, true)
        registry.loadEnabledStates(from: ["coding_sandbox": false])
        names = Set(registry.enabledTools.map(\.name))
        XCTAssertTrue(names.isSuperset(of: ["calculate", "recall_screenshot"]))
        XCTAssertFalse(names.contains("run_file"))
        XCTAssertEqual(registry.tool(named: "coding_sandbox")?.isEnabled, false)
    }

    func testSystemPromptDoesNotRepeatToolDescriptions() {
        let addition = ToolRegistry.shared.systemPromptAddition
        for tool in ToolRegistry.shared.enabledTools {
            XCTAssertFalse(addition.contains(tool.description), "Beschreibung von \(tool.name) doppelt im Prompt")
        }
        XCTAssertLessThan(addition.count, 1_800)
    }

    func testCodingErrorContextPointsToModelLine() {
        let code = "import math\nx = 1\ny = x / 0\nprint(y)"
        let line = CodingEnvironment.preludeLineCount + 3
        let traceback = """
        Traceback (most recent call last):
          File "/tmp/CodingOutput/abc/script_v2.py", line \(line), in <module>
        ZeroDivisionError: division by zero
        """
        let context = CodingTool.errorContext(output: traceback, code: code)
        XCTAssertNotNil(context)
        XCTAssertTrue(context!.contains("→   3 | y = x / 0"))
        XCTAssertTrue(context!.contains("    2 | x = 1"))
    }

    func testQuizCardToolValidatesAndBuildsArtifact() async {
        let tool = QuizCardTool()
        let bad = await tool.run(arguments: #"{"question":"Q","options":["nur eine"]}"#, sessionID: nil)
        XCTAssertTrue(bad.isError)

        let good = await tool.run(arguments: #"{"question":"Wo läuft der Citratzyklus?","options":["Zytosol","Mitochondrienmatrix"],"correct_option":2,"explanation":"In der Matrix."}"#, sessionID: nil)
        XCTAssertFalse(good.isError)
        guard case .quiz(let card)? = good.artifacts.first else { return XCTFail("Kein Quiz-Artefakt") }
        XCTAssertEqual(card.correctIndex, 1)
        XCTAssertEqual(card.options.count, 2)
        XCTAssertFalse(card.isAnswered)
    }

    func testQuizAnswerText() {
        let previous = Loc.current
        defer { Loc.current = previous }
        Loc.current = .english
        let english = ChatViewModel.quizAnswerText(card: QuizCard(question: "Where?", options: ["A", "B"], correctIndex: 1), optionIndex: 1, freeText: nil)
        XCTAssertEqual(english, "My answer to “Where?”: B) B (correct)")
        XCTAssertTrue(QuizProgress.isAnswer(english))
        XCTAssertTrue(GuidedPrompts.system(style: "", date: "").contains("language of the user's own messages"))
        Loc.current = .german
        XCTAssertFalse(GuidedPrompts.system(style: "", date: "").contains("IMPORTANT"))
        XCTAssertTrue(QuizProgress.isAnswer("Meine Antwort auf „Wo?“: B) B-Text"))
        let card = QuizCard(question: "Wo?", options: ["A-Text", "B-Text"], correctIndex: 1)
        XCTAssertEqual(ChatViewModel.quizAnswerText(card: card, optionIndex: 1, freeText: nil), "Meine Antwort auf „Wo?“: B) B-Text (richtig)")
        XCTAssertEqual(ChatViewModel.quizAnswerText(card: card, optionIndex: 0, freeText: nil), "Meine Antwort auf „Wo?“: A) A-Text (falsch)")
        XCTAssertEqual(ChatViewModel.quizAnswerText(card: QuizCard(question: "Warum?", options: []), optionIndex: nil, freeText: "Weil."),
                       "Meine Antwort auf „Warum?“: Weil.")
    }

    func testLatexSurvivesSingleBackslashInJSON() async {
        let result = await QuizCardTool().run(arguments: #"{"question":"Was ist $\frac{1}{2} \times \beta$?","options":["$\frac{a}{b}$","Zeile\nzwei"],"correct_option":1}"#.replacingOccurrences(of: "\\\\", with: "\\"), sessionID: nil)
        guard case .quiz(let card)? = result.artifacts.first else { return XCTFail("Kein Quiz-Artefakt") }
        XCTAssertEqual(card.question, #"Was ist $\frac{1}{2} \times \beta$?"#)
        XCTAssertEqual(card.options, [#"$\frac{a}{b}$"#, "Zeile\nzwei"])
        XCTAssertEqual(LatexEscapes.restore("Spalte\tan der Wand\nneue Zeile"), "Spalte\tan der Wand\nneue Zeile")
    }

    func testAnswerFollowsTheLanguageOfTheQuestion() {
        let previous = Loc.current
        defer { Loc.current = previous }
        Loc.current = .english
        XCTAssertTrue(AnswerLanguage.hint(for: "How does an enzyme work?").contains("in English"))
        XCTAssertTrue(AnswerLanguage.hint(for: "Wie arbeitet ein Enzym in der Zelle?").contains("auf Deutsch"))
        XCTAssertTrue(AnswerLanguage.hint(for: "Comment fonctionne une enzyme dans la cellule ?").contains("in French"))
        XCTAssertTrue(AnswerLanguage.hint(for: "/quiz Glykolyse 3").contains("in English"), "Befehle: Sprache der Oberfläche")
        Loc.current = .german
        XCTAssertEqual(AnswerLanguage.hint(for: "Wie arbeitet ein Enzym in der Zelle?"), "")
        XCTAssertEqual(AnswerLanguage.hint(for: "Km?"), "")
        XCTAssertTrue(AnswerLanguage.hint(for: "How does an enzyme work?").contains("in English"))
    }

    func testOldNumberShowsTheReplacedOutput() {
        func call(_ number: Int, _ id: UUID) -> ChatMessage {
            var tool = ToolCallInfo(id: "c\(number)", index: 0, name: "run_file", arguments: "{}")
            tool.researchImages = [ResearchImageRef(number: number, imageID: id, caption: "sim.html", sourceURL: ResearchImageRef.htmlScheme + id.uuidString, pageURL: "", domain: "HTML")]
            return ChatMessage(role: "assistant", content: "", toolCalls: [tool])
        }
        let old = UUID(), new = UUID()
        let turn = [call(1, old), call(2, new), ChatMessage(id: new, role: "assistant", content: "", htmlArtifact: "<html></html>"), ChatMessage(role: "assistant", content: "[B1] sim.html")]
        XCTAssertEqual(ChatViewModel.outputNumbers(turn[...]), [1: new, 2: new])
        XCTAssertEqual(ChatViewModel.placedOutputs(in: turn), [new])
    }

    func testCodeAroundThePageIsDropped() {
        let page = "<!DOCTYPE html>\n<html><body>x</body></html>"
        XCTAssertEqual(HTMLArtifactRuntime.documentOnly("html = \"\"\"\(page)\"\"\"\nprint(1)"), page)
        XCTAssertEqual(HTMLArtifactRuntime.documentOnly("<!-- a -->\(page)"), "<!-- a -->\(page)")
        XCTAssertEqual(HTMLArtifactRuntime.documentOnly("<div>ohne Gerüst</div>"), "<div>ohne Gerüst</div>")
    }

    func testReferencesWrittenAsLinks() {
        let id = UUID()
        XCTAssertEqual(ChatViewModel.answerParts("Oben\n[[B1](sim.html)]\nUnten", htmlOutputs: [1: id]), [.text("Oben"), .html(id), .text("Unten")])
        XCTAssertEqual(ChatViewModel.plainReferences("[B2](a.png) und [W1](https://a.de)"), "[B2] und [W1](https://a.de)")
    }

    func testQuestionCounterIsDropped() {
        XCTAssertEqual(QuizCardTool.withoutCounter("Frage 1 von 3: Was ist Km?"), "Was ist Km?")
        XCTAssertEqual(QuizCardTool.withoutCounter("**Question 2/3:** What is Km?"), "What is Km?")
        XCTAssertEqual(QuizCardTool.withoutCounter("Fragen 3 Ärzte nach Km?"), "Fragen 3 Ärzte nach Km?")
    }

    func testLiteralPlaceholderLineIsDropped() {
        XCTAssertEqual(ChatViewModel.answerParts("Oben\n[B#]\nUnten", htmlOutputs: [:]), [.text("Oben\nUnten")])
        XCTAssertEqual(ChatViewModel.answerParts("Schreibe `[B#]` allein", htmlOutputs: [:]), [.text("Schreibe `[B#]` allein")])
    }

    func testQuizCardSurvivesCodable() throws {
        var message = ChatMessage(role: "assistant", content: "")
        message.quizCard = QuizCard(question: "Q", options: ["a", "b"], correctIndex: 0, selectedIndex: 1)
        let decoded = try JSONDecoder().decode(ChatMessage.self, from: JSONEncoder().encode(message))
        XCTAssertEqual(decoded.quizCard?.selectedIndex, 1)
    }

    func testRecallScreenshot() async {
        let tool = RecallScreenshotTool()
        tool.screenshotProvider = { _ in
            [ChatScreenshot(number: 1, base64: "QQ==", caption: ""), ChatScreenshot(number: 2, base64: "Qg==", caption: ""),
             ChatScreenshot(number: 3, base64: "Qw==", caption: "")]
        }
        let byNumber = await tool.run(arguments: #"{"number":1}"#, sessionID: "s")
        guard case .modelImage(let number)? = byNumber.artifacts.first else { return XCTFail() }
        XCTAssertEqual(number, 1)

        let previous = await tool.run(arguments: "{}", sessionID: "s")
        guard case .modelImage(let prev)? = previous.artifacts.first else { return XCTFail() }
        XCTAssertEqual(prev, 2, "Ohne Nummer: vorletzter Screenshot")

        let missing = await tool.run(arguments: #"{"number":9}"#, sessionID: "s")
        XCTAssertTrue(missing.isError)
    }

    func testScreenshotNumbering() {
        let messages = [ChatMessage(role: "user", content: "a", imageID: UUID()),
                        ChatMessage(role: "assistant", content: "b"),
                        ChatMessage(role: "user", content: "c"),
                        ChatMessage(role: "user", content: "d", imageBase64: "x")]
        let numbers = ChatViewModel.screenshotNumbers(in: messages)
        XCTAssertEqual(numbers[messages[0].id], 1)
        XCTAssertEqual(numbers[messages[3].id], 2)
        XCTAssertNil(numbers[messages[2].id])
    }

    func testLearningStyleAliases() {
        XCTAssertEqual(ChatViewModel.learningStyle(matching: "tutor"), .tutor)
        XCTAssertEqual(ChatViewModel.learningStyle(matching: "Prüfung"), .exam)
        XCTAssertEqual(ChatViewModel.learningStyle(matching: "kurz"), .compact)
        XCTAssertNil(ChatViewModel.learningStyle(matching: "quatsch"))
    }
}
