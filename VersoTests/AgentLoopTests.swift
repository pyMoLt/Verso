import XCTest
@testable import Verso

/// Regeln der Werkzeugschleife, Absichten, Quiz-Zähler, Code im Text – alles ohne Modell.
@MainActor
final class AgentLoopTests: XCTestCase {
    private func call(_ name: String = "run_file", _ arguments: String = "{\"path\":\"a.py\"}", result: String? = nil) -> ToolCallInfo {
        ToolCallInfo(id: UUID().uuidString, index: 0, name: name, arguments: arguments, result: result)
    }

    func testLimitGivesExactlyOneAnswerRound() {
        var loop = AgentLoop()
        for _ in 0..<2 { XCTAssertEqual(loop.plan([call()], maxRounds: 2), .runTools([.run])) }
        guard case .askForAnswer(let verdicts) = loop.plan([call()], maxRounds: 2) else { return XCTFail("eine Antwort-Runde") }
        XCTAssertEqual(verdicts, [.refuse(AgentLoop.limitMessage, .notExecuted)])
        guard case .stop(_, .limit) = loop.plan([call()], maxRounds: 2) else { return XCTFail("danach ist Schluss") }
    }

    func testFinalRoundIsMarkedAtTheLimit() {
        var loop = AgentLoop()
        _ = loop.plan([call()], maxRounds: 2)
        XCTAssertFalse(loop.record([(call(result: "ok"), false)], maxRounds: 2).isFinal)
        _ = loop.plan([call()], maxRounds: 2)
        XCTAssertTrue(loop.record([(call(result: "ok"), false)], maxRounds: 2).isFinal)
    }

