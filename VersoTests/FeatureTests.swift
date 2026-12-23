import XCTest
import AppKit
import JavaScriptCore
import PDFKit
import WebKit
import SwiftUI
@testable import Verso

/// Einzelne Funktionen quer durch die App.
@MainActor
final class FeatureTests: XCTestCase {
    private let now = Date()

    private func card(_ front: String, _ topic: UUID?, new: Bool = false, hoursAgo: Double = 1) -> Flashcard {
        var card = Flashcard(front: front, back: "Antwort zu \(front)", dueDate: now.addingTimeInterval(-hoursAgo * 3600), topicId: topic)
        if !new { card.stability = 3; card.repetitionCount = 1 }
        return card
    }

    private func model(_ topics: [Topic]) -> ChatViewModel {
        let vm = ChatViewModel()
        vm.sessions = []; vm.archivedSessions = []; vm.trashedSessions = []; vm.trashedTopics = []
        vm.cards = []; vm.trashedCards = []; vm.reviewLog = []; vm.mistakes = []; vm.topics = topics
        return vm
    }

    func testDeletedCardWaitsInTrashAndComesBackWithItsProgress() {
        let bio = Topic(name: "Biochemie", color: .violet), vm = model([bio])
        var learned = card("A", bio.id); learned.lapses = 2
        vm.cards = [learned, card("B", bio.id)]
        vm.deleteCards([learned.id])
        XCTAssertEqual(vm.cards.map(\.front), ["B"])
        XCTAssertEqual(CardTrashStore.load().map(\.card.front), ["A"], "übersteht einen Neustart")
        XCTAssertEqual(vm.trashedCards[0].daysLeft(), 30)

        vm.restoreTrashedCards([learned.id])
        XCTAssertTrue(vm.trashedCards.isEmpty)
        XCTAssertEqual(vm.cards.first { $0.id == learned.id }?.lapses, 2)
        XCTAssertEqual(vm.cards.first { $0.id == learned.id }?.topicId, bio.id)
        XCTAssertTrue(CardTrashStore.load().isEmpty)
    }

    func testCardOfDeletedTopicReturnsWithoutTopic() {
        let vm = model([])
        vm.trashedCards = [TrashedCard(card: card("A", UUID()))]
        vm.restoreTrashedCards(Set(vm.trashedCards.map(\.id)))
        XCTAssertNil(vm.cards[0].topicId)
    }

    func testTrashIsEmptiedAfterThirtyDaysAndUndoLeavesNothing() {
        let vm = model([])
        let old = card("alt", nil), fresh = card("neu", nil), undone = card("Rückgängig", nil)
        vm.cards = [old, fresh, undone]
        vm.deleteCards([old.id], now: now.addingTimeInterval(-31 * 86_400))
        vm.deleteCards([fresh.id], now: now.addingTimeInterval(-29 * 86_400))
        vm.deleteCards([undone.id], permanently: true)
        vm.purgeExpiredCards()
        XCTAssertEqual(vm.trashedCards.map(\.card.front), ["neu"])
    }

    func testImageOfTrashedCardIsStillReferenced() {
        let vm = model([]), image = UUID()
        var picture = card("Bild", nil); picture.imageID = image
        vm.cards = [picture]
        vm.deleteCards([picture.id])
        XCTAssertTrue(DeckStore.referencedImageIDs().contains(image))
        vm.deleteTrashedCardsPermanently([picture.id])
        XCTAssertFalse(DeckStore.referencedImageIDs().contains(image))
    }

    func testReviewLimitHoldsCardsBackAndCountsToday() {
        var bio = Topic(name: "Biochemie", color: .violet)
        bio.reviewsPerDay = 2
        let vm = model([bio])
        vm.cards = (1...5).map { card("\($0)", bio.id, hoursAgo: Double(10 - $0)) }
        XCTAssertEqual(vm.studyQueue(.all).map(\.front), ["1", "2"], "älteste zuerst")
        XCTAssertEqual(vm.heldBackByLimit(.topic(bio.id)), 3)
        vm.reviewLog = [ReviewLogEntry(date: Date(), cardId: UUID(), topicId: bio.id, rating: "good", wasNew: false, seconds: 3)]
        XCTAssertEqual(vm.studyQueue(.all).count, 1)
        vm.topics[0].reviewsPerDay = nil
        XCTAssertEqual(vm.studyQueue(.all).count, 5)
        XCTAssertEqual(vm.heldBackByLimit(.all), 0)
    }

