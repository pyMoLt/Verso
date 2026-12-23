import AppKit
import SwiftUI
import XCTest
@testable import Verso

/// Overlay: Text im Rahmen erkennen, aufbereiten und beim Scrollen den Anschluss finden.
@MainActor
final class OverlayTests: XCTestCase {
    private func block(_ lines: [String], x: CGFloat = 0.1, y: CGFloat = 0.1, height: CGFloat = 0.03) -> PageText.Block {
        PageText.Block(words: lines.enumerated().flatMap { line, text in
            text.split(separator: " ").enumerated().map { i, word in
                PageText.Word(text: String(word), rects: [CGRect(x: x + CGFloat(i) * 0.05, y: y + CGFloat(line) * 0.04, width: 0.045, height: height)])
            }
        })
    }

    private func isWord(_ word: String) -> Bool { SpellCheck.isWord(word, language: "de") }

    private func image(_ name: String) throws -> CGImage {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "png"))
        return try XCTUnwrap(TextRecognizer.cgImage(from: Data(contentsOf: url)))
    }

    private func page(_ sentences: [String], open: Bool = false) -> PageText {
        var page = PageText()
        page.sentences = sentences.enumerated().map { .init(text: $1, words: 0..<0, kind: .text, isComplete: !(open && $0 == sentences.count - 1)) }
        return page
    }

    func testHyphensColumnsAndSmallPrint() {
        let page = PageText(blocks: [
            block(["Kapitel 3 Seite 12"], y: 0.02, height: 0.02),
            block(["Oben links steht schon etwas."], y: 0.1),
            block(["Die Zelle braucht viel Sauer-", "stoff und baut damit den"], y: 0.6),
            block(["1 Siehe Anhang."], y: 0.9, height: 0.02),
            block(["Zucker ab. Das dauert."], x: 0.55, y: 0.1),
        ].map { $0 })
        XCTAssertEqual(page.sentences.map(\.text), ["Oben links steht schon etwas.", "Die Zelle braucht viel Sauerstoff und baut damit den Zucker ab.", "Das dauert."])
        // Klein geschrieben geht es über den Spaltenwechsel hinweg weiter.
        let flowing = PageText(blocks: [block(["Oben links steht schon etwas."], y: 0.1), block(["Die Zelle baut damit den"], y: 0.6), block(["schnellen Zucker ab. Das dauert."], x: 0.55)])
        XCTAssertEqual(flowing.sentences.map(\.text), ["Oben links steht schon etwas.", "Die Zelle baut damit den schnellen Zucker ab.", "Das dauert."])
        XCTAssertEqual(flowing.sentences[1].words, 5..<13)
        XCTAssertEqual(flowing.rects(flowing.sentences[1].words).count, 2, "eine Fläche je Zeile")
    }

    /// Lagen wie auf einer Lernseite: Überschrift, Formel, zwei Spalten, danach einspaltige Kapitel.
    func testReadingOrder() {
        func box(_ text: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat = 0.03) -> PageText.Block {
            PageText.Block(words: [PageText.Word(text: text, rects: [CGRect(x: x, y: y, width: width, height: height)])])
        }
        let page = [box("Titel", 0.05, 0.05, 0.22), box("Formel", 0.285, 0.12, 0.43),
                    box("L1", 0.05, 0.22, 0.09), box("L2", 0.05, 0.27, 0.43, 0.08), box("L3", 0.05, 0.38, 0.43, 0.05),
                    box("R1", 0.52, 0.20, 0.07), box("R2", 0.52, 0.25, 0.43, 0.08), box("R3", 0.52, 0.36, 0.43, 0.05),
                    box("K1", 0.05, 0.52, 0.07), box("A1", 0.05, 0.57, 0.63), box("K2", 0.05, 0.62, 0.07), box("A2", 0.05, 0.67, 0.63), box("K3", 0.05, 0.72, 0.07)]
        let wanted = page.map(\.text)
        for seed in 0..<6 {
            let mixed = page.enumerated().sorted { ($0.offset * 7 + seed * 5) % 13 < ($1.offset * 7 + seed * 5) % 13 }.map(\.element)
            XCTAssertEqual(PageText.inReadingOrder(mixed).map(\.text), wanted)
        }
        // Drei Spalten, ungleich lang; einspaltiger Text bleibt von oben nach unten.
        let three = [box("a1", 0.03, 0.1, 0.28, 0.3), box("a2", 0.03, 0.45, 0.28, 0.3), box("b1", 0.36, 0.1, 0.28, 0.5), box("c1", 0.69, 0.1, 0.28, 0.2)]
        XCTAssertEqual(PageText.inReadingOrder(three.reversed()).map(\.text), ["a1", "a2", "b1", "c1"])
        let one = (0..<6).map { box("z\($0)", 0.1, 0.1 + CGFloat($0) * 0.1, $0.isMultiple(of: 2) ? 0.1 : 0.7, 0.05) }
        XCTAssertEqual(PageText.inReadingOrder(one.reversed()).map(\.text), one.map(\.text))
    }

    func testCutLinesAtTheEdge() {
        let page = PageText(blocks: [block(["angeschnitten oben hier", "Erster ganzer Satz."], y: 0), block(["Der letzte Satz läuft", "unten hinaus"], y: 0.93, height: 0.03)])
        XCTAssertEqual(page.sentences.map(\.text), ["Erster ganzer Satz.", "Der letzte Satz läuft"])
        XCTAssertEqual(page.sentences.map(\.isComplete), [true, false])
        // Eine Überschrift mitten auf der Seite ist vollständig.
        XCTAssertTrue(PageText(blocks: [block(["Nernst Gleichung"], y: 0.3)]).sentences[0].isComplete)
    }

    func testCapitalI() {
        for (wrong, right) in [("lonen", "Ionen"), ("lnsulin,", "Insulin,"), ("lonensorte", "Ionensorte"), ("leben", "leben"), ("lang", "lang"), ("ln", "ln")] {
            XCTAssertEqual(PageText.withCapitalI(wrong, isWord: isWord), right)
        }
    }

    func testFormulasAndWordPieces() {
        XCTAssertTrue(PageText.isFormula("E = E0 - (RT / zF) In Q"))
        XCTAssertFalse(PageText.isFormula("Das gilt nur, wenn p = 1 ist und die Zelle ruht."))
        let page = PageText(blocks: [block(["Hohe ATP-Spiegel hemmen es."])])
        let sentence = page.sentences[0]
        XCTAssertEqual((0...4).map { page.word(at: $0, in: sentence) }, [0, 1, 1, 2, 3])
    }

    /// Wiederkehrende Sätze in mehreren Kapiteln dürfen die Leseposition nicht verschieben.
    func testRepeatedSentencesKeepTheirPlace() {
        func chapter(_ n: Int) -> [String] { ["Kapitel \(n)", "Dieser Absatz gehört zu Kapitel \(n).", "Er erklärt einen weiteren Schritt der Erregungsleitung.", "Die Membran ändert dabei ihre Durchlässigkeit."] }
        let text = (1...30).flatMap(chapter)
        var trail = PageTrail(), heard = trail.additions(from: page(Array(text[0..<20])), isWaiting: true).map(\.text)
        for start in stride(from: 13, to: 100, by: 13) {
            var view = page(Array(text[start..<start + 20]))
            for index in view.sentences.indices { view.sentences[index].words = index..<index + 1 }
            heard += trail.additions(from: view, isWaiting: true).map(\.text)
            // Hinterlegt wird die Stelle, die gerade zu hören ist, nicht ihr Doppelgänger.
            let last = heard.count - 1
            XCTAssertEqual(trail.sentence(for: last, on: view)?.words, 19..<20)
            XCTAssertEqual(trail.sentence(for: last - 4, on: view)?.words, 15..<16)
        }
        XCTAssertEqual(heard, Array(text[0..<heard.count]), "jeder Satz genau einmal, in Reihenfolge")
        // Der letzte bekannte Satz wird beim zweiten Mal anders gelesen: Es geht trotzdem dahinter weiter.
        var misread = PageTrail()
        _ = misread.additions(from: page(["Erster Satz der Seite.", "Zweiter Satz der Seite.", "Kurz."]), isWaiting: true)
        XCTAssertEqual(misread.additions(from: page(["Zweiter Satz der Seite.", "Kurs.", "Hier geht es weiter."]), isWaiting: true).map(\.text), ["Hier geht es weiter."])
        XCTAssertFalse(PageTrail.isSame(PageTrail.key("Dieser Absatz gehört zu Kapitel 4."), PageTrail.key("Dieser Absatz gehört zu Kapitel 5.")))
        // Schnell genug für jede Ansicht: lange Vorgeschichte, volle Seite ohne Treffer.
        let begin = Date()
        _ = trail.additions(from: page((0..<70).map { "Völlig anderer Satz ohne jeden Anschluss, Fassung mit Wort \(String(repeating: "x", count: $0 % 9))." }), isWaiting: false)
        XCTAssertLessThan(Date().timeIntervalSince(begin), 0.25)
    }

    func testScrollingFindsTheConnection() {
        var trail = PageTrail()
        let text = (1...9).map { "Das ist der Satz Nummer \($0) mit eigenem Inhalt \(["Kalium", "Natrium", "Chlorid", "Magnesium", "Calcium", "Phosphat", "Sulfat", "Eisen", "Zink"][$0 - 1])." }
        XCTAssertEqual(trail.additions(from: page(Array(text[0..<4]), open: true), isWaiting: false).count, 3, "der angeschnittene Satz wartet")
        XCTAssertEqual(trail.additions(from: page(Array(text[2..<7])), isWaiting: false).map(\.text), Array(text[3..<7]))
        XCTAssertEqual(trail.additions(from: page(Array(text[2..<7])), isWaiting: false), [], "nichts doppelt")
        XCTAssertEqual(trail.additions(from: page(Array(text[0..<3])), isWaiting: true), [], "zurückgescrollt")
        XCTAssertEqual(trail.additions(from: page(["Etwas ganz anderes steht hier."]), isWaiting: false), [])
        XCTAssertEqual(trail.additions(from: page(["Etwas ganz anderes steht hier."]), isWaiting: true).count, 1, "neue Seite ohne Überlappung")
        XCTAssertTrue(PageTrail.isSame(PageTrail.key("Hohe ATP-Spiegel hemmen das Enzym"), PageTrail.key("Hohe ATP-Spiegei hemmen das Enzym")))
        XCTAssertFalse(PageTrail.isSame(PageTrail.key("Kalium strömt in die Zelle hinein"), PageTrail.key("Natrium verlässt den Zellkern nie")))
    }

    /// Echte Erkennung an Seitenbildern.
    func testRecognizesPages() async throws {
        let size = CGSize(width: 760, height: 560)
        let columns = PageText(blocks: try await PageRecognizer.blocks(in: image("spalten")), size: size, isWord: isWord)
        let text = columns.sentences.map(\.text)
        XCTAssertEqual(text.first, "Glykolyse", "Kopfzeile übersprungen")
        XCTAssertFalse(text.contains { $0.contains("Siehe auch") }, "Fußnote übersprungen")
        let order = ["Die Glykolyse baut", "Das Enzym", "Regulation", "Zum Schluss"].map { start in text.firstIndex { $0.hasPrefix(start) } ?? -1 }
        XCTAssertEqual(order, order.sorted()); XCTAssertFalse(order.contains(-1), "\(text)")
        XCTAssertTrue(text.contains { $0.contains("wirkt als starker Aktivator") }, "über die Spalten verbunden: \(text)")

        let slide = PageText(blocks: try await PageRecognizer.blocks(in: image("folie")), size: size, isWord: isWord)
        XCTAssertTrue(slide.hasFormula)
        XCTAssertTrue(slide.plain.contains("Ionensorte"), slide.plain)
        XCTAssertEqual(slide.sentences.filter { $0.kind == .item }.count, 3)

        let table = PageText(blocks: try await PageRecognizer.blocks(in: image("tabelle")), size: size, isWord: isWord)
        XCTAssertEqual(table.sentences.first?.text, "Ionen am Neuron")
        XCTAssertEqual(table.sentences.first { $0.text.hasPrefix("Kalium |") }?.spoken?.hasPrefix("Kalium: innen 140 mM, außen 4 mM"), true, "\(table.sentences.map { $0.spoken ?? $0.text })")
        XCTAssertEqual(table.sentences.last?.text, "Kalium bestimmt das Ruhepotenzial.")
        XCTAssertTrue(table.words[table.sentences.last!.words].allSatisfy { !$0.rects.isEmpty })
    }

    // MARK: Steuerung

    /// Ein Overlay über einem gedachten Dokument, dessen sichtbare Zeilen der Test vorgibt.
    private final class Desk {
        var lines: [String] = []
        var window = TargetWindow(pid: 1, frame: NSRect(x: 100, y: 100, width: 800, height: 600), content: NSRect(x: 100, y: 100, width: 800, height: 550),
                                  source: DocumentSource(appName: "Vorschau", title: "Bio.pdf – Seite 1 von 9", location: "file:///tmp/\(UUID().uuidString)/Bio.pdf", bundleID: "x"))
        var scrolls = 0
    }

    private func overlay(_ desk: Desk) -> OverlayController {
        let vm = ChatViewModel()
        vm.appLanguage = .german
        vm.overlaySettings = OverlaySettings()
        vm.overlayEnabled = true
        let controller = OverlayController(viewModel: vm)
        let dot = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
        controller.capture = { _, _ in dot }
        controller.recognize = { [weak self] _ in [self?.block(desk.lines) ?? PageText.Block(words: [])] }
        controller.findWindow = { _ in desk.window }
        controller.scrollDocument = { _, _ in desk.scrolls += 1; return .atEnd }
        return controller
    }

    func testOpensAroundTheWindowAndKeepsOneChatPerDocument() async throws {
        let desk = Desk(), overlay = overlay(desk), vm = overlay.viewModel
        desk.lines = ["Osmose ist wichtig. Wasser fließt durch die Membran."]
        vm.createNewChat(inTopic: nil)
        vm.sessions[0].messages = [ChatMessage(id: UUID(), role: "user", content: "Etwas anderes")]
        let before = vm.activeSessionId
        await overlay.open()
        XCTAssertTrue(overlay.isOpen && overlay.hasFrame)
        XCTAssertEqual(overlay.page.sentences.count, 2)
        XCTAssertEqual(overlay.source?.name, "Bio.pdf")
        XCTAssertNotEqual(vm.activeSessionId, before, "leerer Chat für das neue Dokument")
        overlay.close()
        XCTAssertEqual(vm.activeSessionId, before, "nichts gefragt: alles wie vorher")
        // Gefragt: Beim nächsten Mal geht es im selben Chat weiter, auch auf einer anderen Seite.
        await overlay.open()
        let chat = try XCTUnwrap(vm.sessions.firstIndex { $0.id == vm.activeSessionId })
        vm.sessions[chat].messages = [ChatMessage(id: UUID(), role: "user", content: "Frage")]
        vm.sessions[chat].document = overlay.source
        let asked = vm.activeSessionId
        overlay.close()
        XCTAssertEqual(vm.activeSessionId, before, "nur vorgelesen: zurück")
        desk.window.source.title = "Bio.pdf – Seite 7 von 9"
        await overlay.open()
        XCTAssertEqual(vm.activeSessionId, asked)
        desk.window.source = DocumentSource(appName: "Safari", title: "Wikipedia", location: "https://de.wikipedia.org/wiki/Osmose#Teil", bundleID: "y")
        await overlay.fit()
        XCTAssertNotEqual(vm.activeSessionId, asked, "anderes Dokument, anderer Chat")
        overlay.close()
        XCTAssertEqual(try JSONDecoder().decode(ChatSession.self, from: JSONEncoder().encode(vm.sessions.first { $0.id == asked }!)).document?.name, "Bio.pdf")
    }

    func testSwitchTurnsEverythingOff() async {
        let desk = Desk(), overlay = overlay(desk)
        await overlay.open()
        overlay.viewModel.overlayEnabled = false
        XCTAssertFalse(overlay.isOpen)
        await overlay.open()
        XCTAssertFalse(overlay.isOpen)
        XCTAssertTrue(HotkeyAction.overlay.needsOverlay && !HotkeyAction.screenshot.needsOverlay)
    }

    /// Beim Wechsel in eine andere App: nichts aufnehmen, Chat behalten, danach weiter.
    func testOtherAppInFrontIsNeverRead() async throws {
        let desk = Desk(), overlay = overlay(desk)
        desk.lines = ["Osmose ist wichtig."]
        await overlay.open()
        let source = overlay.source, chat = overlay.viewModel.activeSessionId
        var captures = 0
        let capture = overlay.capture
        overlay.capture = { captures += 1; return try await capture($0, $1) }
        overlay.appActivated(99)
        XCTAssertTrue(overlay.isAway)
        desk.lines = ["Geheimes aus der anderen App."]
        desk.window.source = DocumentSource(appName: "Andere", title: "x", location: nil, bundleID: "z")
        await overlay.refresh()
        await overlay.mark()
        let picture = await overlay.framePicture()
        XCTAssertNil(picture)
        XCTAssertEqual(captures, 0, "nichts aufgenommen")
        XCTAssertEqual(overlay.page.plain, "Osmose ist wichtig.")
        XCTAssertEqual(overlay.source, source)
        XCTAssertEqual(overlay.viewModel.activeSessionId, chat)
        overlay.appActivated(1)
        XCTAssertFalse(overlay.isAway)
        // Der Wechsel mitten in der Erkennung lässt die Meldung nicht stehen.
        overlay.status = .recognizing
        overlay.appActivated(99)
        XCTAssertEqual(overlay.status, .idle)
        // ▶ liest dann, was jetzt vorn liegt.
        overlay.viewModel.readAloudEnabled = true
        ReadAloudController.shared.isMuted = true
        desk.window.pid = 99
        await overlay.resume()
        XCTAssertFalse(overlay.isAway)
        XCTAssertEqual(overlay.page.plain, "Geheimes aus der anderen App.")
        overlay.close()
        ReadAloudController.shared.isMuted = false
    }

    func testSidebarsAndSplitParagraphs() {
        let content = CGRect(x: 55, y: 89, width: 1242, height: 853)
        XCTAssertEqual(AccessibleWindow.withoutSidebars(content, others: [content, CGRect(x: 55, y: 89, width: 160, height: 853)]), CGRect(x: 215, y: 89, width: 1082, height: 853))
        XCTAssertEqual(AccessibleWindow.withoutSidebars(content, others: [CGRect(x: 1097, y: 89, width: 200, height: 853)]).maxX, 1097)
        XCTAssertEqual(AccessibleWindow.withoutSidebars(content, others: [CGRect(x: 300, y: 400, width: 200, height: 100)]), content, "Kasten im Text")
        // Webseiten nennen ihren Hauptbereich; die Navigation daneben bleibt draußen, die Höhe unverändert.
        XCTAssertEqual(AccessibleWindow.narrowed(content, to: CGRect(x: 315, y: -400, width: 728, height: 4000)), CGRect(x: 299, y: 89, width: 760, height: 853))
        XCTAssertEqual(AccessibleWindow.narrowed(content, to: CGRect(x: 315, y: 100, width: 200, height: 90)), content, "zu schmal für einen Hauptbereich")
        // Vision teilt manchmal mitten im Satz.
        let split = PageText(blocks: [block(["Der Verlauf dauert neun Minuten. Danach folgt eine"], y: 0.3), block(["Übung mit sieben Aufgaben."], y: 0.335), block(["Neuer Absatz weiter unten."], y: 0.5)])
        XCTAssertEqual(split.sentences.map(\.text), ["Der Verlauf dauert neun Minuten.", "Danach folgt eine Übung mit sieben Aufgaben.", "Neuer Absatz weiter unten."])
    }

    /// Play gleich nach dem Öffnen wartet auf die laufende Erkennung; eine zweite würde nur aufhalten.
    func testPlayRightAfterOpeningRecognizesOnce() async throws {
        let desk = Desk(), overlay = overlay(desk)
        overlay.viewModel.readAloudEnabled = true
        var runs = 0
        overlay.recognize = { [weak self] _ in
            runs += 1
            try await Task.sleep(for: .milliseconds(400))
            return [self?.block(["Osmose ist wichtig. Wasser fließt."]) ?? PageText.Block(words: [])]
        }
        defer { overlay.close() }
        let opening = Task { await overlay.open() }
        while runs == 0 { try await Task.sleep(for: .milliseconds(10)) }
        await overlay.toggleReading()
        await opening.value
        XCTAssertEqual(runs, 1)
        XCTAssertTrue(overlay.isReadingDocument)
    }

    func testMarkingSelectsWordsAndThawsAgain() async {
        let desk = Desk(), overlay = overlay(desk)
        desk.lines = ["Hohe ATP-Spiegel hemmen das Enzym. AMP aktiviert es."]
        await overlay.open()
        await overlay.mark()
        XCTAssertEqual(overlay.mode, .mark)
        XCTAssertNotNil(overlay.still)
        let size = CGSize(width: 800, height: 550)
        XCTAssertEqual(OverlayDrawing.word(at: CGPoint(x: 0.27 * 800, y: 0.115 * 550), in: overlay.page, size: size), 3)
        XCTAssertNil(OverlayDrawing.word(at: CGPoint(x: 700, y: 500), in: overlay.page, size: size))
        overlay.selection = 1..<3
        XCTAssertEqual(overlay.selectedText, "ATP-Spiegel hemmen")
        overlay.selection = 5..<6
        XCTAssertEqual(overlay.selectedSentence, 1)
        // Zeichnen, radieren, rückgängig. Der Wechsel klappt immer, die Zeichnung bleibt bis zum Scrollen.
        let line = MarkupStroke(tool: .arrow, points: [.zero, CGPoint(x: 100, y: 0)], color: .red, lineWidth: 4)
        let circle = MarkupStroke(tool: .ellipse, points: [CGPoint(x: 200, y: 200), CGPoint(x: 300, y: 300)], color: .red, lineWidth: 4)
        overlay.add(line); overlay.add(circle)
        overlay.erase(at: CGPoint(x: 250, y: 250))
        XCTAssertEqual(overlay.strokes.count, 2, "in der Mitte des Kreises ist keine Linie")
        overlay.erase(at: CGPoint(x: 250, y: 203))
        XCTAssertEqual(overlay.strokes.map(\.tool), [.arrow])
        overlay.undo()
        XCTAssertEqual(overlay.strokes.count, 2)
        overlay.redo()
        XCTAssertEqual(overlay.strokes.count, 1)
        overlay.eraseAll()
        XCTAssertTrue(overlay.strokes.isEmpty && overlay.canUndo)
        overlay.undo()
        await overlay.toggleMode()
        XCTAssertEqual(overlay.mode, .pass)
        XCTAssertEqual(overlay.strokes.count, 1, "bleibt sichtbar")
        await overlay.toggleMode()
        XCTAssertEqual(overlay.mode, .mark)
        XCTAssertEqual(overlay.strokes.count, 1, "und ist beim Markieren wieder da")
        overlay.leaveMarking()
        XCTAssertTrue(overlay.mode == .pass && overlay.still == nil && overlay.selection == nil)
        overlay.close()
    }

    func testTextFromAnotherApp() async {
        let desk = Desk(), overlay = overlay(desk)
        await overlay.open(text: "  Kalium strömt aus. Natrium strömt ein. ", reading: false)
        XCTAssertTrue(overlay.isOpen && !overlay.hasFrame)
        XCTAssertEqual(overlay.quote, "Kalium strömt aus. Natrium strömt ein.")
        XCTAssertEqual(overlay.page.sentences.count, 2)
        overlay.close()
        XCTAssertNil(overlay.quote)
    }

    func testQuestionCarriesWhatTheReaderSees() {
        let source = DocumentSource(appName: "Vorschau", title: "", location: "file:///a/Bio%20Skript.pdf", bundleID: nil)
        XCTAssertEqual(source.name, "Bio Skript.pdf")
        let long = (0..<900).map { "Satz \($0)." }.joined(separator: " ")
        let text = OverlayPrompt.text("Warum?", .init(source: source, page: long, quote: "Satz 700.", isSpoken: true, hasImage: true))
        XCTAssertTrue(text.hasPrefix("Warum?"))
        XCTAssertTrue(text.contains("Bio Skript.pdf") && text.contains("„Satz 700.“") && text.contains("Satz 701.") && !text.contains("Satz 3."))
        XCTAssertTrue(text.contains("vorgelesen") && text.contains("Das Bild zeigt"))
        XCTAssertFalse(OverlayPrompt.text("Warum?", .init(page: "Lang.", isSamePage: true)).contains("Lang."))
        XCTAssertFalse(OverlayPrompt.needsImage(.automatic, page: PageText(plain: String(repeating: "Viel Text hier. ", count: 20)), hasDrawing: false))
        XCTAssertTrue(OverlayPrompt.needsImage(.automatic, page: PageText(plain: "E = m c2"), hasDrawing: false))
        XCTAssertTrue(OverlayPrompt.needsImage(.never, page: PageText(), hasDrawing: true))
    }

    func testDocumentKeysAndTitles() {
        for (raw, clean) in [("Biochemie.pdf – Seite 3 von 20", "Biochemie.pdf"), ("OverlayTest.pdf – Page 1 of 6", "OverlayTest.pdf"), ("(3) Posteingang", "Posteingang"), ("Kapitel 4 Muskeln", "Kapitel 4 Muskeln")] {
            XCTAssertEqual(DocumentSource.cleanTitle(raw), clean)
        }
        XCTAssertEqual(DocumentSource(appName: "S", title: "a", location: "https://x.de/y#1", bundleID: nil).key, DocumentSource(appName: "S", title: "b", location: "https://x.de/y#2", bundleID: nil).key)
    }

    /// Umrechnung zwischen Fensterserver (oben links), AppKit (unten links) und dem Bild eines Bildschirms.
    func testCaptureAreaOnEveryScreen() {
        let main = NSRect(x: 0, y: 0, width: 1512, height: 982), left = NSRect(x: -1920, y: 100, width: 1920, height: 1080)
        // Fenster bei (56, 37) von oben links, 1242 × 905 – wie Vorschau im echten Versuch.
        let window = WindowFinder.flipped(CGRect(x: 56, y: 37, width: 1242, height: 905), top: 982)
        XCTAssertEqual(window, NSRect(x: 56, y: 40, width: 1242, height: 905))
        XCTAssertEqual(ScreenReader.sourceRect(window, on: main), CGRect(x: 56, y: 37, width: 1242, height: 905), "hin und zurück dasselbe")
        XCTAssertEqual(ScreenReader.sourceRect(NSRect(x: -1900, y: 1000, width: 400, height: 100), on: left), CGRect(x: 20, y: 80, width: 400, height: 100), "zweiter Bildschirm links")
        XCTAssertEqual(ScreenReader.sourceRect(NSRect(x: 1400, y: 0, width: 400, height: 100), on: main).width, 112, "nur der sichtbare Teil")
        XCTAssertEqual(ScreenReader.sourceRect(NSRect(x: 5000, y: 0, width: 10, height: 10), on: main), .zero)
    }

    func testFrameEdgesAndPlaces() {
        let rect = NSRect(x: 100, y: 100, width: 400, height: 300), least = OverlayController.minimumSize
        let topLeft = FrameSide.top.drag(at: 5, length: 424)
        XCTAssertEqual(topLeft.apply(rect, NSPoint(x: 20, y: 30), minimum: least), NSRect(x: 120, y: 100, width: 380, height: 330))
        XCTAssertEqual(FrameSide.right.drag(at: 150, length: 300).apply(rect, NSPoint(x: -900, y: 0), minimum: least).width, least.width)
        XCTAssertEqual(FrameSide.left.drag(at: 150, length: 300).apply(rect, NSPoint(x: 900, y: 0), minimum: least).maxX, 500)
        XCTAssertEqual(FrameSide.left.drag(at: 5, length: 300), FrameDrag(left: true, bottom: true))
        XCTAssertEqual(FrameSide.bottom.drag(at: 100, length: 424).apply(rect, NSPoint(x: 7, y: -9), minimum: least), rect.offsetBy(dx: 7, dy: -9), "zwischen den Griffen verschiebt")
        // Rahmen am Bildschirmrand: Jeder Streifen bleibt ganz erreichbar.
        for side in FrameSide.allCases { XCTAssertTrue(NSRect(x: 0, y: 0, width: 400, height: 300).insetBy(dx: -12, dy: 0).contains(side.strip(around: NSRect(x: 0, y: 0, width: 400, height: 300), on: NSRect(x: 0, y: 0, width: 400, height: 300)))) }
        let screen = NSRect(x: 0, y: 0, width: 1500, height: 900), size = NSSize(width: 420, height: 170)
        XCTAssertEqual(OverlayWindows.place(size, beside: rect, visible: screen).x, 512, "rechts daneben")
        XCTAssertEqual(OverlayWindows.place(size, beside: NSRect(x: 900, y: 100, width: 590, height: 500), visible: screen).x, 468, "links daneben")
        XCTAssertTrue(screen.contains(NSRect(origin: OverlayWindows.place(size, beside: screen, visible: screen), size: size)), "Vollbild: innen")
        XCTAssertEqual(OverlayController.usable(NSRect(x: -50, y: 800, width: 100, height: 300), on: screen), NSRect(x: 0, y: 600, width: 220, height: 300))
    }

    func testSettingsKeepTheirDefaultsAndTheTileMovesOnce() throws {
        var settings = OverlaySettings()
        settings.speaksAnswers = true; settings.image = .never
        XCTAssertEqual(try JSONDecoder().decode(OverlaySettings.self, from: JSONEncoder().encode(settings)), settings)
        XCTAssertEqual(try JSONDecoder().decode(OverlaySettings.self, from: Data(#"{"image":"x"}"#.utf8)), OverlaySettings())
        XCTAssertTrue(OverlaySettings().thinks && !OverlaySettings().autoScroll)
        func tiles(_ json: String) throws -> [OverviewItem] { try JSONDecoder().decode(Tuning.self, from: Data(json.utf8)).overviewTiles }
        XCTAssertEqual(try tiles(#"{"overviewTiles":["screenshot","readAnswer","learn"]}"#), [.screenshot, .overlay, .learn], "an die Stelle von „Vorlesen“")
        XCTAssertEqual(try tiles(#"{"overviewTiles":["screenshot","mini","newChat"]}"#), [.screenshot, .overlay, .mini])
        XCTAssertEqual(try tiles(#"{"overviewTiles":["learn","mini","newChat"]}"#), [.learn, .mini, .newChat])
        XCTAssertEqual(try tiles(#"{"overviewTiles":["screenshot","readAnswer","learn"],"hasOverlayTile":true}"#), [.screenshot, .readAnswer, .learn], "danach gilt die eigene Wahl")
    }

    func testSubtitleMarksTheSpokenWord() {
        let marked = OverlayReaderRow.marked("Hohe ATP-Spiegel hemmen es.", word: 2)
        let run = marked.runs.first { $0.swiftUI.underlineStyle != nil }
        XCTAssertEqual(run.map { String(marked[$0.range].characters) }, "Spiegel")
    }

    /// Mit echter Stimme, ohne Ton: lesen, beim Scrollen weiterlesen, für eine Frage anhalten, weiterlesen.
    func testReadsAlongWhileScrolling() async throws {
        guard ProcessInfo.processInfo.environment["VERSO_READALOUD_LIVE"] != nil else { throw XCTSkip("VERSO_READALOUD_LIVE nicht gesetzt") }
        let desk = Desk(), overlay = overlay(desk), reader = ReadAloudController.shared
        reader.isMuted = true
        overlay.viewModel.readAloudSettings.speed = 2
        defer { overlay.close(); reader.isMuted = false }
        func wait(_ what: String, until done: () -> Bool) async throws {
            let end = Date().addingTimeInterval(20)
            while !done() { guard Date() < end else { return XCTFail("\(what): \(reader.state) \(reader.errorMessage ?? "") \(overlay.status)") }; try await Task.sleep(for: .milliseconds(20)) }
        }
        desk.lines = ["Osmose ist sehr wichtig.", "Wasser fließt durch die Membran."]
        await overlay.open()
        await overlay.toggleReading()
        try await wait("Ton") { reader.state == .playing }
        XCTAssertNotNil(overlay.highlight(reader.place.spot))
        desk.lines = ["Wasser fließt durch die Membran.", "Die Zelle schwillt dabei langsam an.", "Danach platzt sie irgendwann."]
        overlay.endDrag()
        try await wait("neuer Satz") { reader.segments.count == 4 }
        XCTAssertNil(overlay.highlight(.init(segment: 0, word: 0)), "nicht mehr zu sehen")
        overlay.input.text = "W"
        XCTAssertEqual(reader.state, .paused)
        XCTAssertTrue(overlay.canResume)
        let spot = reader.place.spot
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(reader.place.spot, spot, "die Wortmarke bleibt beim Anhalten stehen")
        overlay.input.text = ""
        await overlay.toggleReading()
        XCTAssertFalse(overlay.canResume)
        try await wait("Ende") { overlay.status == .waitingForScroll }
        desk.lines = ["Ganz andere Seite mit neuem Text."]
        // Autoscroll: Am Ende scrollt Verso selbst; geht es nicht weiter, sagt es das.
        overlay.viewModel.overlaySettings.autoScroll = true
        await overlay.toggleReading()
        try await wait("neue Seite") { reader.segments.last?.display.hasPrefix("Ganz andere") == true && reader.state == .playing }
        try await wait("Ende des Dokuments") { overlay.status == .endOfDocument }
        XCTAssertGreaterThan(desk.scrolls, 0)
    }

    /// Echte Fenster über einem Seitenbild zum Ablichten von außen (`VERSO_SNAP_DIR`, `VERSO_READALOUD_LIVE`).
    func testShowWindows() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let folder = env["VERSO_SNAP_DIR"], !folder.isEmpty, env["VERSO_READALOUD_LIVE"] != nil else { throw XCTSkip("VERSO_SNAP_DIR nicht gesetzt") }
        let desk = Desk(), overlay = overlay(desk), vm = overlay.viewModel, reader = ReadAloudController.shared
        let picture = try image("spalten")
        overlay.capture = { _, _ in picture }
        overlay.recognize = { try await PageRecognizer.blocks(in: $0) }
        let screen = try XCTUnwrap(NSScreen.main).visibleFrame
        desk.window.content = NSRect(x: screen.minX + 60, y: screen.minY + 120, width: 760, height: 560)
        vm.sessions.removeAll { $0.document != nil }
        if env["VERSO_SNAP_EN"] == "1" { vm.appLanguage = .english }
        vm.readAloudEnabled = true; vm.transcriptionEnabled = true
        vm.chatFontSize = Double(env["VERSO_SNAP_SIZE"] ?? "") ?? 1
        NSApp.appearance = NSAppearance(named: env["VERSO_SNAP_DARK"] == "1" ? .darkAqua : .aqua)
        reader.isMuted = true
        let windows = OverlayWindows(controller: overlay, actions: .init())
        defer { overlay.close(); reader.isMuted = false }
        func shoot(_ name: String) async throws {
            try await Task.sleep(for: .milliseconds(700))
            let ids = NSApp.windows.filter { $0.isVisible && $0.title.hasPrefix("Verso – ") }.map { "\($0.windowNumber) \($0.title.dropFirst(8)) \(Int($0.frame.minX)) \(Int($0.frame.minY)) \(Int($0.frame.width)) \(Int($0.frame.height))" }
            try ids.joined(separator: "\n").write(toFile: "\(folder)/\(name).ids", atomically: true, encoding: .utf8)
            let end = Date().addingTimeInterval(8)
            while !FileManager.default.fileExists(atPath: "\(folder)/\(name).done"), Date() < end { try await Task.sleep(for: .milliseconds(40)) }
        }
        await overlay.open()
        XCTAssertGreaterThan(overlay.page.sentences.count, 8)
        try await shoot("1-offen")
        overlay.read(from: 4)
        for _ in 0..<400 where reader.place.spot.word < 3 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNotNil(overlay.highlight(reader.place.spot))
        try await shoot("2-liest")
        overlay.interrupt()
        try await shoot("3-angehalten")
        await overlay.mark()
        let sentence = try XCTUnwrap(overlay.page.sentences.first { $0.text.hasPrefix("Hohe ATP") })
        overlay.selection = sentence.words
        try await shoot("4-markiert")
        overlay.selection = nil
        overlay.tool = .ellipse
        overlay.add(MarkupStroke(tool: .ellipse, points: [CGPoint(x: 30, y: 330), CGPoint(x: 360, y: 400)], color: .red, lineWidth: 4))
        try await shoot("5-gemalt")
        let drawn = await overlay.framePicture()
        XCTAssertEqual(drawn?.size, NSSize(width: 760, height: 560))
        overlay.leaveMarking()
        let chat = try XCTUnwrap(vm.sessions.firstIndex { $0.id == vm.activeSessionId })
        var question = ChatMessage(id: UUID(), role: "user", content: "x")
        question.displayText = "„Hohe ATP-Spiegel hemmen es, AMP aktiviert es.“\n\nWarum hemmt ausgerechnet ATP das Enzym?"
        vm.sessions[chat].messages = [question, ChatMessage(id: UUID(), role: "assistant", content: "ATP ist das **Endprodukt** der Glykolyse. Ist genug davon da, braucht die Zelle keinen weiteren Zucker abzubauen.\n\nFachlich heißt das *Endprodukthemmung*: ATP bindet an eine zweite Stelle der Phosphofructokinase und senkt ihre Affinität zu Fructose-6-phosphat.")]
        overlay.isExpanded = true
        try await Task.sleep(for: .seconds(1))
        try await shoot("6-verlauf")
        withExtendedLifetime(windows) {}
    }

    /// Fragen mit echtem Modell und echter Stimme ohne Ton: als Text, gesprochen, zu einer Markierung und zu einer Formel als Bild.
    func testAsksTheRealModel() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let url = env["VERSO_BENCH_URL"], let model = env["VERSO_BENCH_MODELS"], let out = env["VERSO_SPEECH_OUT"] else { throw XCTSkip("VERSO_BENCH_URL nicht gesetzt") }
        let desk = Desk(), overlay = overlay(desk), vm = overlay.viewModel, reader = ReadAloudController.shared
        vm.modelSettings = [:]
        vm.modesWithoutThinking = []
        vm.autoGlossary = false
        var profile = EndpointProfile(name: "Lab", baseURL: url, model: model, params: .init(), isRemote: false, provider: .omlx)
        profile.contextSizeOverride = 32_768
        vm.profiles = [profile]
        vm.activeProfileID = profile.id
        reader.isMuted = true
        defer { overlay.close(); reader.isMuted = false }
        var picture = try image("spalten"), report: [String] = []
        overlay.capture = { _, _ in picture }
        overlay.recognize = { try await PageRecognizer.blocks(in: $0) }
        await overlay.open()
        func ask(_ name: String, _ question: String, spoken: Bool = false, thinks: Bool = true) async throws {
            vm.overlaySettings.speaksAnswers = spoken
            vm.overlaySettings.thinks = thinks
            let start = Date()
            await overlay.ask(question)
            var sound: Double?, text: Double?
            while vm.isStreaming || (spoken && reader.isActive && sound == nil), Date().timeIntervalSince(start) < 150 {
                if sound == nil, reader.state == .playing, !overlay.isReadingDocument { sound = Date().timeIntervalSince(start) }
                if text == nil, vm.activeSession?.messages.last?.role == "assistant", vm.activeSession?.messages.last?.content.isEmpty == false { text = Date().timeIntervalSince(start) }
                try await Task.sleep(for: .milliseconds(20))
            }
            let answer = vm.activeSession?.messages.last { $0.role == "assistant" }
            XCTAssertNil(answer?.errorMessage)
            XCTAssertFalse(answer?.content.isEmpty ?? true)
            if spoken { XCTAssertNotNil(sound, "\(name): kein Ton \(reader.errorMessage ?? "")") }
            report.append("## \(name) – Text nach \(text.map { String(format: "%.1f", $0) } ?? "–") s, Ton nach \(sound.map { String(format: "%.1f", $0) } ?? "–") s, fertig nach \(String(format: "%.1f", Date().timeIntervalSince(start))) s, Bild: \(vm.activeSession?.messages.last { $0.role == "user" }?.imageBase64 != nil)\n\(answer?.content ?? "")\n")
            try report.joined(separator: "\n").write(toFile: out + "/fragen.md", atomically: true, encoding: .utf8)
        }
        try await ask("Text", "Worum geht es auf dieser Seite in zwei Sätzen?")
        let chat = vm.activeSessionId
        await overlay.mark()
        overlay.selection = overlay.page.sentences.first { $0.text.hasPrefix("Hohe ATP") }?.words
        try await ask("Markierung, gesprochen, ohne Denken", "", spoken: true, thinks: false)
        XCTAssertEqual(overlay.mode, .pass)
        overlay.viewModel.readAloudSettings.speed = 1
        await overlay.resume()
        for _ in 0..<200 where reader.state != .playing { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(overlay.isReadingDocument)
        try await ask("Rückfrage, gesprochen, mit Denken", "Und was passiert bei Sauerstoffmangel?", spoken: true)
        XCTAssertTrue(overlay.canResume)
        reader.stop()
        picture = try image("folie")
        overlay.endDrag()
        try await Task.sleep(for: .seconds(2))
        try await ask("Formel als Bild", "Schreib die Formel exakt ab und sag, wofür E0 steht.", thinks: false)
        XCTAssertEqual(vm.activeSessionId, chat)
    }

    /// Bewegtes Bild bei gleichem Text (Video, blinkendes Terminal): Die Erkennung läuft nicht im Sekundentakt.
    func testMovingPicturesDoNotKeepRecognizing() async throws {
        guard ProcessInfo.processInfo.environment["VERSO_READALOUD_LIVE"] != nil else { throw XCTSkip("VERSO_READALOUD_LIVE nicht gesetzt") }
        let desk = Desk(), overlay = overlay(desk), reader = ReadAloudController.shared
        reader.isMuted = true
        overlay.viewModel.readAloudSettings.speed = 1
        defer { overlay.close(); reader.isMuted = false }
        func picture(_ gray: CGFloat) -> CGImage {
            let context = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.setFillColor(gray: gray, alpha: 1); context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
            return context.makeImage()!
        }
        var shot = 0, recognized = 0
        let pictures = [picture(0.2), picture(0.8)]
        overlay.capture = { _, _ in shot += 1; return pictures[shot % 2] }
        let recognize = overlay.recognize
        overlay.recognize = { recognized += 1; return try await recognize($0) }
        desk.lines = (1...9).map { "Das ist ein etwas längerer Satz mit der Nummer \($0) zum Vorlesen." }
        await overlay.open()
        overlay.read(from: 0)
        let before = recognized
        try await Task.sleep(for: .seconds(14))
        XCTAssertTrue(overlay.isReadingDocument)
        XCTAssertLessThanOrEqual(recognized - before, 4, "statt etwa 12")
    }

    /// Ziehen mit der Maus an echten Fenstern: Griff ändert die Größe, der Rand verschiebt, jeder Schritt bleibt weit unter einem Bild (16 ms).
    func testDraggingIsSmooth() async throws {
        let desk = Desk(), overlay = overlay(desk)
        desk.lines = ["Osmose ist wichtig. Wasser fließt durch die Membran."]
        let windows = OverlayWindows(controller: overlay, actions: .init())
        defer { overlay.close() }
        await overlay.open()
        overlay.isExpanded = true
        try await Task.sleep(for: .seconds(1))
        var mouse = NSPoint(x: 500, y: 300)
        func side(_ wanted: FrameSide) throws -> FrameSideView {
            let views = NSApp.windows.compactMap { $0.contentView as? FrameSideView }.filter { $0.window?.isVisible == true }
            XCTAssertEqual(views.count, 4)
            return try XCTUnwrap(views.first { $0.side == wanted })
        }
        func event(_ type: NSEvent.EventType, _ view: NSView, _ point: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: view.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        func drag(_ view: FrameSideView, at point: NSPoint, by delta: NSPoint, steps: Int) -> Double {
            view.mouse = { mouse }
            let from = mouse, start = Date()
            view.mouseDown(with: event(.leftMouseDown, view, point))
            for step in 1...steps {
                mouse = NSPoint(x: from.x + delta.x * CGFloat(step) / CGFloat(steps), y: from.y + delta.y * CGFloat(step) / CGFloat(steps))
                view.mouseDragged(with: event(.leftMouseDragged, view, point))
                RunLoop.main.run(until: Date())   // SwiftUI rechnen lassen wie im Betrieb
            }
            let time = Date().timeIntervalSince(start) / Double(steps) * 1000
            view.mouseUp(with: event(.leftMouseUp, view, point))
            return time
        }
        let before = overlay.rect
        let right = try side(.right)
        let resize = drag(right, at: NSPoint(x: 9, y: right.bounds.midY), by: NSPoint(x: -120, y: 0), steps: 60)
        XCTAssertEqual(overlay.rect.width, before.width - 120, accuracy: 1)
        XCTAssertEqual(overlay.rect.minX, before.minX)
        let top = try side(.top)
        let move = drag(top, at: NSPoint(x: 90, y: 9), by: NSPoint(x: 40, y: -30), steps: 60)
        XCTAssertEqual(overlay.rect.origin.x, before.minX + 40, accuracy: 1)
        XCTAssertEqual(overlay.rect.width, before.width - 120, accuracy: 1, "nur verschoben")
        print("ZIEHEN Größe \(resize) ms, Verschieben \(move) ms")
        if let out = ProcessInfo.processInfo.environment["VERSO_SPEECH_OUT"] { try "Größe \(resize) ms, Verschieben \(move) ms".write(toFile: out + "/ziehen.txt", atomically: true, encoding: .utf8) }
        XCTAssertLessThan(max(resize, move), 16)
        withExtendedLifetime(windows) {}
    }

    /// Offen ohne Vorlesen darf das Overlay nichts kosten; gemessen am ganzen Testprogramm.
    func testCostsLittle() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["VERSO_READALOUD_LIVE"] != nil, let out = env["VERSO_SPEECH_OUT"] else { throw XCTSkip("VERSO_READALOUD_LIVE nicht gesetzt") }
        let desk = Desk(), overlay = overlay(desk), reader = ReadAloudController.shared
        let picture = try image("spalten")
        overlay.capture = { _, _ in picture }
        overlay.recognize = { try await PageRecognizer.blocks(in: $0) }
        overlay.viewModel.readAloudSettings.speed = 1
        reader.isMuted = true
        let windows = OverlayWindows(controller: overlay, actions: .init())
        defer { overlay.close(); reader.isMuted = false }
        func load(_ seconds: Double) async throws -> Double {
            func used() -> Double { var r = rusage(); getrusage(RUSAGE_SELF, &r); return Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1e6 }
            let before = used(), start = Date()
            try await Task.sleep(for: .seconds(seconds))
            return (used() - before) / Date().timeIntervalSince(start) * 100
        }
        try await Task.sleep(for: .seconds(4))
        let closed = try await load(8)
        await overlay.open()
        try await Task.sleep(for: .seconds(3))
        let idle = try await load(8)
        overlay.read(from: 0)
        try await Task.sleep(for: .seconds(14))   // alle Sätze der Seite sind erzeugt
        let reading = try await load(10)
        XCTAssertEqual(reader.state, .playing)
        try String(format: "zu %.1f %%, offen %.1f %%, liest %.1f %%", closed, idle, reading).write(toFile: out + "/last-overlay.txt", atomically: true, encoding: .utf8)
        XCTAssertLessThan(idle - closed, 1.5)
        withExtendedLifetime(windows) {}
    }

    /// Von einem langen in einen kurzen Chat: Der kurze muss zu sehen sein, nicht die Scrollstelle des langen.
    func testShortChatIsVisibleAfterALongOne() async throws {
        let vm = ChatViewModel()
        func chat(_ count: Int) -> ChatSession {
            ChatSession(title: "\(count)", messages: (0..<count).map { ChatMessage(id: UUID(), role: "user", content: "Frage \($0) " + String(repeating: "mit etwas mehr Text ", count: 20)) })
        }
        let long = chat(60), short = chat(1)
        vm.sessions = [short, long]
        vm.activeSessionId = short.id
        vm.navigate(to: .chat)
        let window = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 900, height: 700), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ChatView(viewModel: vm))
        window.orderFrontRegardless()
        defer { window.close() }
        try await Task.sleep(for: .seconds(2))
        func scroller(_ view: NSView) -> NSScrollView? {
            var found: [NSScrollView] = []
            func walk(_ view: NSView) { if let scroll = view as? NSScrollView, scroll.frame.width > 400 { found.append(scroll) }; view.subviews.forEach(walk) }
            walk(view)
            return found.max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }
        }
        vm.activeSessionId = long.id
        try await Task.sleep(for: .seconds(1.5))
        let before = try XCTUnwrap(scroller(window.contentView!)).documentVisibleRect.minY
        XCTAssertGreaterThan(before, 1_000, "der lange Chat steht am Ende")
        vm.activeSessionId = short.id
        try await Task.sleep(for: .seconds(1.5))
        let scroll = try XCTUnwrap(scroller(window.contentView!))
        XCTAssertLessThan(scroll.documentVisibleRect.minY, 40, "Höhe \(scroll.documentView?.frame.height ?? 0)")
    }

    /// Kurze Chats unter verschiedenen Umständen zum Ablichten (`VERSO_SNAP_DIR`, `../build/foto.sh`).
    func testShortChatVariants() async throws {
        guard let folder = ProcessInfo.processInfo.environment["VERSO_SNAP_DIR"], !folder.isEmpty else { throw XCTSkip("VERSO_SNAP_DIR nicht gesetzt") }
        let vm = ChatViewModel()
        try GalleryDemo.fill(vm)
        let format = vm.sessions[0].id, image = vm.sessions[1].id, broken = vm.sessions[2].id
        vm.navigate(to: .chat)
        vm.activeSessionId = format
        let window = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 1000, height: 700), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ChatView(viewModel: vm))
        window.orderFrontRegardless()
        defer { window.close() }
        func photo(_ name: String) async throws {
            try await Task.sleep(for: .seconds(2))
            try "\(window.windowNumber) \(name)".write(toFile: folder + "/next", atomically: true, encoding: .utf8)
            let end = Date().addingTimeInterval(8)
            while FileManager.default.fileExists(atPath: folder + "/next"), Date() < end { try await Task.sleep(for: .milliseconds(50)) }
        }
        try await photo("0-lang-zuerst")
        vm.activeSessionId = broken
        try await photo("1-fehler-danach")
        vm.activeSessionId = format
        try await photo("2-lang")
        vm.activeSessionId = broken
        try await photo("3-fehler-nach-lang")
        vm.sessions[2].topicId = nil
        try await photo("4-ohne-thema")
        vm.activeSessionId = image
        try await photo("5-bild")
        vm.sessions[1].messages = [ChatMessage(id: UUID(), role: "user", content: "Nur eine Frage")]
        try await photo("6-nur-frage")
        window.setContentSize(NSSize(width: 1000, height: 400))
        try await photo("7-niedrig")
        window.setContentSize(NSSize(width: 1080, height: 900))
        vm.activeSessionId = broken
        try await photo("8-hoch")
        vm.activeSessionId = format
        try await photo("9-hoch-lang")
        vm.overlay = nil; vm.reviewSession = nil; vm.activeSessionId = broken; vm.navigate(to: .chat)
        try await photo("91-wie-galerie")
    }

    /// Fenster, das macOS auf den Bildschirm stutzt (z. B. nach dem Abstecken eines Monitors).
    func testShortChatInCroppedWindow() async throws {
        guard let folder = ProcessInfo.processInfo.environment["VERSO_SNAP_DIR"], !folder.isEmpty else { throw XCTSkip("VERSO_SNAP_DIR nicht gesetzt") }
        let vm = ChatViewModel()
        try GalleryDemo.fill(vm)
        let format = vm.sessions[0].id, broken = vm.sessions[2].id
        vm.navigate(to: .chat)
        vm.activeSessionId = format
        var log: [String] = []
        for (name, height) in [("a-1000", 1000.0), ("b-948", 948.0)] {
            vm.activeSessionId = format
            let window = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 1080, height: height), styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: ChatView(viewModel: vm))
            window.contentView = host
            window.orderFrontRegardless()
            defer { window.close() }
            func photo(_ part: String) async throws {
                try await Task.sleep(for: .seconds(1.6))
                var scrolls: [String] = []
                func walk(_ view: NSView) {
                    if let scroll = view as? NSScrollView, scroll.frame.width > 400, scroll.frame.height > 300 { scrolls.append("rahmen \(scroll.frame) sicht \(scroll.documentVisibleRect) dok \(scroll.documentView?.frame ?? .zero) insets \(scroll.contentInsets.top)/\(scroll.contentInsets.bottom)") }
                    view.subviews.forEach(walk)
                }
                walk(host)
                log.append("\(name)-\(part): Fenster \(window.frame.height) Inhalt \(host.frame.height) \(scrolls)")
                try "\(window.windowNumber) \(name)-\(part)".write(toFile: folder + "/next", atomically: true, encoding: .utf8)
                let end = Date().addingTimeInterval(8)
                while FileManager.default.fileExists(atPath: folder + "/next"), Date() < end { try await Task.sleep(for: .milliseconds(50)) }
            }
            try await photo("lang")
            vm.activeSessionId = broken
            try await photo("kurz")
            window.setContentSize(NSSize(width: 1080, height: 800))
            try await photo("kurz-800")
        }
        try log.joined(separator: "\n").write(toFile: folder + "/log.txt", atomically: true, encoding: .utf8)
    }
}

// MARK: - Berechtigungen

@MainActor
final class PermissionTests: XCTestCase {
    func testFloatingWindowsMakeRoomForSystemSettings() {
        let floating = NSWindow(contentRect: .init(x: 0, y: 0, width: 50, height: 50), styleMask: [.titled], backing: .buffered, defer: true)
        let menu = NSWindow(contentRect: .init(x: 0, y: 0, width: 50, height: 50), styleMask: [.titled], backing: .buffered, defer: true)
        floating.isReleasedWhenClosed = false; menu.isReleasedWhenClosed = false
        floating.level = .floating; menu.level = .popUpMenu
        StepAside.grace = 60
        StepAside.begin([floating, menu])
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: floating)
        XCTAssertEqual(floating.level, .normal, "Verso kommt beim Öffnen noch kurz selbst nach vorn")
        StepAside.grace = 0
        defer { StepAside.grace = 1.5 }
        XCTAssertEqual(floating.level, .normal, "Sonst verdeckt Verso die Systemeinstellungen")
        XCTAssertEqual(menu.level, .popUpMenu)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: floating)
        XCTAssertEqual(floating.level, .floating, "Zurück in Verso gilt „Im Vordergrund“ wieder")
    }

    /// Jede Berechtigung nennt Titel und Zweck; die Bildschirmaufnahme sagt, dass sie einen Neustart braucht.
    func testPermissionsAreComplete() {
        XCTAssertEqual(AppPermissions.all.map(\.id).count, 2)
        for permission in AppPermissions.all + [AppPermissions.microphone, AppPermissions.notifications] {
            XCTAssertFalse(permission.title.isEmpty); XCTAssertFalse(permission.featureDescription.isEmpty)
        }
        XCTAssertTrue(AppPermissions.screenRecording.needsRestart)
        XCTAssertFalse(AppPermissions.accessibility.needsRestart)
    }
}

// MARK: - Auswahl aus anderen Apps

@MainActor
final class SelectionReaderTests: XCTestCase {
    /// Das Leeren der Zwischenablage zählt nicht als Kopie; ihr Inhalt ist danach wieder da.
    func testWaitsForTheCopyAndRestoresTheClipboard() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let old = NSPasteboardItem()
        old.setString("Vorher", forType: .string); old.setString("<b>Vorher</b>", forType: .html)
        board.clearContents(); board.writeObjects([old])
        let text = await SelectionReader.viaClipboard(board) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { board.clearContents(); board.setString("Markierter Text", forType: .string) }
        }
        XCTAssertEqual(text, "Markierter Text")
        XCTAssertEqual(board.pasteboardItems?.count, 1, "ein Eintrag mit beiden Formaten")
        XCTAssertEqual(board.string(forType: .string), "Vorher")
        XCTAssertEqual(board.string(forType: .html), "<b>Vorher</b>")
        // Nichts markiert: nichts gelesen, Zwischenablage unverändert.
        let nothing = await SelectionReader.viaClipboard(board) {}
        XCTAssertNil(nothing)
        XCTAssertEqual(board.string(forType: .string), "Vorher")
    }
}
