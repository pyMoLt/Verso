import XCTest
@testable import Verso

/// Ganze Abläufe über das ViewModel mit einem Attrappen-Server: agentisch, geführt, Eingreifen, Abbruch.
@MainActor
final class AgentFlowTests: XCTestCase {
    private var vm: ChatViewModel!

    override func setUp() async throws {
        URLProtocol.registerClass(ScriptedServer.self)
        ScriptedServer.reset()
        vm = ChatViewModel()
        vm.autoLabelingEnabled = false
        vm.autoImageToTextEnabled = false
        vm.autoGlossary = false
        let profile = EndpointProfile(name: "Attrappe", baseURL: "http://scripted.test", model: "attrappe", params: .init(), isRemote: false, provider: .omlx)
        vm.profiles = [profile]
        vm.activeProfileID = profile.id
        vm.modelSettings = [:]
        vm.defaultAnswerMode = .agentic
        vm.maxToolRounds = 8
        vm.modesWithoutThinking = []
        ToolRegistry.shared.fileToolsEnabled = true
        vm.syncToolRegistry()
        vm.sessions.insert(ChatSession(title: "Test"), at: 0)
        vm.activeSessionId = vm.sessions[0].id
    }
    override func tearDown() async throws {
        vm.cancelStreaming()
        vm.modelSettings = [:]
        vm.defaultAnswerMode = .agentic
        ChatWorkspace(sessionID: vm.activeSessionId.uuidString).erase()
        URLProtocol.unregisterClass(ScriptedServer.self)
    }

    private func finish(_ seconds: Double = 20) async throws {
        let end = Date().addingTimeInterval(seconds)
        try await Task.sleep(for: .milliseconds(150))
        while vm.isStreaming, Date() < end { try await Task.sleep(for: .milliseconds(30)) }
        XCTAssertFalse(vm.isStreaming, "Antwort wird nicht fertig")
    }
    private var messages: [ChatMessage] { vm.activeSession?.messages ?? [] }
    private var calls: [ToolCallInfo] { messages.flatMap { $0.toolCalls ?? [] } }

    func testWriteThenReadThenAnswer() async throws {
        ScriptedServer.replies = [.tool("write_file", ["path": "a.md", "content": "Hallo Ordner"]), .tool("read_file", ["path": "a.md"]), .text("Fertig: Hallo Ordner")]
        vm.sendMessage(text: "Leg eine Notiz an")
        try await finish()
        XCTAssertEqual(calls.map(\.name), ["write_file", "read_file"])
        XCTAssertTrue(calls[1].result?.contains("Hallo Ordner") == true)
        XCTAssertEqual(vm.turnFiles(for: messages.last!.id).map(\.name), ["a.md"])
        // Jede Folgeanfrage beginnt mit genau dem, was der Server schon kennt.
        let bodies = ScriptedServer.bodies
        XCTAssertEqual(bodies.count, 3)
        for (earlier, later) in zip(bodies, bodies.dropFirst()) {
            let a = earlier["messages"] as! [[String: Any]], b = later["messages"] as! [[String: Any]]
            for (x, y) in zip(a, b) { XCTAssertEqual(NSDictionary(dictionary: x), NSDictionary(dictionary: y)) }
        }
        XCTAssertEqual(NSArray(array: bodies[0]["tools"] as! [Any]), NSArray(array: bodies[2]["tools"] as! [Any]))
    }

    /// Zwei Datei-Aufrufe in einer Runde laufen in der Reihenfolge des Modells.
    func testFileCallsRunInOrder() async throws {
        ScriptedServer.replies = [.tools([("write_file", ["path": "b.md", "content": "eins"]), ("edit_file", ["path": "b.md", "old_text": "eins", "new_text": "zwei"]), ("read_file", ["path": "b.md"])]), .text("ok")]
        vm.sendMessage(text: "x")
        try await finish()
        XCTAssertTrue(calls[2].result?.contains("zwei") == true, calls[2].result ?? "")
    }

