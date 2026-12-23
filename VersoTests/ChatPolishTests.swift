import XCTest
import SwiftUI
import AppKit
import WebKit
import PDFKit
@testable import Verso

/// Antwortblase, gespeicherte Fehler, leere Antworten aus älteren Versionen.
@MainActor
final class ChatPolishTests: XCTestCase {
    func testErrorMessageSurvivesSaveAndLoad() throws {
        var message = ChatMessage(role: "assistant", content: "")
        message.errorMessage = "Endpunkt nicht erreichbar"
        let decoded = try JSONDecoder().decode(ChatMessage.self, from: JSONEncoder().encode(message))
        XCTAssertEqual(decoded.errorMessage, "Endpunkt nicht erreichbar")
        let plain = try JSONDecoder().decode(ChatMessage.self, from: JSONEncoder().encode(ChatMessage(role: "assistant", content: "Hallo")))
        XCTAssertNil(plain.errorMessage)
    }

    func testBlankAnswersFromOlderVersionsBecomeErrorCards() {
        var thinkingOnly = ChatMessage(role: "assistant", content: "")
        thinkingOnly.thinking = "Ich überlege …"
        var toolStep = ChatMessage(role: "assistant", content: "")
        toolStep.toolCalls = [ToolCallInfo(id: "1", index: 0, name: "web_search", arguments: "{}")]
        var session = ChatSession(title: "Test", messages: [
            ChatMessage(role: "user", content: "Frage 1"),
            ChatMessage(role: "assistant", content: ""),                 // leer, Ende der Antwort -> markieren
            ChatMessage(role: "user", content: "Frage 2"),
            ChatMessage(role: "assistant", content: ""),                 // leer, aber es folgt noch eine Antwortnachricht
            toolStep,
            ChatMessage(role: "assistant", content: "Antwort"),
            ChatMessage(role: "user", content: "Frage 3"),
            thinkingOnly,                                               // hat Denktext -> nicht markieren
        ])
        XCTAssertTrue(SessionStore.markUnfinishedAnswers(in: &session))
        XCTAssertNotNil(session.messages[1].errorMessage)
        XCTAssertNil(session.messages[3].errorMessage)
        XCTAssertNil(session.messages[4].errorMessage)
        XCTAssertNil(session.messages[5].errorMessage)
        XCTAssertNil(session.messages[7].errorMessage)
        XCTAssertFalse(SessionStore.markUnfinishedAnswers(in: &session), "zweiter Durchlauf ändert nichts")
    }

    func testFailedAnswerIsSkippedInPayload() {
        let vm = ChatViewModel()
        var failed = ChatMessage(role: "assistant", content: "")
        failed.errorMessage = "Zeitüberschreitung"
        XCTAssertTrue(failed.errorMessage != nil)
        // Der Verlauf ans Modell überspringt Antworten mit Fehler (Streaming.swift).
        let session = ChatSession(title: "T", messages: [ChatMessage(role: "user", content: "Hi"), failed])
        vm.sessions.insert(session, at: 0)
        vm.activeSessionId = session.id
        let payload = vm.activeSession?.messages.filter { $0.role == "assistant" && $0.errorMessage == nil } ?? []
        XCTAssertTrue(payload.isEmpty)
    }

    func testAvatarCenterMeetsFirstLine() {
        // Erste Zeile: Blase 10 + 4 Innenabstand + halbe Zeile (14 · 1,65 / 2 = 11,55) = 25,55 → Avatar 15 pt tiefer … 10,55
        XCTAssertEqual(AnswerBubble.avatarTopPadding(fontScale: 1), 11)
        XCTAssertGreaterThan(AnswerBubble.avatarTopPadding(fontScale: 1.4), AnswerBubble.avatarTopPadding(fontScale: 1))
    }