    func testLimitsInputAndOldTopicFiles() throws {
        var bio = Topic(name: "Biochemie", color: .violet); bio.reviewsPerDay = 50
        XCTAssertEqual(TopicPrompt.parseLimits(new: " 12 ", reviews: "80", fallback: bio).new, 12)
        XCTAssertEqual(TopicPrompt.parseLimits(new: "12", reviews: "80", fallback: bio).reviews, 80)
        XCTAssertNil(TopicPrompt.parseLimits(new: "12", reviews: " ", fallback: bio).reviews)
        XCTAssertEqual(TopicPrompt.parseLimits(new: "viel", reviews: "x", fallback: bio).new, 20)
        XCTAssertEqual(TopicPrompt.parseLimits(new: "viel", reviews: "x", fallback: bio).reviews, 50)
        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(bio)) as! [String: Any]
        object["reviewsPerDay"] = nil
        XCTAssertNil(try JSONDecoder().decode(Topic.self, from: JSONSerialization.data(withJSONObject: object)).reviewsPerDay)
    }

    func testTopicSymbolsExistOnThisMac() {
        for symbol in TopicSymbol.allCases {
            XCTAssertNotNil(NSImage(systemSymbolName: symbol.rawValue, accessibilityDescription: nil), symbol.rawValue)
        }
    }

    func testSidebarSearchLeadsToCards() {
        let vm = model([])
        vm.cards = [card("Glykolyse", nil), card("Niere", nil)]
        XCTAssertEqual(vm.cardSearchHits("glyko"), 1)
        XCTAssertEqual(vm.cardSearchHits("antwort"), 2, "auch die Rückseite")
        XCTAssertEqual(vm.cardSearchHits("  "), 0)
        vm.showCards(matching: "glyko")
        XCTAssertEqual(vm.route, .learn(.cards))
        XCTAssertEqual(vm.cardBrowserSearch, "glyko")
    }

    func testMistakeBecomesOneCardInItsTopic() {
        let bio = Topic(name: "Biochemie", color: .violet), vm = model([bio])
        var entry = MistakeEntry(kind: .quiz, question: "Was ist Km?")
        entry.correctAnswer = "Halbsättigung"; entry.explanation = "Bei v = Vmax/2"; entry.topicId = bio.id
        XCTAssertNotNil(vm.addCard(from: entry))
        XCTAssertNil(vm.addCard(from: entry), "keine doppelte Karte")
        XCTAssertEqual(vm.cards.map(\.back), ["Halbsättigung\n\nBei v = Vmax/2"])
        XCTAssertEqual(vm.cards[0].topicId, bio.id)
    }

    func testDictationJoinsText() {
        XCTAssertEqual(DictationButton.append("Welt", to: ""), "Welt")
        XCTAssertEqual(DictationButton.append("Welt", to: "Hallo"), "Hallo Welt")
        XCTAssertEqual(DictationButton.append("Welt", to: "Hallo\n"), "Hallo\nWelt")
    }

    func testMenuKnowsWhatCanBeRead() {
        let vm = model([])
        vm.readAloudEnabled = true
        let session = ChatSession(title: "x", messages: [ChatMessage(role: "assistant", content: "Erste"), ChatMessage(role: "user", content: "?"), ChatMessage(role: "assistant", content: " ")])
        vm.sessions = [session]; vm.activeSessionId = session.id
        XCTAssertEqual(vm.lastReadableAnswerId, session.messages[0].id)
        vm.readAloudEnabled = false
        XCTAssertNil(vm.lastReadableAnswerId)
    }

    func testDockOrMenuBarIconAlwaysStays() {
        let vm = ChatViewModel()
        vm.isMenuBarApp = false; vm.showMenuBarIcon = false
        vm.isMenuBarApp = true
        XCTAssertTrue(vm.showMenuBarIcon, "Dock aus → Menüleiste an")
        vm.showMenuBarIcon = false
        XCTAssertFalse(vm.isMenuBarApp, "Menüleiste aus → Dock zurück")
        vm.showMenuBarIcon = true
        XCTAssertFalse(vm.isMenuBarApp, "beide zugleich geht weiter")
        let kept = vm.currentPersistedSettings()
        defer { SettingsStore.shared.save(kept) }
        var old = kept
        old.isMenuBarApp = true; old.showMenuBarIcon = false
        SettingsStore.shared.save(old)
        vm.loadSettings()
        XCTAssertTrue(vm.isMenuBarApp && vm.showMenuBarIcon, "alte Einstellung mit beiden aus")
    }

    /// Menübefehle an der echten Menüleiste: Kürzel stimmen, Aktionen führen ans Ziel.
    func testMenuShortcutsLeadToTheirPages() throws {
        let delegate = AppDelegate(), before = NSApp.mainMenu
        defer { NSApp.mainMenu = before }
        delegate.setupMainMenu()
        let items = try XCTUnwrap(NSApp.mainMenu).items.flatMap { $0.submenu?.items ?? [] }
        func item(_ key: String, _ modifiers: NSEvent.ModifierFlags) -> NSMenuItem? {
            items.first { $0.keyEquivalent == key && $0.keyEquivalentModifierMask == modifiers }
        }
        XCTAssertEqual(item("1", .command)?.action, #selector(AppDelegate.showLearnFromMenu))
        XCTAssertEqual(item("2", .command)?.action, #selector(AppDelegate.showTopicFromMenu))
        XCTAssertEqual(item("f", [.command, .shift])?.action, #selector(AppDelegate.focusSidebarSearchFromMenu))
        XCTAssertEqual(item("f", .command)?.action, #selector(AppDelegate.findInChatFromMenu), "⌘F sucht weiter im Chat")
        let shortcuts = items.filter { !$0.keyEquivalent.isEmpty }.map { "\($0.keyEquivalentModifierMask.rawValue)-\($0.keyEquivalent)" }
        XCTAssertEqual(shortcuts.count, Set(shortcuts).count, "kein Kürzel doppelt")

        let bio = Topic(name: "Biochemie", color: .violet), vm = model([bio])
        var chat = ChatSession(title: "x", messages: [ChatMessage(role: "assistant", content: "Antwort")])
        chat.topicId = bio.id
        vm.sessions = [chat]; vm.activeSessionId = chat.id; vm.readAloudEnabled = true
        delegate.viewModel = vm
        let read = try XCTUnwrap(items.first { $0.action == #selector(AppDelegate.toggleReadAloudFromMenu) })
        XCTAssertTrue(delegate.validateMenuItem(read))
        vm.readAloudEnabled = false
        XCTAssertFalse(delegate.validateMenuItem(read))
        XCTAssertTrue(read.isHidden, "ausgeschaltet = unsichtbar")
        delegate.showLearnFromMenu()
        XCTAssertEqual(vm.route, .learn(.today))
        delegate.showTopicFromMenu()
        XCTAssertEqual(vm.route, .topic(bio.id))
        delegate.focusSidebarSearchFromMenu()
        XCTAssertTrue(vm.focusesSidebarSearch)
    }

    func testSizesAreNotEnglish() {
        XCTAssertEqual(FileSize.text(0), "0 KB")
        XCTAssertEqual(FileSize.text(21), "21 B")
        XCTAssertTrue(FileSize.text(4_300_000).hasSuffix("MB"))
    }

    // MARK: Formatierung

    private func page() throws -> JSContext {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Verso/Resources/index.html")
        let html = try String(contentsOf: url, encoding: .utf8)
        let context = JSContext()!
        for (from, to) in [("function expandCe(math)", "function restoreMath(html, store)"), ("function repairTables(text)", "function updateContent(content, fontScale)")] {
            let start = try XCTUnwrap(html.range(of: from)), end = try XCTUnwrap(html.range(of: to))
            context.evaluateScript(String(html[start.lowerBound..<end.lowerBound]))
        }
        return context
    }

    func testChemistryKeepsCharges() throws {
        let ce = try page().objectForKeyedSubscript("expandCe")!
        func render(_ text: String) -> String { ce.call(withArguments: ["\\ce{" + text + "}"])!.toString()! }
        XCTAssertEqual(render("2 NAD+ + 2 ADP"), "\\mathrm{2 NAD^{+} + 2 ADP}")
        XCTAssertEqual(render("NH4+ + OH-"), "\\mathrm{NH_{4}^{+} + OH^{-}}")
        XCTAssertEqual(render("[Ca2+]"), "\\mathrm{[Ca^{2+}]}")
        XCTAssertEqual(render("SO4^2-"), "\\mathrm{SO_{4}^{2-}}")
        XCTAssertEqual(render("Fe^3+ + e-"), "\\mathrm{Fe^{3+} + e^{-}}")
        XCTAssertEqual(render("A + B"), "\\mathrm{A + B}")
        XCTAssertTrue(render("A ->[ATP][ADP] B").contains("\\xrightarrow[\\text{ADP}]{\\text{ATP}}"))
        XCTAssertTrue(render("H2O -> H+").contains("\\rightarrow"))
    }

    func testShortTableSeparatorIsNotShownAsRow() throws {
        let repair = try page().objectForKeyedSubscript("repairTables")!
        for line in ["|:--|--:|:-:|", "| - | - | - |", "|---|:---:|---|"] {
            let table = "| A | B | C |\n\(line)\n| 1 | 2 | 3 |"
            XCTAssertEqual(repair.call(withArguments: [table])!.toString(), table)
        }
        let without = repair.call(withArguments: ["| A | B |\n| 1 | 2 |"])!.toString()!
        XCTAssertTrue(without.contains("---"), "fehlende Trennzeile wird weiter ergänzt")
    }

    func testCardTextShowsBoldAndRealSubscripts() {
        let text = ReadableText.rich("**Fett** und $K_{cat,app}$ bei `x`", size: 17)
        XCTAssertEqual(String(text.characters), "Fett und Kcat,app bei x")
        let lowered = text.runs.filter { ($0.baselineOffset ?? 0) < 0 }.map { String(text[$0.range].characters) }
        XCTAssertEqual(lowered, ["cat,app"])
        XCTAssertEqual(String(ReadableText.rich("5 $ und 7 $", size: 12).characters), "5 $ und 7 $")
        XCTAssertEqual(ReadableText.clean("$x^2$"), "x²", "die einfache Fassung bleibt")
    }

    /// Echte Anzeige: Ionen behalten Plus und Bindestrich, deutsche Texte deutsche Anführungszeichen, Code bleibt unberührt.
    func testIonsAndQuotesInRenderedText() async throws {
        guard let (html, resources) = MarkdownWebView.bundleURLs() else { throw XCTSkip("Renderer nicht im Bundle") }
        let config = WKWebViewConfiguration()
        config.userContentController.addUserScript(WKUserScript(source: ReadAloudHighlighter.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 600, height: 400), configuration: config)
        let loaded = LoadWaiter()
        webView.navigationDelegate = loaded
        webView.loadFileURL(html, allowingReadAccessTo: resources)
        try await loaded.wait()
        func show(_ markdown: String) async throws -> String {
            let json = String(data: try JSONEncoder().encode(markdown), encoding: .utf8)!
            return try await webView.evaluateJavaScript("updateContent(\(json), 1); document.getElementById('content').innerText") as? String ?? ""
        }
        let german = "Der \"schnelle\" Na+-Kanal ist NAD+-abhängig und nicht träge. Die Streuung ist 5 +-2."
        let text = try await show(german + "\n\n```\na+-b\n```")
        XCTAssertTrue(text.contains("Na+\u{2011}Kanal") && text.contains("NAD+\u{2011}abhängig"), text)
        XCTAssertTrue(text.contains("„schnelle“"), text)
        XCTAssertTrue(text.contains("5 ±2"), text)
        XCTAssertTrue(text.contains("a+-b"), "Code unverändert")
        let english = try await show("This is the \"fast\" channel and it is not slow.")
        XCTAssertTrue(english.contains("“fast”"), english)

        // Die Vorlese-Markierung findet den Satz trotz der anderen Zeichen.
        _ = try await show(german)
        let segments = ReadAloudPreparer.segments(from: german, fixedLanguage: .de, fallback: .de, formulaMode: .simple)
        let probes = String(data: try JSONEncoder().encode(segments.map(\.display)), encoding: .utf8)!
        _ = try await webView.evaluateJavaScript("versoReader.prepare(\(probes)); versoReader.show(0, 0); true")
        let state = try await webView.evaluateJavaScript("versoReader.current()") as? String ?? ""
        XCTAssertTrue(state.contains("Kanal"), state)
    }

    /// Formeln über mehrere Zeilen („$$ ⏎ \\Delta S … ⏎ $$“) kamen roh an, weil die Reparatur noch einmal $$ setzte.
    func testMultilineFormulasAreRendered() async throws {
        guard let (html, resources) = MarkdownWebView.bundleURLs() else { throw XCTSkip("Renderer nicht im Bundle") }
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        let loaded = LoadWaiter()
        webView.navigationDelegate = loaded
        webView.loadFileURL(html, allowingReadAccessTo: resources)
        try await loaded.wait()
        let cases = ["Text\n\n$$\n\\Delta S_{\\text{total}} \\ge 0\n$$\n\nWeiter", "$$\\Delta S \\ge 0$$", "\\[\n\\frac{a}{b} = c\n\\]", "\\Delta G = \\Delta H - T\\Delta S",
                     "$$\n\\begin{aligned}\na &= b \\\\\n\\Delta c &= d\n\\end{aligned}\n$$", "Inline $\\Delta S \\ge 0$ hier"]
        for markdown in cases {
            let json = String(data: try JSONEncoder().encode(markdown), encoding: .utf8)!
            _ = try await webView.evaluateJavaScript("updateContent(\(json), 1); 1")
            try await Task.sleep(nanoseconds: 700_000_000)
            let state = try await webView.evaluateJavaScript("""
            (function(){ var c = document.getElementById('content').cloneNode(true), n = c.querySelectorAll('.katex').length, e = c.querySelectorAll('.katex-error').length;
              c.querySelectorAll('.katex').forEach(function(k){ k.remove(); }); return n + '|' + e + '|' + c.innerText; })()
            """) as? String ?? ""
            let parts = state.components(separatedBy: "|")
            XCTAssertEqual(parts.first, "1", markdown); XCTAssertEqual(parts.dropFirst().first, "0", markdown)
            XCTAssertFalse(state.contains("$") || state.contains("\\") || state.contains("LAMATH"), state)
        }
    }

    /// Beim Schreiben bleiben fertige Absätze stehen; das Ergebnis ist trotzdem dasselbe wie in einem Rutsch.
    func testStreamingReusesFinishedBlocks() async throws {
        guard let (html, resources) = MarkdownWebView.bundleURLs() else { throw XCTSkip("Renderer nicht im Bundle") }
        func page() async throws -> WKWebView {
            let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
            let loaded = LoadWaiter()
            webView.navigationDelegate = loaded
            webView.loadFileURL(html, allowingReadAccessTo: resources)
            try await loaded.wait()
            return webView
        }
        func show(_ text: String, in webView: WKWebView) async throws {
            let json = String(data: try JSONEncoder().encode(text), encoding: .utf8)!
            _ = try await webView.evaluateJavaScript("updateContent(\(json), 1); 1")
        }
        let content = "\"content\"".replacingOccurrences(of: "\"", with: "'")
        let full = (1...12).map { "## Schritt \($0)\n\nEs gilt $E_\($0) = m c^2$ und **fett**.\n\n| a | b |\n|---|---|\n| $x_\($0)$ | 2 |\n\n- [ ] offen\n- Punkt\n\n```\nlet a = \($0)\n```" }.joined(separator: "\n\n")
        let growing = try await page(), once = try await page()
        try await show(String(full.prefix(200)), in: growing)
        try await Task.sleep(nanoseconds: 900_000_000)   // Formel-Bibliothek lädt nach
        _ = try await growing.evaluateJavaScript("document.getElementById(\(content)).firstChild.dataset.probe = '1'; 1")
        for end in stride(from: 230, through: full.count, by: 37) { try await show(String(full.prefix(end)), in: growing) }
        try await show(full, in: growing)
        let probe = try await growing.evaluateJavaScript("document.getElementById(\(content)).firstChild.dataset.probe || ''") as? String
        XCTAssertEqual(probe, "1", "der erste Absatz wurde neu gebaut")
        _ = try await growing.evaluateJavaScript("delete document.getElementById(\(content)).firstChild.dataset.probe; 1")
        try await show(full, in: once)
        try await Task.sleep(nanoseconds: 900_000_000)
        let a = try await growing.evaluateJavaScript("document.getElementById(\(content)).innerHTML") as? String
        let b = try await once.evaluateJavaScript("document.getElementById(\(content)).innerHTML") as? String
        XCTAssertEqual(a?.replacingOccurrences(of: "\n", with: ""), b?.replacingOccurrences(of: "\n", with: ""))
        XCTAssertGreaterThan(a?.components(separatedBy: "class=\"katex\"").count ?? 0, 20)
        // Kürzer werdender Text (neue Antwort) räumt den Rest weg.
        try await show("Nur das", in: growing)
        let short = try await growing.evaluateJavaScript("document.getElementById(\(content)).innerText") as? String
        XCTAssertEqual(short?.trimmingCharacters(in: .whitespacesAndNewlines), "Nur das")
    }

    func testOverviewSnippetAndQuote() {
        let chat = ChatSession(title: "x", messages: [ChatMessage(role: "user", content: "Frage?"), ChatMessage(role: "assistant", content: "# Titel\n\n**Fett** und $x^2$\n\n- Punkt")])
        XCTAssertEqual(MenuOverviewView.snippet(chat), "Fett und x² Punkt")
        XCTAssertEqual(MenuOverviewView.snippet(ChatSession(title: "x", messages: [ChatMessage(role: "user", content: "Frage?")])), "Frage?")
        XCTAssertEqual(InputArea.quoting("a\nb", into: "Warum?"), "> a\n> b\n\nWarum?")
    }

    func testMenuBarClickMovesOnceToOverview() throws {
        func click(_ json: String) throws -> MenuBarClick {
            var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(PersistedSettings.defaults)) as! [String: Any]
            object["menuOverviewIntroduced"] = nil
            for (key, value) in try JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any] { object[key] = value }
            return try JSONDecoder().decode(PersistedSettings.self, from: JSONSerialization.data(withJSONObject: object)).menuBarClick
        }
        XCTAssertEqual(try click(#"{"menuBarClick":"screenshot"}"#), .overview, "bisheriger Standard")
        XCTAssertEqual(try click(#"{"menuBarClick":"window"}"#), .window, "eigene Wahl bleibt")
        XCTAssertEqual(try click(#"{"menuBarClick":"screenshot","menuOverviewIntroduced":true}"#), .screenshot, "danach frei wählbar")
    }

    /// Jeder Text, der erst beim Anzeigen übersetzt wird, hat eine englische Fassung.
    func testDynamicTextsAreTranslated() {
        let vm = ChatViewModel()
        vm.setupSlashCommands()
        let texts = vm.slashCommandRegistry.commands.flatMap { [$0.description, $0.paramHint].compactMap { $0 } } + LearningStyle.allCases.map(\.rawValue)
            + SettingsSearchIndex.entries.flatMap { [$0.title, $0.subtitle] }
            + StudyDifficulty.allCases.flatMap { [$0.quizGuidance, $0.cardGuidance] }
        for tool in ToolRegistry.shared.tools where !(tool is MCPRemoteTool) {
            XCTAssertNotNil(EnglishStrings.table[tool.displayName], tool.displayName)
        }
        for text in Set(texts) where text.range(of: "[äöüß]|\\b(der|die|das|und|Thema|Anzahl)\\b", options: .regularExpression) != nil {
            XCTAssertNotNil(EnglishStrings.table[text], text)
        }
    }

    /// PDF-Lernzettel: nichts doppelt, nichts verloren, keine Überschrift allein am Seitenende.
    func testStudySheetPDFKeepsHeadingsWithTheirText() async throws {
        let sections = (1...45).map { number in
            "## Abschnitt \(number)\n\n" + String(repeating: "Wasser folgt dem Gefälle durch die Membran. ", count: 4 + number % 7)
                + (number % 6 == 0 ? "\n\n| Kopf \(number) | Wert |\n|---|---|\n| Zeile \(number) | 1 |\n| Zeile | 2 |" : "")
                + (number == 9 ? "\n\n```mermaid\nflowchart TD\n" + (1...16).map { "A\($0)[Stufe \($0)] --> A\($0 + 1)[Stufe \($0 + 1)]" }.joined(separator: "\n") + "\n```" : "")
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lernzettel-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        let written = await StudySheetExporter.shared.renderPDF(sections.joined(separator: "\n\n"), to: url)
        XCTAssertTrue(written)
        let document = try XCTUnwrap(PDFDocument(url: url))
        let pages = (0..<document.pageCount).compactMap { document.page(at: $0)?.string }
        XCTAssertGreaterThan(pages.count, 5)
        func words(_ text: String) -> [String] { text.split(whereSeparator: \.isWhitespace).map(String.init) }
        for number in 1...45 {
            let hits = pages.filter { page in zip(words(page), words(page).dropFirst()).contains { $0 == "Abschnitt" && $1 == "\(number)" } }
            XCTAssertEqual(hits.count, 1, "Abschnitt \(number)")
        }
        for (index, page) in pages.enumerated() {
            XCTAssertNotEqual(words(page).dropLast().last, "Abschnitt", "Seite \(index + 1) endet mit einer Überschrift")
        }
        if let out = ProcessInfo.processInfo.environment["VERSO_PDF_OUT"] { try? FileManager.default.copyItem(at: url, to: URL(fileURLWithPath: out)) }
    }

    /// Die Leiste bleibt im sichtbaren Teil des Chats.
    func testSelectionBarStaysVisible() {
        let visible = CGRect(x: 0, y: 1000, width: 500, height: 400)
        XCTAssertEqual(SelectionBar.top(for: CGRect(x: 0, y: 1200, width: 100, height: 20), visible: visible), 1142)
        XCTAssertEqual(SelectionBar.top(for: CGRect(x: 0, y: 1010, width: 100, height: 20), visible: visible), 1038)
        XCTAssertEqual(SelectionBar.top(for: CGRect(x: 0, y: 900, width: 100, height: 900), visible: visible), 1342)
    }

    /// Das eigene Menü steht wirklich in der laufenden App (SwiftUI hatte es ersetzt).
    func testOwnMainMenuSurvivesLaunch() throws {
        let menus = try XCTUnwrap(NSApp.mainMenu).items.compactMap(\.submenu)
        let shortcuts = menus.flatMap(\.items).map(\.keyEquivalent)
        for key in ["n", "f", "z", "+", "1", "w", "m"] { XCTAssertTrue(shortcuts.contains(key), "⌘\(key) fehlt") }
    }

    // MARK: Feinwerte, Übersicht, Kurzbefehle

    func testTuningSurvivesSavingAndClampsNonsense() throws {
        var tuning = Tuning()
        tuning.callsPerRound = 7
        tuning.overviewTiles = [.learn, .screenshot, .readAnswer]
        XCTAssertEqual(try JSONDecoder().decode(Tuning.self, from: JSONEncoder().encode(tuning)), tuning)
        let odd = try JSONDecoder().decode(Tuning.self, from: Data(#"{"callsPerRound": 900, "trashDays": 0, "overviewTiles": ["learn", "learn", "x"], "panelPlace": "mond"}"#.utf8))
        XCTAssertEqual(odd.callsPerRound, 12)
        XCTAssertEqual(odd.trashDays, 1)
        XCTAssertEqual(odd.overviewTiles, OverviewItem.defaultTiles)
        XCTAssertEqual(odd.panelPlace, .remembered)
        // Jeder Regler hat Grenzen, und der Standard liegt darin.
        let numbers = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(Tuning())) as? [String: Any])
            .filter { !($0.value is Bool) || Tuning.ranges[$0.key] != nil }.compactMapValues { $0 as? Int }
        for (key, value) in numbers { XCTAssertEqual(Tuning.ranges[key]?.contains(value), true, key) }
    }

    func testOverviewTilesSwapInsteadOfDoubling() {
        let vm = ChatViewModel()
        vm.tuning.overviewTiles = [.screenshot, .mini, .newChat]
        vm.setOverviewTile(.learn, at: 1)
        XCTAssertEqual(vm.tuning.overviewTiles, [.screenshot, .learn, .newChat])
        vm.setOverviewTile(.newChat, at: 0)
        XCTAssertEqual(vm.tuning.overviewTiles, [.newChat, .learn, .screenshot])
        vm.tuning = Tuning()
    }

    func testOverviewSnippetEndsCleanly() {
        let text = "Hier folgt die Selbstkritik meiner Analyse. Sie ordnet die Kernaussagen ein. " + String(repeating: "Weiterer langer Text ", count: 20)
        XCTAssertEqual(MenuOverviewView.shortened(text), "Hier folgt die Selbstkritik meiner Analyse. Sie ordnet die Kernaussagen ein.")
        let words = MenuOverviewView.shortened(String(repeating: "Entropieproduktion ", count: 20))
        XCTAssertTrue(words.hasSuffix("Entropieproduktion …"), words)
        let chat = ChatSession(title: "x", messages: [ChatMessage(role: "assistant", content: "# Titel\n\n| a | b |\n|---|---|\n\nEin **klarer** Satz.\n\n$$\nx\n$$")])
        XCTAssertFalse(MenuOverviewView.snippet(chat).contains("Titel") || MenuOverviewView.snippet(chat).contains("|"), MenuOverviewView.snippet(chat))
    }

    func testShortcutsCanBeOff() throws {
        let vm = ChatViewModel()
        let before = vm.hotkeys
        defer { vm.hotkeys = before }
        vm.hotkeys[.miniWindow] = .off
        XCTAssertNil(vm.shortcut(.miniWindow))
        vm.hotkeys[.miniWindow] = Hotkey.defaultMap[.miniWindow]
        XCTAssertEqual(vm.shortcut(.miniWindow), "⌃⇧V")
        XCTAssertNil(vm.shortcut(.overview), "neue Kurzbefehle sind anfangs aus")
        XCTAssertEqual(try JSONDecoder().decode(Hotkey.self, from: JSONEncoder().encode(Hotkey.off)).isSet, false)
    }

    func testPanelsStayOnScreen() {
        let visible = NSRect(x: 0, y: 0, width: 1_500, height: 900), size = NSSize(width: 340, height: 480)
        XCTAssertEqual(MenuBarController.origin(topCenter: NSPoint(x: 700, y: 800), size: size, visible: visible), NSPoint(x: 530, y: 320))
        XCTAssertEqual(MenuBarController.origin(topCenter: NSPoint(x: 1_500, y: 950), size: size, visible: visible), NSPoint(x: 1_152, y: 414))
        XCTAssertEqual(MenuBarController.origin(topCenter: NSPoint(x: 0, y: 100), size: size, visible: visible), NSPoint(x: 8, y: 8))
    }

    /// Am Griff ziehen bewegt das Fenster, Loslassen meldet die Stelle.
    func testPanelGripMovesTheWindow() throws {
        let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 300, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let handle = PanelDragHandleView(frame: NSRect(x: 0, y: 180, width: 300, height: 20))
        window.contentView?.addSubview(handle)
        var mouse = NSPoint(x: 350, y: 390)
        handle.mouse = { mouse }
        func event(_ type: NSEvent.EventType, _ x: Double, _ y: Double, clicks: Int = 1) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                             context: nil, eventNumber: 0, clickCount: clicks, pressure: 1))
        }
        let dragged = expectation(forNotification: .panelDragged, object: window)
        let reset = expectation(forNotification: .panelResetPlace, object: window)
        handle.mouseDown(with: try event(.leftMouseDown, 150, 190))
        mouse = NSPoint(x: 300, y: 330)
        handle.mouseDragged(with: try event(.leftMouseDragged, 100, 130))
        handle.mouseUp(with: try event(.leftMouseUp, 150, 190))
        XCTAssertEqual(window.frame.origin, NSPoint(x: 150, y: 140))
        handle.mouseDown(with: try event(.leftMouseDown, 150, 190, clicks: 2))
        wait(for: [dragged, reset], timeout: 1)
    }

    /// Im schmalen Mini-Chat läuft nichts über den Rand: Tabellen brechen um, breite Formeln werden kleiner.
    func testWideContentFitsNarrowWindow() async throws {
        guard let (html, resources) = MarkdownWebView.bundleURLs() else { throw XCTSkip("Renderer nicht im Bundle") }
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 310, height: 700))
        let loaded = LoadWaiter()
        webView.navigationDelegate = loaded
        webView.loadFileURL(html, allowingReadAccessTo: resources)
        try await loaded.wait()
        let markdown = """
        | Ebene | Treibermechanismus | Quantifizierbares Ziel |
        |---|---|---|
        | Neurowissenschaft | Homeostase & Vorhersagefehler-Minimierung | Aufrechterhaltung der modellhaften Konsistenz |
        | Evolution | Stochastische Variation | Maximierung der Replikator-Persistenz und ist nicht für die ein |

        $$E = E^0 - \\frac{RT}{zF} \\ln \\frac{[A]^a [B]^b [C]^c}{[D]^d [E]^e} + x_1 + x_2$$
        """
        let json = String(data: try JSONEncoder().encode(markdown), encoding: .utf8)!
        _ = try await webView.evaluateJavaScript("updateContent(\(json), 1); 1")
        try await Task.sleep(nanoseconds: 1_200_000_000)
        func overflow() async throws -> String {
            try await webView.evaluateJavaScript("""
            (function(){ var t = document.querySelector('.table-wrap'), f = document.querySelector('.katex-display');
              return [t.scrollWidth - t.clientWidth, f ? f.scrollWidth - f.clientWidth : 99, t.className].join('|'); })()
            """) as? String ?? ""
        }
        let narrow = try await overflow()
        XCTAssertTrue(narrow.hasPrefix("0|0|") || narrow.hasPrefix("1|0|"), narrow)
        if let folder = ProcessInfo.processInfo.environment["VERSO_SNAP_DIR"], !folder.isEmpty {
            let image = try await webView.takeSnapshot(configuration: nil)
            try image.tiffRepresentation?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("schmal.tiff"))
        }
        // Breiter gezogen: wieder die normale Fassung.
        webView.setFrameSize(NSSize(width: 900, height: 700))
        try await Task.sleep(nanoseconds: 500_000_000)
        let wide = try await overflow()
        XCTAssertEqual(wide, "0|0|table-wrap")
    }

    /// Fällige Karten lassen sich in der Übersicht wiederholen, ohne das Hauptfenster zu öffnen.
    func testOverviewShowsTheRunningReview() throws {
        let vm = ChatViewModel()
        vm.appLanguage = .german
        func height() -> CGFloat { NSHostingView(rootView: MenuOverviewView(viewModel: vm)).fittingSize.height }
        let overview = height()
        vm.reviewSession = ReviewSession(scope: .all, practice: false, queue: [])
        let finished = height()
        XCTAssertLessThan(finished, overview, "nur die Lernrunde ist zu sehen")
        vm.endReview()
        XCTAssertEqual(height(), overview, accuracy: 1)
    }
}