    func testRepeatedFailureIsNotRunAgainEvenWithOtherSpacing() {
        var loop = AgentLoop()
        _ = loop.plan([call("run_file", #"{"path":"a.py","content":"x = 1"}"#)], maxRounds: 8)
        _ = loop.record([(call("run_file", #"{"path":"a.py","content":"x = 1"}"#, result: "<TOOL_ERROR>\nNameError: x"), true)], maxRounds: 8)
        XCTAssertEqual(loop.plan([call("run_file", #"{ "content" : "x = 1", "path" : "a.py" }"#)], maxRounds: 8), .stop([.refuse(AgentLoop.repeatedMessage, nil)], .onlyRepeats))
        XCTAssertEqual(loop.plan([call("run_file", #"{"path":"a.py","content":"x = 2"}"#)], maxRounds: 8), .runTools([.run]), "geänderter Code darf laufen")
    }

    /// Start vor dem Anlegen, dann anlegen, dann derselbe Start: Der muss laufen.
    func testSameCallRunsAgainAfterTheFileWasWritten() {
        var loop = AgentLoop()
        let run = ToolCallInfo(id: "1", index: 0, name: "run_file", arguments: #"{"path":"a.py"}"#, result: "<TOOL_ERROR>Die Datei gibt es nicht.")
        _ = loop.plan([run], maxRounds: 8)
        _ = loop.record([(run, true)], maxRounds: 8)
        XCTAssertEqual(loop.plan([run], maxRounds: 8), .stop([.refuse(AgentLoop.repeatedMessage, nil)], .onlyRepeats))
        let write = ToolCallInfo(id: "2", index: 0, name: "write_file", arguments: #"{"path":"a.py","content":"print(1)"}"#, result: "Gespeichert")
        _ = loop.plan([write], maxRounds: 8)
        _ = loop.record([(write, false)], maxRounds: 8)
        XCTAssertEqual(loop.plan([run], maxRounds: 8), .runTools([.run]))
    }

    func testSameErrorLeadsToAnotherWayThenToAnAnswer() {
        var loop = AgentLoop()
        func fail(_ line: Int) -> (notes: [String?], isFinal: Bool) {
            _ = loop.plan([call("run_file", "{\"n\":\(line)}")], maxRounds: 10)
            return loop.record([(call("run_file", "{\"n\":\(line)}", result: "Traceback\n  line \(line)\nKeyError: 'Konz \(line)'"), true)], maxRounds: 10)
        }
        XCTAssertEqual(fail(1).notes, [nil])
        XCTAssertEqual(fail(2).notes, [AgentLoop.sameErrorNotice])
        XCTAssertTrue(fail(3).isFinal, "dreimal derselbe Fehler: mit dem Vorhandenen antworten")
    }

    func testTruncatedCallIsNeverExecuted() {
        var loop = AgentLoop()
        XCTAssertEqual(loop.plan([call(), call()], maxRounds: 8, truncated: true), .runTools([.run, .refuse(AgentLoop.truncatedMessage, nil)]))
        guard case .askForAnswer = loop.plan([call()], maxRounds: 8, truncated: true) else { return XCTFail("das Modell darf es kürzer versuchen") }
    }

    func testAnswerNowStopsToolsButAllowsTheAnswer() {
        var loop = AgentLoop()
        _ = loop.plan([call()], maxRounds: 8)
        loop.answerNow = true
        XCTAssertTrue(loop.record([(call(result: "ok"), false)], maxRounds: 8).isFinal)
        guard case .askForAnswer(let verdicts) = loop.plan([call()], maxRounds: 8) else { return XCTFail() }
        XCTAssertEqual(verdicts, [.refuse(AgentLoop.answerNowMessage, .notExecuted)])
    }

    func testOnlyOneCardAtATimeAndNoneAfterTheLast() {
        var loop = AgentLoop()
        XCTAssertEqual(loop.plan([call("quiz_card"), call("quiz_card")], maxRounds: 8), .runTools([.run, .refuse(AgentLoop.oneCardMessage, nil)]))
        guard case .askForAnswer(let verdicts) = loop.plan([call("quiz_card")], maxRounds: 8, quizIsComplete: true) else { return XCTFail() }
        XCTAssertEqual(verdicts, [.refuse(AgentLoop.quizDoneMessage, nil)])
    }

    func testStreamReportsTruncation() throws {
        var parser = StreamEventParser(format: .sse)
        XCTAssertEqual(try parser.consume(line: #"data: {"choices":[{"delta":{"content":"a"},"finish_reason":"length"}]}"#), [.content("a"), .truncated])
        var normal = StreamEventParser(format: .sse)
        XCTAssertEqual(try normal.consume(line: #"data: {"choices":[{"delta":{"content":"a"},"finish_reason":"stop"}]}"#), [.content("a")])
        var ollama = StreamEventParser(format: .ndjson)
        XCTAssertTrue(try ollama.consume(line: #"{"message":{"content":"x"},"done":true,"done_reason":"length"}"#).contains(.truncated))
    }

    // MARK: Quiz

    func testQuizCountIsReadFromTheRequest() {
        XCTAssertEqual(QuizProgress.requestedCount("Frag mich mit genau 3 Multiple-Choice-Fragen zur Glykolyse ab"), 3)
        XCTAssertEqual(QuizProgress.requestedCount("Stell mir fünf Fragen zum Herz"), 5)
        XCTAssertEqual(QuizProgress.requestedCount("Quiz me with 4 questions"), 4)
        XCTAssertEqual(QuizProgress.requestedCount("/quiz 6 Niere"), 6)
        XCTAssertNil(QuizProgress.requestedCount("Frag mich zur Glykolyse ab"))
        XCTAssertNil(QuizProgress.requestedCount("Ich habe 2 Stunden Zeit"))
    }

    func testAppCountsQuizAnswers() {
        func card(_ selected: Int?) -> ChatMessage {
            var message = ChatMessage(role: "assistant", content: "")
            message.quizCard = QuizCard(question: "Q", options: ["a", "b"], correctIndex: 0, selectedIndex: selected)
            return message
        }
        let answer = ChatMessage(role: "user", content: "Meine Antwort auf „Q“: A) a (richtig)")
        var messages = [ChatMessage(role: "user", content: "Frag mich mit 2 Fragen ab"), card(0)]
        var progress = QuizProgress(messages: messages)
        XCTAssertEqual(progress, QuizProgress(target: 2, answered: 1, right: 1))
        XCTAssertTrue(progress.note(tool: true).contains("quiz_card für Frage 2 von 2"))
        messages += [answer, card(1)]
        progress = QuizProgress(messages: messages)
        XCTAssertTrue(progress.isComplete)
        XCTAssertTrue(progress.note(tool: true).contains("keine weitere Frage"))
        messages += [answer, ChatMessage(role: "user", content: "Danke, jetzt etwas anderes.")]
        XCTAssertEqual(QuizProgress(messages: messages).answered, 0, "neue Frage, neuer Zähler")
    }

    // MARK: Absicht

    func testIntentIsStrict() {
        func intent(_ text: String, output: Bool = false, document: Bool = false) -> TaskIntent { .detect(text, hasOutput: output, hasDocument: document) }
        for text in ["Zeichne mir eine Sinuskurve", "Mach mir ein Diagramm zur Enzymkinetik", "Plot the sine function", "Zeig mir den Verlauf als Grafik"] { XCTAssertEqual(intent(text), .chart, text) }
        for text in ["Baue mir eine interaktive Simulation der Kurve", "Create an interactive demo with a slider"] { XCTAssertEqual(intent(text), .interactive, text) }
        for text in ["Was ist Osmose?", "Was zeigt diese Grafik?", "Warum steigt die Kurve?", "Erstelle ein Flussdiagramm der Glykolyse", "Schreib mir Python-Code für ein Diagramm",
                     "Wodurch zeichnet sich ein Enzym aus?", "Such den Fehler in meiner Rechnung", "Mach die Erklärung kürzer", ""] { XCTAssertEqual(intent(text), .none, text) }
        XCTAssertEqual(intent("Berechne den pH-Wert einer 0,05-molaren Säure"), .compute)
        XCTAssertEqual(intent("Wie berechnet man den pH-Wert?"), .none)
        XCTAssertEqual(TaskIntent.detect("Wie hoch ist die mittlere Geschwindigkeit in Gruppe A?", hasData: true), .compute)
        XCTAssertEqual(intent("Wie hoch ist der Mount Everest?"), .none)
        XCTAssertEqual(TaskIntent.detect("Lies die gespeicherte werte.csv wieder ein und nenne mir die Summe.", hasData: true), .compute)
        XCTAssertEqual(intent("Was ist eine datei.csv?"), .none, "ohne Datei nur eine Frage")
        XCTAssertEqual(intent("Mach die Linie rot", output: true), .change)
        XCTAssertEqual(intent("Fass das Dokument zusammen", document: true), .summary)
        XCTAssertEqual(intent("Fass das zusammen"), .none)
        XCTAssertEqual(intent("Such im Web nach dem Wirkmechanismus von Semaglutid und fasse ihn mit Belegen zusammen."), .search("Wirkmechanismus von Semaglutid"))
        XCTAssertEqual(intent("Such im Web, welche Medikamente als kompetitive Hemmer wirken, und nenne drei mit Belegen."), .search("welche Medikamente als kompetitive Hemmer wirken"))
        XCTAssertEqual(intent("Search the web for semaglutide mechanism"), .search("semaglutide mechanism"))
        guard case .quiz(let topic, let count) = intent("Frag mich mit genau 3 Multiple-Choice-Fragen zur Glykolyse ab und werte am Ende aus.") else { return XCTFail() }
        XCTAssertEqual(topic, "Glykolyse")
        XCTAssertEqual(count, 3)
        XCTAssertEqual(intent("Meine Antwort auf „Zeichne …“: A) x"), .none)
    }

    func testCurveFormulasAreStrict() {
        let names: Set<String> = ["Vmax", "Km"]
        XCTAssertEqual(CurveSimulation.checked("v = Vmax * x / (Km + x)", names: names), "Vmax * x / (Km + x)")
        XCTAssertEqual(CurveSimulation.checked("Vmax * exp(-x^2) + Math.sqrt(x)", names: names), "Vmax * Math.exp(-x**2) + Math.sqrt(x)")
        XCTAssertEqual(CurveSimulation.checked("V_max * exp(-(ln(2) / K_m) * x)", names: names), "Vmax * Math.exp(-(Math.log(2) / Km) * x)")
        for bad in ["alert(x)", "x; fetch('http://a')", "Vmax * y", "Km + 2", "</script>", "x.constructor", ""] { XCTAssertNil(CurveSimulation.checked(bad, names: names), bad) }
        XCTAssertEqual(CurveSimulation.step(0.5, 10), 0.05, accuracy: 1e-9)
        XCTAssertEqual(CurveSimulation.step(10, 200), 1, accuracy: 1e-9)
        let page = CurveSimulation(title: "a</script><b>", xLabel: "x</script>", yLabel: "y", xMin: 0, xMax: 1, sliders: [.init(name: "a", label: "a\"", unit: "", min: 0, max: 1, value: 0.5)],
                                   curves: [.init(label: "", formula: "a * x")]).html
        XCTAssertEqual(page.components(separatedBy: "</script>").count, 2, "Beschriftungen können das Skript nicht beenden")
    }

    func testMissingTopicIsNoticed() {
        for text in ["Kannst du mir dazu eine Grafik machen?", "Mach mir bitte ein Diagramm", "Can you draw me a chart?"] { XCTAssertTrue(TaskIntent.lacksTopic(text), text) }
        for text in ["Zeichne eine Sinuskurve", "Mach mir dazu eine Grafik mit Vmax = 100", "Plot x^2"] { XCTAssertFalse(TaskIntent.lacksTopic(text), text) }
    }

    func testNewTextFilesAreWrittenDirectly() {
        XCTAssertEqual(TaskIntent.newTextFile(in: "Erstelle mir einen Lernplan für 5 Tage zur Biochemie als Datei lernplan.csv."), "lernplan.csv")
        XCTAssertEqual(TaskIntent.newTextFile(in: "Leg eine Datei notizen.md mit drei Stichpunkten zur Diffusion an."), "notizen.md")
        for text in ["Erzeuge mit Python eine Tabelle und speichere sie als werte.csv.", "Ergänze in notizen.md einen Stichpunkt.", "Lies werte.csv ein.", "Erstelle einen Lernplan."] { XCTAssertNil(TaskIntent.newTextFile(in: text), text) }
    }

    func testSilentScriptsCountAsFailed() {
        XCTAssertTrue(ChatViewModel.isSilent(ToolResult(content: "--- AUSGABE (rechnung.py) ---\n(Keine Konsolenausgabe)")))
        XCTAssertFalse(ChatViewModel.isSilent(ToolResult(content: "--- AUSGABE (rechnung.py) ---\n[2, 3, 5]")))
        XCTAssertFalse(ChatViewModel.isSilent(ToolResult(content: "--- AUSGABE (a.py) ---\n(Keine Konsolenausgabe)\n\nNeue oder geänderte Dateien: werte.csv")))
    }

    func testRunnableCodeIsFoundInAnswers() throws {
        let html = "Hier ist sie:\n\n```html\n<!DOCTYPE html>\n<html><body>x</body></html>\n```\n\nBewege den Regler."
        let found = try XCTUnwrap(RunnableCode.find(in: html, intent: .interactive))
        XCTAssertEqual(found.path, "simulation.html")
        XCTAssertEqual(found.answer(showing: [4]), "Hier ist sie:\n\n[B4]\n\nBewege den Regler.")
        let python = "```python\nimport matplotlib.pyplot as plt\nplt.plot([1,2])\nplt.show()\n```\nDie Kurve steigt."
        XCTAssertEqual(RunnableCode.find(in: python, intent: .chart)?.path, "grafik.py")
        XCTAssertNil(RunnableCode.find(in: "```python\nprint(1)\n```", intent: .chart), "nichts zu zeichnen")
        XCTAssertNil(RunnableCode.find(in: "```html\n<div>Teil</div>\n```", intent: .interactive), "nur ein Schnipsel")
        XCTAssertNil(RunnableCode.find(in: "Ohne Code", intent: .chart))
        // „Speichere sie als werte.csv“: Das Modell zeigt nur das Programm und behauptet, die Datei sei da.
        let saving = "```python\nimport pandas as pd\ndf.to_csv(\"werte.csv\", index=False)\n```\nDie Datei wurde angelegt."
        XCTAssertEqual(TaskIntent.detect("Erzeuge mit Python eine Tabelle und speichere sie als werte.csv."), .compute)
        XCTAssertEqual(RunnableCode.find(in: saving, intent: .compute)?.path, "programm.py")
        XCTAssertNil(RunnableCode.find(in: saving, intent: .none), "nur erklärter Code läuft nicht")
        XCTAssertNil(RunnableCode.find(in: "```python\ndef f(x): return x\n```", intent: .compute), "nichts auszuführen")
    }

    func testGuidedMaterialFitsTheWindow() {
        let filler = (0..<400).map { "Absatz \($0): Der Kreislauf wird hier allgemein beschrieben und führt keine Einzelheiten auf." }
        let text = (["Kapitel Niere"] + filler + ["Der Primärharn umfasst täglich 180 Liter."] + filler).joined(separator: "\n\n")
        let excerpt = GuidedPrompts.excerpt(text, question: "Wie viel Primärharn entsteht täglich?", limit: 4_000)
        XCTAssertLessThan(excerpt.count, 4_600)
        XCTAssertTrue(excerpt.contains("180 Liter"))
        let chunks = GuidedPrompts.chunks(text, size: 5_000)
        XCTAssertLessThanOrEqual(chunks.count, 9)
        XCTAssertTrue(chunks.joined().contains("180 Liter"))
        for style in LearningStyle.allCases { XCTAssertLessThan(GuidedPrompts.system(style: style.shortPrompt, date: "22. Dezember 2026").count, 1_200) }
    }

    func testGuidedQuizCardIsChecked() {
        let good = ChatViewModel.quizCards(#"{"question":"Wo?","options":["A) Zytosol","B) Kern","C) Golgi","D) Lysosom"],"correct":1,"explanation":"Dort."}"#).first
        XCTAssertEqual(good.map { Set($0.options) }, ["Zytosol", "Kern", "Golgi", "Lysosom"], "doppelte Buchstaben weg")
        XCTAssertEqual(good?.correctIndex.map { good!.options[$0] }, "Zytosol", "gemischt, die richtige bleibt richtig")
        XCTAssertTrue(ChatViewModel.quizCards(#"{"question":"Wo?","options":["x","x","y","z"],"correct":1,"explanation":""}"#).isEmpty, "doppelte Antworten")
        XCTAssertTrue(ChatViewModel.quizCards(#"{"question":"Wo?","options":["x","y","w","z"],"correct":7,"explanation":""}"#).isEmpty)
        let fixed = ChatViewModel.quizCards(#"{"questions":[{"question":"Was stimmt?","options":["x","y","w","alle genannten"],"correct":4,"explanation":""}]}"#).first
        XCTAssertEqual(fixed?.options.last, "alle genannten", "bezieht sich auf die anderen: nicht mischen")
        let places = (0..<40).compactMap { _ in ChatViewModel.quizCards(#"{"question":"Wo?","options":["a","b","c","d"],"correct":2,"explanation":""}"#).first?.correctIndex }
        XCTAssertGreaterThan(Set(places).count, 1)

        func card(_ text: String) -> QuizCard { QuizCard(question: text, options: ["a", "b"]) }
        let new = ChatViewModel.newCards([card("Wo und mit welchem Ergebnis läuft die Glykolyse ab?"), card("Welches Enzym reguliert die Glykolyse am stärksten?"),
                                          card("Welches Enzym reguliert die Glykolyse stärksten?")], asked: ["Wo läuft die Glykolyse ab und mit welchem Ergebnis?"])
        XCTAssertEqual(new.map(\.question), ["Welches Enzym reguliert die Glykolyse am stärksten?"])
    }

    // MARK: Lange Chats

    /// Erst Werkzeug-Ergebnisse kürzen, dann erst Nachrichten weglassen; der Anfang bleibt dabei stabil.
    func testLongToolResultsAreShortenedBeforeMessagesAreDropped() {
        func turn(_ n: Int, _ size: Int) -> [[String: Any]] {
            [["role": "user", "content": "Frage \(n)"], ["role": "assistant", "content": "", "tool_calls": [["id": "\(n)"]]],
             ["role": "tool", "tool_call_id": "\(n)", "content": "ANFANG " + String(repeating: "x", count: size) + " ENDE"], ["role": "assistant", "content": "Antwort \(n)"]]
        }
        let system: [String: Any] = ["role": "system", "content": "s"]
        let chat = [system] + turn(1, 9_000) + turn(2, 9_000) + turn(3, 9_000) + [["role": "user", "content": "Neue Frage"]]
        XCTAssertEqual(ChatViewModel.trimmedToContextBudget(chat, contextWindow: 32_768, maxTokens: nil).count, chat.count)
        let trimmed = ChatViewModel.trimmedToContextBudget(chat, contextWindow: 6_144, maxTokens: nil)
        XCTAssertEqual(trimmed.count, chat.count, "keine Nachricht fällt weg")
        let results = trimmed.filter { $0["role"] as? String == "tool" }.compactMap { $0["content"] as? String }
        XCTAssertTrue(results.allSatisfy { $0.count < 1_300 && $0.hasPrefix("ANFANG") && $0.hasSuffix("ENDE") })

        let next = chat + [["role": "assistant", "content": "Antwort"], ["role": "user", "content": "Noch eine"]]
        let later = ChatViewModel.trimmedToContextBudget(next, contextWindow: 6_144, maxTokens: nil)
        for (a, b) in zip(trimmed, later) { XCTAssertEqual(NSDictionary(dictionary: a), NSDictionary(dictionary: b), "gleicher Anfang wie bei der vorigen Anfrage") }
    }

    /// Langer Arbeitsgang in einer Frage: frühere Ergebnisse werden kürzer, die letzten bleiben ganz.
    func testManyStepsInOneQuestionStayWithinTheWindow() {
        var chat: [[String: Any]] = [["role": "system", "content": "s"], ["role": "user", "content": "DIE FRAGE"]]
        for n in 0..<8 { chat += [["role": "assistant", "content": ""], ["role": "tool", "content": "\(n)" + String(repeating: "y", count: 5_000)]] }
        let trimmed = ChatViewModel.trimmedToContextBudget(chat, contextWindow: 8_192, maxTokens: nil)
        XCTAssertTrue(trimmed.contains { $0["content"] as? String == "DIE FRAGE" })
        XCTAssertEqual((trimmed.last?["content"] as? String)?.count, 5_001)
        XCTAssertLessThan(trimmed.reduce(0) { $0 + ChatViewModel.estimatedTokens(of: $1) }, 6_200)
    }

    // MARK: Ollama

    func testOllamaGetsFormatOptionsAndContext() throws {
        let profile = EndpointProfile(name: "o", baseURL: "http://h:11434", model: "m", params: .init(), isRemote: false, provider: .ollama)
        let payload = ChatRequestBuilder(profile: profile).payload(messages: [["role": "user", "content": "x"]], purpose: .background(useBackgroundModel: false, disableThinking: false),
                                                                   stream: false, maxTokens: 50, jsonSchema: ("s", ["type": "object"]))
        XCTAssertEqual((payload["format"] as? [String: Any])?["type"] as? String, "object")
        XCTAssertNil(payload["response_format"])
        let options = try XCTUnwrap(payload["options"] as? [String: Any])
        XCTAssertEqual(options["num_predict"] as? Int, 50)
        XCTAssertEqual(options["num_ctx"] as? Int, ChatRequestBuilder.ollamaDefaultContext)
    }

    // MARK: Betriebsart

    func testModeFollowsModelThenDefault() {
        let vm = ChatViewModel()
        let before = vm.modelSettings
        defer { vm.modelSettings = before }
        let profile = EndpointProfile(name: "p", baseURL: "http://h", model: "klein-4b", params: .init(), isRemote: false, provider: .omlx)
        XCTAssertEqual(PersistedSettings.defaults.defaultAnswerMode, .agentic, "Standard")
        vm.defaultAnswerMode = .agentic
        XCTAssertEqual(vm.answerMode(for: profile), .agentic)
        vm.setAnswerMode(.guided, forModel: "klein-4b")
        XCTAssertEqual(vm.answerMode(for: profile), .guided)
        vm.setAnswerMode(nil, forModel: "klein-4b")
        vm.defaultAnswerMode = .textOnly
        XCTAssertEqual(vm.answerMode(for: profile), .textOnly)
    }

    /// Denken: überall an, je Modus abschaltbar, das Modell hat das letzte Wort.
    func testThinkingFollowsModelThenMode() {
        let vm = ChatViewModel()
        defer { vm.modelSettings = [:]; vm.modesWithoutThinking = []; vm.defaultAnswerMode = .agentic }
        vm.modelSettings = [:]
        vm.modesWithoutThinking = []
        XCTAssertTrue(PersistedSettings.defaults.modesWithoutThinking.isEmpty)
        let profile = EndpointProfile(name: "p", baseURL: "http://h", model: "m1", params: .init(), isRemote: false, provider: .omlx)
        func sent() -> Bool? {
            let payload = ChatRequestBuilder(profile: profile).payload(messages: [], purpose: .step, stream: true, defaultThinking: vm.defaultThinking(for: profile))
            return (payload["chat_template_kwargs"] as? [String: Any])?["enable_thinking"] as? Bool
        }
        for mode in AnswerMode.allCases { vm.defaultAnswerMode = mode; XCTAssertNil(sent(), "\(mode): nichts erzwingen") }
        vm.defaultAnswerMode = .guided
        vm.setThinking(false, for: .guided)
        XCTAssertEqual(sent(), false)
        vm.modelSettings[ModelSettings.key(for: "m1")] = { var s = ModelSettings(); s.thinking = .on; return s }()
        XCTAssertEqual(sent(), true, "Einstellung des Modells geht vor")
        vm.modelSettings = [:]
        vm.defaultAnswerMode = .agentic
        XCTAssertNil(sent(), "gilt nur für den einen Modus")
    }

    func testPlainHistoryHasNoToolMessages() {
        let vm = ChatViewModel()
        var tool = call("run_file", result: "sehr langes Ergebnis")
        tool.researchImages = [ResearchImageRef(number: 1, imageID: UUID(), caption: "kurve.png", sourceURL: "verso-plot://x", pageURL: "", domain: "")]
        let history = vm.plainHistory([ChatMessage(role: "user", content: "Zeichne"), ChatMessage(role: "assistant", content: "", toolCalls: [tool]),
                                       ChatMessage(role: "assistant", content: "Hier:\n[B1]\nSie steigt."), ChatMessage(role: "user", content: "Danke")], provider: .omlx)
        XCTAssertEqual(history.map { $0["role"] as? String }, ["user", "assistant", "user"])
        let answer = history[1]["content"] as? String ?? ""
        XCTAssertTrue(answer.contains("Gezeigt: kurve.png") && answer.contains("Sie steigt."), answer)
        XCTAssertFalse(answer.contains("[B1]") || answer.contains("sehr langes"), answer)
    }

    func testModelCheckRecommends() async throws {
        let good = try await ModelCheck.run { messages, _ in
            if messages.contains(where: { $0["role"] as? String == "tool" }) { return ("Bei Frau Marder abgeben.", []) }
            if (messages.last?["content"] as? String)?.contains("Quittung") == true { return ("", [ToolCallInfo(id: "1", index: 0, name: "word_lookup", arguments: #"{"word":"Quittung"}"#)]) }
            return ("Wasser ist H2O, ein Molekül.", [])
        }
        XCTAssertEqual(good.recommendation, .agentic)
        let weak = try await ModelCheck.run { _, _ in ("Ich schaue nach: word_lookup(Quittung)", []) }
        XCTAssertEqual(weak.recommendation, .guided)
    }

    func testIntentReadsPagesAndRunsPrograms() {
        XCTAssertEqual(TaskIntent.detect("Lies die Seite https://de.wikipedia.org/wiki/Osmose und fass sie zusammen."), .read(["https://de.wikipedia.org/wiki/Osmose"]))
        for text in ["Erstelle mir ein PDF mit einer Zusammenfassung zur Osmose", "Schreib mir einen Lernzettel zur Niere als PDF", "Create a one-page PDF about osmosis"] { XCTAssertEqual(TaskIntent.detect(text), .pdf, text) }
        for text in ["Fass das PDF zusammen", "Was steht in dem PDF?", "Erstelle mir Karten aus dem PDF"] { XCTAssertNotEqual(TaskIntent.detect(text, hasDocument: true), .pdf, text) }
        XCTAssertEqual(TaskIntent.detect("Was steht auf www.rki.de?"), .read(["https://www.rki.de"]))
        XCTAssertEqual(TaskIntent.webPages(in: "https://youtu.be/abc und (siehe https://a.org/x)."), ["https://a.org/x"])
        XCTAssertEqual(TaskIntent.detect("Schreib mir ein Python-Programm für Primzahlen, führe es aus und zeig die Ausgabe."), .compute)
        XCTAssertEqual(TaskIntent.detect("Schreib mir ein Python-Programm für Primzahlen."), .none)
        XCTAssertEqual(TaskIntent.detect("Schreib ein JavaScript-Programm und führe es aus."), .none)
        XCTAssertEqual(TaskIntent.detect("Leg eine Datei notizen.md mit drei Stichpunkten an."), .compute)
        XCTAssertEqual(TaskIntent.detect("Wie führt man eine Titration aus?"), .none)
    }
}