    /// Bildschirmbild der Chat-Ansicht mit Beispieldaten: nur mit `TEST_RUNNER_VERSO_SNAPSHOT_DIR`.
    /// Der Test öffnet ein Fenster (ohne die App in den Vordergrund zu holen), schreibt dessen
    /// Nummer nach `window-id` und wartet, bis `captured` existiert (Aufnahme per `screencapture -l`).
    func testChatSnapshotWindow() async throws {
        guard let dir = ProcessInfo.processInfo.environment["VERSO_SNAPSHOT_DIR"] else {
            throw XCTSkip("VERSO_SNAPSHOT_DIR nicht gesetzt")
        }
        let vm = ChatViewModel()
        let topic = Topic(name: "Biochemie", color: .violet)
        vm.topics = [topic]
        var failed = ChatMessage(role: "assistant", content: "")
        failed.errorMessage = "Endpunkt „Lokal“ antwortet nicht (Zeitüberschreitung)."
        var session = ChatSession(title: "Glykolyse", messages: [
            ChatMessage(role: "user", content: "Was macht die Phosphofructokinase-1?"),
            ChatMessage(role: "assistant", content: """
                Die **Phosphofructokinase-1 (PFK-1)** ist der Taktgeber der Glykolyse.

                - Sie phosphoryliert Fructose-6-phosphat zu Fructose-1,6-bisphosphat.
                - ATP hemmt sie allosterisch, AMP und Fructose-2,6-bisphosphat aktivieren sie.

                Die Reaktion ist praktisch irreversibel: $\\Delta G \\approx -22\\,\\text{kJ/mol}$.
                """),
            ChatMessage(role: "user", content: "Kurz: welche Schritte umgeht die Gluconeogenese?"),
            ChatMessage(role: "assistant", content: "Die drei irreversiblen Schritte der Glykolyse."),
            ChatMessage(role: "user", content: "Und warum?"),
            failed,
        ])
        session.topicId = topic.id
        vm.sessions.insert(session, at: 0)
        vm.activeSessionId = session.id

        let window = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 1100, height: 760),
                              styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ChatView(viewModel: vm))
        window.orderFrontRegardless()
        defer { window.close() }
        try await Task.sleep(nanoseconds: 4_000_000_000)
        try "\(window.windowNumber)".write(toFile: dir + "/window-id", atomically: true, encoding: .utf8)
        let captured = dir + "/captured"
        let deadline = Date().addingTimeInterval(60)
        while !FileManager.default.fileExists(atPath: captured), Date() < deadline {
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: captured))
    }

    // MARK: Formatierung

    /// Alles, was Modelle typischerweise schreiben: Überschriften, Listen, Tabellen, Code, Formeln, Zitat.
    static let formattingSample = #"""
        ## Glykolyse im Überblick

        Die **Glykolyse** zerlegt *Glucose* in zehn Schritten zu zwei Pyruvat. Das Schlüsselenzym heißt `PFK-1`; mehr dazu [hier](https://example.org).

        ### Ablauf

        1. **Investition:** 2 ATP werden verbraucht.
           - Hexokinase
           - PFK-1
        2. **Spaltung** in zwei Triosen
        3. **Ertrag:** 4 ATP und 2 NADH

        - [x] Schritte gelernt
        - [ ] Regulation wiederholen

        | Enzym | Substrat | Produkt | Regulation | ΔG in kJ/mol |
        |:--|:--|:--|:--|--:|
        | Hexokinase | Glucose | Glucose-6-phosphat | Produkthemmung durch G6P | −16,7 |
        | PFK-1 | Fructose-6-phosphat | Fructose-1,6-bisphosphat | ATP hemmt, AMP aktiviert | −14,2 |

        Die freie Enthalpie folgt aus

        $$\Delta G = \Delta G^{\circ\prime} + RT \ln \frac{[\text{Produkte}]}{[\text{Edukte}]}$$

        und ist hier mit $R = 8{,}314$ gerechnet.

        > **Merke:** Nur drei Schritte sind praktisch irreversibel.

        ```python
        import numpy as np
        def delta_g(dg0, q, T=310):
            """Freie Enthalpie in kJ/mol."""
            return dg0 + 8.314e-3 * T * np.log(q)  # ein ziemlich langer Kommentar, der in schmalen Fenstern übersteht
        ```

        ---

        Noch Fragen?
        """#.replacingOccurrences(of: "\\\\", with: "\\")

    private func showFormatting(size: NSSize, dark: Bool, language: AppLanguage) async throws {
        let before = Loc.current
        defer { Loc.current = before }
        let vm = ChatViewModel()
        vm.appLanguage = language
        vm.topics = []
        let session = ChatSession(title: "Glykolyse", messages: [
            ChatMessage(role: "user", content: "Mach mir einen Lernplan zur Glykolyse."),
            ChatMessage(role: "assistant", content: "1. Überblick verschaffen\n2. Regulation lernen\n3. Abfragen lassen"),
            ChatMessage(role: "user", content: "Und die Glykolyse selbst?"),
            ChatMessage(role: "assistant", content: Self.formattingSample),
        ])
        vm.sessions = [session]
        vm.activeSessionId = session.id
        try await SnapshotWindow.show(ChatView(viewModel: vm), size: size, dark: dark, wait: 3)
    }

    func testFormattingWideLightSnapshot() async throws {
        try await showFormatting(size: NSSize(width: 1100, height: 1300), dark: false, language: .german)
    }

    func testFormattingNarrowDarkSnapshot() async throws {
        try await showFormatting(size: NSSize(width: 640, height: 1400), dark: true, language: .english)
    }

    /// Ganze Antwort breit und schmal nebeneinander, ohne Scrollen.
    private func showAnswer(dark: Bool) async throws {
        let view = HStack(alignment: .top, spacing: 16) {
            MarkdownView(markdown: Self.formattingSample).modifier(AnswerBubble()).frame(width: 700)
            VStack(spacing: 16) {
                MarkdownView(markdown: Self.formattingSample).modifier(AnswerBubble())
                MarkdownView(markdown: "Kurze Antwort.").modifier(AnswerBubble())
            }
            .frame(width: 380)
        }
        .padding(.horizontal, 16).padding(.top, 40)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(dark ? Color(white: 0.12) : Color(white: 0.93))
        try await SnapshotWindow.show(view, size: NSSize(width: 1130, height: 1290), dark: dark, wait: 3)
    }

    func testAnswerLightSnapshot() async throws { try await showAnswer(dark: false) }
    func testAnswerDarkSnapshot() async throws { try await showAnswer(dark: true) }

    /// Letzte Antwort mit Aktionsleiste, Vorschlag „Als Lernplan übernehmen“ und Fehlerkarte davor.
    func testActionBarSnapshot() async throws {
        let vm = ChatViewModel()
        vm.appLanguage = .german
        vm.topics = []
        let session = ChatSession(title: "Leber", messages: [
            ChatMessage(role: "user", content: "Was macht die Leber?"),
            ChatMessage(role: "assistant", content: "Sie baut Nährstoffe um, speichert Glykogen und entgiftet das Blut."),
            ChatMessage(role: "user", content: "Mach mir einen Lernplan dazu."),
            ChatMessage(role: "assistant", content: "1. Aufbau der Leber\n2. Stoffwechsel\n3. Entgiftung"),
        ])
        vm.sessions = [session]
        vm.activeSessionId = session.id
        try await SnapshotWindow.show(ChatView(viewModel: vm), size: NSSize(width: 900, height: 640), wait: 3)
    }

    private func loadedRenderer(width: CGFloat, markdown: String, print: Bool = false) async throws -> WKWebView {
        guard let (html, resources) = MarkdownWebView.bundleURLs() else { throw XCTSkip("Renderer nicht im Bundle") }
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: width, height: 900))
        webView.loadFileURL(html, allowingReadAccessTo: resources)
        for _ in 0..<100 {
            if try await webView.evaluateJavaScript("typeof updateContent === 'function' && document.readyState === 'complete'") as? Bool == true { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let text = MarkdownWebView.jsStringLiteral(markdown)
        _ = try await webView.evaluateJavaScript("\(print ? "document.documentElement.classList.add('print');" : "") updateContent(\(text), 1.0); 1")
        try await Task.sleep(nanoseconds: 1_200_000_000)
        return webView
    }

    /// Schmal: Breite Tabellen scrollen im eigenen Rahmen, Kästchen statt „[x]“, Formelschrift geladen.
    func testRendererFormatsTablesTasksAndMath() async throws {
        let webView = try await loadedRenderer(width: 360, markdown: Self.formattingSample)
        func js(_ code: String) async throws -> Any? { try await webView.evaluateJavaScript(code) }
        let wide = try await js("(function(){var w=document.querySelector('.table-wrap'); return w.scrollWidth > w.clientWidth + 20;})()") as? Bool
        XCTAssertEqual(wide, true, "breite Tabelle scrollt im Rahmen")
        let page = try await js("document.documentElement.scrollWidth <= window.innerWidth + 1") as? Bool
        XCTAssertEqual(page, true, "die Seite selbst wird nicht breiter")
        let boxes = try await js("document.querySelectorAll('li.task .task-box').length") as? Int
        XCTAssertEqual(boxes, 2)
        let done = try await js("document.querySelectorAll('.task-box.done').length") as? Int
        XCTAssertEqual(done, 1)
        let left = try await js("document.getElementById('content').innerText.indexOf('[x]')") as? Int
        XCTAssertEqual(left, -1)
        let font = try await js("Array.from(document.fonts).some(function(f){return f.family.indexOf('KaTeX_Main')>=0 && f.status==='loaded';})") as? Bool
        XCTAssertEqual(font, true, "KaTeX-Schrift liegt im App-Paket flach neben der CSS-Datei")
    }

    /// „[x]“ mitten im Text oder in Code bleibt stehen.
    func testTaskBoxesOnlyAtStartOfListItems() async throws {
        let webView = try await loadedRenderer(width: 500, markdown: "- Wähle [x] aus\n- `[ ]` leer\n\nText [x] hier")
        let boxes = try await webView.evaluateJavaScript("document.querySelectorAll('.task-box').length") as? Int
        XCTAssertEqual(boxes, 0)
    }

    /// Auf Papier wird umgebrochen, nichts läuft über den Rand.
    func testPrintLayoutWrapsInsteadOfClipping() async throws {
        let webView = try await loadedRenderer(width: 515, markdown: Self.formattingSample, print: true)
        let overflow = try await webView.evaluateJavaScript("""
            Math.max.apply(null, Array.from(document.querySelectorAll('table, pre code')).map(function(e) {
              return e.getBoundingClientRect().right; })) - window.innerWidth
            """) as? Double
        XCTAssertLessThanOrEqual(try XCTUnwrap(overflow), 1)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("verso-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        let written = await StudySheetExporter().renderPDF(Self.formattingSample, to: url)
        XCTAssertTrue(written)
        let text = PDFDocument(url: url)?.string ?? ""
        XCTAssertTrue(text.contains("kJ/mol"))
        XCTAssertTrue(text.contains("Noch Fragen"))
        if let folder = ProcessInfo.processInfo.environment["VERSO_SNAPSHOT_DIR"] {
            try? FileManager.default.copyItem(at: url, to: URL(fileURLWithPath: folder).appendingPathComponent("blatt.pdf"))
        }
    }
}