    func testCodeInTheAnswerIsShownInPlace() async throws {
        ScriptedServer.replies = [.text("Hier:\n\n```html\n<!DOCTYPE html><html><body><p>Hallo</p></body></html>\n```\n\nProbier es aus.")]
        vm.sendMessage(text: "Baue mir eine interaktive Simulation")
        try await finish()
        XCTAssertEqual(calls.map(\.name), ["run_file"], "die App führt es aus")
        XCTAssertEqual(messages.last { $0.role == "assistant" && !$0.content.isEmpty }?.content, "Hier:\n\n[B1]\n\nProbier es aus.")
        XCTAssertTrue(messages.contains { $0.htmlArtifact != nil })
        XCTAssertEqual(ScriptedServer.bodies.count, 1, "ohne weiteren Modellaufruf")
        XCTAssertEqual(ChatViewModel.placedOutputs(in: Array(messages.dropFirst())).count, 1)
    }

    func testCodeQuestionsStayText() async throws {
        ScriptedServer.replies = [.text("```html\n<!DOCTYPE html><html><body></body></html>\n```")]
        vm.sendMessage(text: "Schreib mir den Code für eine interaktive HTML-Seite")
        try await finish()
        XCTAssertTrue(calls.isEmpty)
    }

    func testTruncatedAnswerOffersToContinue() async throws {
        ScriptedServer.replies = [.cut("Das ist ein lang"), .text("er Text.")]
        vm.sendMessage(text: "x")
        try await finish()
        let last = try XCTUnwrap(messages.last)
        XCTAssertEqual(last.stopNote, .truncated)
        vm.continueAnswer(messageId: last.id)
        try await finish()
        XCTAssertNil(messages.first { $0.id == last.id }?.stopNote)
        XCTAssertEqual(messages.last?.content, "er Text.")
    }

    /// Nachricht während der Werkzeugarbeit: kommt vor dem nächsten Schritt beim Modell an.
    func testMessageDuringWorkIsPutBetweenSteps() async throws {
        ScriptedServer.replies = [.tool("write_file", ["path": "c.md", "content": "x"]), .text("Auf Englisch: done")]
        ScriptedServer.delay = 0.4
        vm.sendMessage(text: "x")
        try await Task.sleep(for: .milliseconds(120))
        vm.enqueueMessage(text: "Bitte auf Englisch")
        try await finish()
        let second = ScriptedServer.bodies[1]["messages"] as! [[String: Any]]
        XCTAssertEqual(second.last?["content"] as? String, "Bitte auf Englisch")
        XCTAssertTrue(vm.queuedMessages.isEmpty)
        XCTAssertEqual(messages.filter { $0.role == "user" }.count, 2)
    }

    func testAnswerNowEndsToolWork() async throws {
        ScriptedServer.replies = [.tool("write_file", ["path": "d.md", "content": "x"]), .text("Kurze Antwort")]
        ScriptedServer.delay = 0.4
        vm.sendMessage(text: "x")
        try await Task.sleep(for: .milliseconds(150))
        vm.answerNow()
        try await finish()
        XCTAssertEqual(messages.last?.content, "Kurze Antwort")
        XCTAssertNil(calls.first?.result?.range(of: "Gespeichert"), "nach dem Klick wird nichts mehr ausgeführt")
    }

    func testStopLeavesNothingRunning() async throws {
        ScriptedServer.replies = [.tool("write_file", ["path": "e.md", "content": "x"]), .text("nie")]
        ScriptedServer.delay = 0.3
        vm.sendMessage(text: "x")
        try await Task.sleep(for: .milliseconds(100))
        vm.cancelStreaming()
        try await Task.sleep(for: .milliseconds(900))
        XCTAssertFalse(vm.isStreaming)
        XCTAssertFalse(messages.contains { $0.content == "nie" })
        XCTAssertTrue(calls.allSatisfy { $0.result != nil }, "kein Schritt dreht sich weiter")
    }

    func testAskUserWaitsAndTakesTheAnswer() async throws {
        ScriptedServer.replies = [.tool("ask_user", ["question": "Wann ist die Prüfung?", "options": ["Januar", "Februar"]]), .text("Dann planen wir bis Januar.")]
        vm.sendMessage(text: "Mach mir einen Lernplan")
        try await finish()
        let card = try XCTUnwrap(messages.last { $0.quizCard != nil })
        XCTAssertEqual(card.quizCard?.isQuestionToUser, true)
        vm.answerQuizCard(messageId: card.id, optionIndex: 0, freeText: nil)
        try await finish()
        XCTAssertEqual(messages.last { $0.role == "user" }?.content, "Januar")
        XCTAssertEqual(messages.last?.content, "Dann planen wir bis Januar.")
    }

    /// Das Modell kündigt die nächste Frage nur an: Die App zeigt die Karte.
    func testForgottenQuizCardIsAddedByTheApp() async throws {
        ScriptedServer.replies = [.tool("quiz_card", ["question": "Eins?", "options": ["a", "b"], "correct_option": 1]), .text("Richtig!\n\n**Frage 2 von 2**"),
                                  .text(#"{"question":"Zwei?","options":["a","b","c","d"],"correct":2,"explanation":"Darum."}"#), .text("Beide richtig.")]
        vm.sendMessage(text: "Frag mich mit 2 Fragen zur Glykolyse ab")
        try await finish()
        vm.answerQuizCard(messageId: try XCTUnwrap(messages.last { $0.quizCard != nil }).id, optionIndex: 0, freeText: nil)
        try await finish()
        XCTAssertEqual(messages.compactMap(\.quizCard).map(\.question), ["Eins?", "Zwei?"])
        vm.answerQuizCard(messageId: try XCTUnwrap(messages.last { $0.quizCard != nil }).id, optionIndex: 1, freeText: nil)
        try await finish()
        XCTAssertEqual(messages.compactMap(\.quizCard).count, 2, "nach der letzten Frage kommt keine weitere")
        XCTAssertEqual(messages.last?.content, "Beide richtig.")
    }

    // MARK: Geführt und Nur Text

    /// „Training aus Fehlern“ stellt auch ohne eigene Werkzeuge Abfragekarten, so viele wie offene Fehler.
    func testMistakeTrainingShowsCardsInEveryMode() async throws {
        var first = MistakeEntry(kind: .quiz, question: "Wo läuft die Glykolyse ab?"); first.correctAnswer = "Zytosol"
        var second = MistakeEntry(kind: .quiz, question: "Was ist Km?"); second.correctAnswer = "Halbsättigung"
        for mode in [AnswerMode.guided, .textOnly] {
            vm.defaultAnswerMode = mode
            vm.mistakes = [first, second]
            ScriptedServer.bodies = []
            ScriptedServer.replies = [.text(#"{"questions":[{"question":"In welchem Raum der Zelle?","options":["Zytosol","Kern","Matrix","Golgi"],"correct":1,"explanation":"Darum."},{"question":"Was sagt Km?","options":["a","b","c","d"],"correct":2,"explanation":"Darum."}]}"#)]
            vm.startMistakeTraining()
            try await finish()
            XCTAssertEqual(messages.compactMap(\.quizCard).map(\.question), ["In welchem Raum der Zelle?"], "\(mode)")
            XCTAssertEqual(QuizProgress(messages: messages).target, 2, "\(mode)")
            let sent = String(describing: ScriptedServer.bodies.first?["messages"] ?? "")
            XCTAssertTrue(sent.contains("Halbs"), "das Modell bekommt die Fehler: \(mode)")
        }
    }

    /// Denkt das Modell, darf keine Obergrenze mitgehen – sie schnitte die Antwort nach dem Denken ab.
    func testBackgroundJobsLimitLengthOnlyWithoutThinking() async throws {
        ScriptedServer.replies = [.text("{}"), .text("{}")]
        vm.disableThinkingForBackgroundJobs = false
        _ = await vm.sendInvisiblePrompt("x", context: [], useBackgroundJobModel: true, maxTokens: 900)
        XCTAssertNil(ScriptedServer.bodies.last?["max_tokens"])
        vm.disableThinkingForBackgroundJobs = true
        _ = await vm.sendInvisiblePrompt("x", context: [], useBackgroundJobModel: true, maxTokens: 900)
        XCTAssertEqual(ScriptedServer.bodies.last?["max_tokens"] as? Int, 900)
    }

    /// „Erstelle ein PDF“ im geführten Modus: Text im Chat, die Datei darunter.
    func testGuidedPDFHangsUnderTheAnswer() async throws {
        vm.defaultAnswerMode = .guided
        ScriptedServer.replies = [.text("# Osmose für Prüflinge\n\n- größerer Druck")]
        vm.sendMessage(text: "Erstelle mir ein PDF zur Osmose")
        try await finish()
        for _ in 0..<100 where messages.last?.toolCalls == nil { try await Task.sleep(nanoseconds: 100_000_000) }
        XCTAssertEqual(messages.last?.content, "# Osmose für Prüflinge\n\n- größerer Druck")
        XCTAssertEqual(messages.last?.toolCalls?.first?.files?.first?.name, "Osmose für Prüflinge.pdf")
    }

    /// Skript läuft, zeichnet aber nichts: Das merkt die App und lässt nachbessern.
    func testGuidedChartWithoutAnImageIsRepaired() async throws {
        try XCTSkipUnless(PythonEnvironmentInstaller.isReady, "Python-Umgebung fehlt")
        vm.defaultAnswerMode = .guided
        ScriptedServer.replies = [.text("```python\nx = 1\n```"), .text("```python\nimport matplotlib.pyplot as plt\nplt.plot([1,2])\nplt.savefig('grafik.png')\n```"), .text("Die Kurve steigt.")]
        vm.sendMessage(text: "Zeichne eine Gerade")
        try await finish()
        XCTAssertEqual(messages.last?.content, "[B1]\n\nDie Kurve steigt.")
        XCTAssertTrue(((ScriptedServer.bodies[1]["messages"] as? [[String: Any]])?.last?["content"] as? String)?.contains("keine Grafik") == true)
    }

    /// Stopp mitten in einem geführten Schritt.
    func testStopDuringAGuidedStep() async throws {
        vm.defaultAnswerMode = .guided
        ScriptedServer.replies = [.text("```python\nimport matplotlib.pyplot as plt\nplt.plot([1,2])\n```"), .text("nie")]
        ScriptedServer.delay = 0.4
        vm.sendMessage(text: "Zeichne eine Sinuskurve")
        try await Task.sleep(for: .milliseconds(150))
        vm.cancelStreaming()
        try await Task.sleep(for: .milliseconds(900))
        XCTAssertFalse(vm.isStreaming)
        XCTAssertFalse(messages.contains { $0.content == "nie" })
        XCTAssertTrue(calls.allSatisfy { $0.result != nil })
    }

    func testGuidedSendsNoToolsAndAShortPrompt() async throws {
        vm.defaultAnswerMode = .guided
        ScriptedServer.replies = [.text("Osmose ist …")]
        vm.sendMessage(text: "Was ist Osmose?")
        try await finish()
        XCTAssertNil(ScriptedServer.bodies[0]["tools"])
        XCTAssertNil((ScriptedServer.bodies[0]["chat_template_kwargs"] as? [String: Any])?["enable_thinking"], "Denken bleibt an")
        let system = (ScriptedServer.bodies[0]["messages"] as! [[String: Any]])[0]["content"] as! String
        XCTAssertLessThan(system.count, 1_500)
        XCTAssertEqual(vm.guidedFollowUps(for: messages.last!).contains(.quiz), true)
    }

    func testGuidedRepairsBrokenOutputInvisibly() async throws {
        vm.defaultAnswerMode = .guided
        ScriptedServer.replies = [.text(#"{"is_curve":false}"#), .text("```html\n<!DOCTYPE html><html><body><script>nichtDa()</script></body></html>\n```"),
                                  .text("```html\n<!DOCTYPE html><html><body><script>var a = 1</script></body></html>\n```"),
                                  .text("Bewege den Regler.")]
        vm.sendMessage(text: "Baue mir eine interaktive Simulation der Osmose")
        try await finish()
        XCTAssertEqual(ScriptedServer.bodies.count, 4, "Kurve?, Code, eine Korrektur, Erklärung")
        XCTAssertEqual(messages.last { $0.role == "assistant" && !$0.content.isEmpty }?.content, "[B1]\n\nBewege den Regler.")
        XCTAssertEqual(messages.filter { $0.htmlArtifact != nil }.count, 1)
        XCTAssertFalse(calls[0].result?.contains(CodingTool.htmlScriptErrorPrefix) ?? true)
    }

    func testGuidedQuizAsksExactlyTheRequestedNumber() async throws {
        vm.defaultAnswerMode = .guided
        func question(_ text: String) -> String { "{\"question\":\"\(text)\",\"options\":[\"a\",\"b\",\"c\",\"d\"],\"correct\":1,\"explanation\":\"Darum.\"}" }
        ScriptedServer.replies = [.text("{\"questions\":[\(question("Wo läuft sie ab?")),\(question("Welches Enzym steuert?"))]}"), .text("PFK-1 steuert.")]
        vm.sendMessage(text: "Frag mich mit 2 Fragen zur Glykolyse ab")
        try await finish()
        for isRight in [true, false] {
            let open = try XCTUnwrap(messages.last { $0.quizCard?.isAnswered == false })
            let correct = try XCTUnwrap(open.quizCard?.correctIndex)
            vm.answerQuizCard(messageId: open.id, optionIndex: isRight ? correct : (correct + 1) % 4, freeText: nil)
            try await finish()
        }
        XCTAssertEqual(ScriptedServer.bodies.count, 2, "die zweite Frage lag schon bereit")
        XCTAssertEqual(messages.compactMap(\.quizCard).count, 2)
        let summary = messages.last?.content ?? ""
        XCTAssertTrue(summary.contains("1 von 2") || summary.contains("1 of 2"), summary)
        XCTAssertTrue(summary.contains("- ✓ Wo läuft sie ab?") && summary.contains("- ✗ Welches Enzym steuert?") && summary.hasSuffix("PFK-1 steuert."), summary)
        let last = ScriptedServer.bodies.last!["messages"] as! [[String: Any]]
        let review = last.last?["content"] as? String ?? ""
        XCTAssertTrue(review.contains("Welches Enzym steuert?") && !review.contains("Wo läuft sie ab?"), "nur das Falsche geht ans Modell")
        XCTAssertNil(ScriptedServer.bodies[0]["response_format"], "mit Denken frei, sonst denkt oMLX nicht")
    }

    /// Alles richtig: Die Auswertung braucht kein Modell.
    func testPerfectGuidedQuizEndsWithoutTheModel() async throws {
        vm.defaultAnswerMode = .guided
        ScriptedServer.replies = [.text(#"{"questions":[{"question":"Wo?","options":["a","b","c","d"],"correct":1,"explanation":"x"}]}"#)]
        vm.sendMessage(text: "Frag mich mit 1 Frage zur Niere ab")
        try await finish()
        let card = try XCTUnwrap(messages.last { $0.quizCard != nil })
        vm.answerQuizCard(messageId: card.id, optionIndex: card.quizCard?.correctIndex, freeText: nil)
        try await finish()
        XCTAssertEqual(ScriptedServer.bodies.count, 1)
        XCTAssertTrue(messages.last?.content.contains("- ✓ Wo?") == true)
    }

    /// Unlesbares JSON: zweiter Versuch mit festem Format. Ohne Denken gilt es sofort.
    func testFormatIsForcedOnlyWhenNeeded() async throws {
        vm.defaultAnswerMode = .guided
        let card = #"{"questions":[{"question":"Wo?","options":["a","b","c","d"],"correct":1,"explanation":"x"}]}"#
        ScriptedServer.replies = [.text("Gern, hier eine Frage …"), .text(card)]
        vm.sendMessage(text: "Frag mich mit 1 Frage zur Niere ab")
        try await finish()
        XCTAssertEqual(ScriptedServer.bodies.map { $0["response_format"] != nil }, [false, true])
        XCTAssertEqual(messages.compactMap(\.quizCard).count, 1)

        ScriptedServer.reset()
        vm.setThinking(false, for: .guided)
        defer { vm.setThinking(true, for: .guided) }
        ScriptedServer.replies = [.text(card.replacingOccurrences(of: "Wo?", with: "Warum steigt der Druck?"))]
        vm.sendMessage(text: "Frag mich mit 1 Frage zur Leber ab")
        try await finish()
        XCTAssertEqual(ScriptedServer.bodies.map { $0["response_format"] != nil }, [true])
    }

    /// Während eines geführten Schritts ist der Gedankengang zu sehen.
    func testGuidedStepShowsThinking() async throws {
        vm.defaultAnswerMode = .guided
        ScriptedServer.replies = [.text(#"{"is_curve":false}"#), .thinking("Ich brauche Regler.", "```html\n<!DOCTYPE html><html><body>x</body></html>\n```"), .text("Bewege den Regler.")]
        vm.sendMessage(text: "Baue mir eine interaktive Simulation der Osmose")
        try await finish()
        XCTAssertEqual(messages.first { $0.toolCalls != nil }?.thinking, "Ich brauche Regler.")
        XCTAssertEqual(messages.last { $0.role == "assistant" && !$0.content.isEmpty }?.content, "[B1]\n\nBewege den Regler.")
    }

    func testGuidedBuildsCurvesItself() async throws {
        vm.defaultAnswerMode = .guided
        ScriptedServer.replies = [.text(#"{"is_curve":true,"title":"Michaelis-Menten","x_label":"[S] in mM","y_label":"v","x_min":0,"x_max":20,"sliders":[{"name":"Vmax","label":"Vmax","unit":"µM/s","min":10,"max":200,"value":100},{"name":"Km","label":"Km","unit":"mM","min":0.5,"max":10,"value":2}],"curves":[{"label":"v","formula":"v = Vmax * x / (Km + x)"}]}"#),
                                  .text("Schiebe Km nach rechts.")]
        vm.sendMessage(text: "Baue mir eine interaktive Simulation der Michaelis-Menten-Kurve")
        try await finish()
        XCTAssertEqual(ScriptedServer.bodies.count, 2)
        XCTAssertFalse(calls[0].result?.contains(CodingTool.htmlScriptErrorPrefix) ?? true, calls[0].result ?? "")
        XCTAssertTrue(messages.contains { $0.htmlArtifact?.contains("Vmax * x / (Km + x)") == true })
    }

    /// Bleibt die Ausgabe kaputt, sieht der Nutzer sie nicht, bekommt aber eine Erklärung.
    func testGuidedHidesOutputThatStaysBroken() async throws {
        vm.defaultAnswerMode = .guided
        let broken = ScriptedServer.Reply.text("```html\n<!DOCTYPE html><html><body><script>nichtDa()</script></body></html>\n```")
        ScriptedServer.replies = [.text(#"{"is_curve":false}"#), broken, broken, broken, .text("In Worten: …")]
        vm.sendMessage(text: "Baue mir eine interaktive Simulation der Osmose")
        try await finish()
        XCTAssertFalse(messages.contains { $0.htmlArtifact != nil })
        XCTAssertEqual(messages.last?.content, "In Worten: …")
    }

    func testGuidedAsksForAMissingTopic() async throws {
        vm.defaultAnswerMode = .guided
        ScriptedServer.replies = [.text(#"{"is_curve":false}"#), .text("```html\n<!DOCTYPE html><html><body>x</body></html>\n```"), .text("So geht Osmose.")]
        vm.sendMessage(text: "Bau mir dazu eine interaktive Simulation")
        try await finish()
        let card = try XCTUnwrap(messages.last { $0.quizCard != nil })
        XCTAssertTrue(ScriptedServer.bodies.isEmpty, "fragt ohne Modell")
        vm.answerQuizCard(messageId: card.id, optionIndex: nil, freeText: "Osmose")
        try await finish()
        XCTAssertTrue(messages.contains { $0.htmlArtifact != nil }, "macht nach der Antwort weiter")
        XCTAssertEqual(ScriptedServer.bodies.count, 3)
    }

    func testTextOnlyRunsNothing() async throws {
        vm.defaultAnswerMode = .textOnly
        ScriptedServer.replies = [.text("```html\n<!DOCTYPE html><html><body></body></html>\n```")]
        vm.sendMessage(text: "Baue mir eine interaktive Simulation")
        try await finish()
        XCTAssertEqual(ScriptedServer.bodies.count, 1)
        XCTAssertTrue(calls.isEmpty)
        XCTAssertTrue(vm.guidedFollowUps(for: messages.last!).isEmpty)
    }

    /// Ein Chat mit Werkzeugaufrufen geht an ein Modell ohne Werkzeuge.
    func testSwitchingModeMidChat() async throws {
        ScriptedServer.replies = [.tool("write_file", ["path": "f.md", "content": "x"]), .text("Gespeichert."), .text("Weiter")]
        vm.sendMessage(text: "Notiz")
        try await finish()
        vm.defaultAnswerMode = .guided
        vm.sendMessage(text: "Und jetzt?")
        try await finish()
        let roles = (ScriptedServer.bodies.last!["messages"] as! [[String: Any]]).map { $0["role"] as! String }
        XCTAssertFalse(roles.contains("tool"))
        XCTAssertEqual(messages.first { $0.toolCalls != nil }?.toolCalls?.count, 1, "Gespeichertes bleibt")
    }
}

/// Antwortet der Reihe nach mit vorbereiteten Streams und merkt sich die Anfragen.
final class ScriptedServer: URLProtocol {
    enum Reply {
        case text(String), cut(String), thinking(String, String), tool(String, [String: Any]), tools([(String, [String: Any])])
    }
    nonisolated(unsafe) static var replies: [Reply] = []
    nonisolated(unsafe) static var bodies: [[String: Any]] = []
    nonisolated(unsafe) static var delay = 0.0
    /// Angesprochene Server und das verlangte Modell, in Reihenfolge.
    nonisolated(unsafe) static var asked: [String] = []
    /// Diese Server sind aus.
    nonisolated(unsafe) static var offline: Set<String> = []
    /// Lehnt jede Anfrage mit einem dieser Felder ab.
    nonisolated(unsafe) static var unknownFields: Set<String> = []
    private static let lock = NSLock()
    private var stopped = false

    static func reset() { lock.withLock { replies = []; bodies = []; delay = 0; asked = []; offline = []; unknownFields = [] } }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host?.hasSuffix("scripted.test") == true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let host = request.url?.host ?? ""
        guard !Self.lock.withLock({ Self.offline.contains(host) }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        guard request.url?.path.hasSuffix("chat/completions") == true else { return send(Data(#"{"data":[]}"#.utf8)) }
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 65_536)
            while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: buffer.count); if n <= 0 { break }; data.append(buffer, count: n) }
            stream.close()
        }
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if Self.lock.withLock({ !Self.unknownFields.isDisjoint(with: body.keys) }) {
            return send(Data(#"{"detail":"Extra inputs are not permitted"}"#.utf8), status: 422)
        }
        Self.lock.withLock { Self.asked.append("\(host)/\(body["model"] ?? "")") }
        let (reply, wait): (Reply?, Double) = Self.lock.withLock { Self.bodies.append(body); return (Self.replies.isEmpty ? nil : Self.replies.removeFirst(), Self.delay) }
        let streams = body["stream"] as? Bool == true
        DispatchQueue.global().asyncAfter(deadline: .now() + wait) { [self] in
            guard !stopped else { return }
            send(Self.render(reply ?? .text("(keine Antwort vorbereitet)"), streams: streams))
        }
    }

    private func send(_ data: Data, status: Int = 200) {
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { stopped = true }

    private static func render(_ reply: Reply, streams: Bool) -> Data {
        var message: [String: Any] = [:], reason = "stop"
        switch reply {
        case .text(let text): message["content"] = text
        case .thinking(let thought, let text): message["reasoning_content"] = thought; message["content"] = text
        case .cut(let text): message["content"] = text; reason = "length"
        case .tool(let name, let args): message["tool_calls"] = toolCalls([(name, args)]); reason = "tool_calls"
        case .tools(let list): message["tool_calls"] = toolCalls(list); reason = "tool_calls"
        }
        let object: [String: Any] = ["choices": [[streams ? "delta" : "message": message, "finish_reason": reason]]]
        let json = String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        return Data((streams ? "data: \(json)\n\ndata: [DONE]\n\n" : json).utf8)
    }
    private static func toolCalls(_ list: [(String, [String: Any])]) -> [[String: Any]] {
        list.enumerated().map { index, item in
            ["index": index, "id": "call_\(UUID().uuidString.prefix(6))", "type": "function",
             "function": ["name": item.0, "arguments": String(decoding: try! JSONSerialization.data(withJSONObject: item.1, options: .sortedKeys), as: UTF8.self)]]
        }
    }
}
