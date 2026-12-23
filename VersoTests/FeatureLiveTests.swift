import XCTest
import AppKit
import PDFKit
@testable import Verso

/// Alle Lernfunktionen einmal im Ganzen mit einem echten Modell (nur mit VERSO_FEATURE_OUT):
/// Antwort, Titel und Thema, Karten, Glossar, Lernplan, Klausur, Rückerklären, Befehle, Ausgabe.
@MainActor
final class FeatureLiveTests: XCTestCase {
    private var env: [String: String] { ProcessInfo.processInfo.environment }
    private var lines: [String] = []
    private weak var current: ChatViewModel?
    private var out: URL { URL(fileURLWithPath: env["VERSO_FEATURE_OUT"] ?? NSTemporaryDirectory(), isDirectory: true) }

    private func wait(_ seconds: TimeInterval, _ condition: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() > end { return false }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return true
    }

    /// Bis die laufende Antwort fertig ist.
    private func settle(_ vm: ChatViewModel, _ seconds: TimeInterval = 300) async -> Bool {
        try? await Task.sleep(nanoseconds: 300_000_000)
        var idle = 0
        return await wait(seconds) { idle = vm.isStreaming ? 0 : idle + 1; return idle > 5 }
    }

    private func step(_ name: String, only: Set<String>?, _ work: () async throws -> (Bool, String)) async {
        guard only?.contains(name) ?? true else { return }
        let start = Date()
        var result = (false, "")
        do { result = try await work() } catch { result = (false, "Fehler \(error)") }
        if let failed = current?.activeSession?.messages.last?.errorMessage { result = (false, failed) }
        let text = "\(result.0 ? "ok" : "--") \(name) \(String(format: "%.1f", Date().timeIntervalSince(start)))s \(result.1.replacingOccurrences(of: "\n", with: " ⏎ ").prefix(420))"
        lines.append(text)
        try? lines.joined(separator: "\n").write(to: out.appendingPathComponent("bericht.txt"), atomically: true, encoding: .utf8)
    }

    private func command(_ id: String, _ argument: String, _ vm: ChatViewModel) {
        vm.slashCommandRegistry.commands.first { $0.id == id }?.action(argument)
    }

    func testEverything() async throws {
        guard env["VERSO_FEATURE_OUT"] != nil, let url = env["VERSO_BENCH_URL"], let model = env["VERSO_BENCH_MODELS"] else { throw XCTSkip("VERSO_FEATURE_OUT nicht gesetzt") }
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let only = env["VERSO_FEATURE_STEPS"].map { Set($0.split(separator: ",").map(String.init)) }
        let vm = ChatViewModel()
        current = vm
        vm.appLanguage = .german
        vm.sessions = []; vm.archivedSessions = []; vm.cards = []; vm.trashedCards = []; vm.reviewLog = []; vm.mistakes = []; vm.exams = []; vm.glossaries = [:]
        var profile = EndpointProfile(name: "Test", baseURL: url, model: model, params: .init(), isRemote: false, provider: .omlx)
        profile.contextSizeOverride = 32_768
            profile.apiKey = env["VERSO_BENCH_KEY"] ?? ""   // Tests haben einen eigenen Schlüsselspeicher im Arbeitsspeicher
        vm.profiles = [profile]; vm.activeProfileID = profile.id; vm.fallbackProfileID = nil
        vm.modelSettings = [:]
        vm.defaultAnswerMode = env["VERSO_BENCH_MODE"].flatMap(AnswerMode.init) ?? .agentic
        vm.modesWithoutThinking = env["VERSO_BENCH_NOTHINK"] == nil ? [] : AnswerMode.allCases
        vm.autoLabelingEnabled = false; vm.autoGlossary = false; vm.autoImageToTextEnabled = false
        vm.setSearchAndBrowsingEnabled(true)
        vm.syncToolRegistry()
        vm.setupSlashCommands()
        let bio = Topic(name: "Biochemie", color: .violet, examDate: Date().addingTimeInterval(20 * 86_400)), history = Topic(name: "Geschichte", color: .coral)
        vm.topics = [bio, history]
        func answer() -> String { vm.activeSession?.messages.last { $0.role == "assistant" && !$0.content.isEmpty }?.content ?? "" }
        func failure() -> String { vm.activeSession?.messages.last?.errorMessage ?? "" }

        // Grundlage für alle weiteren Schritte.
        vm.createNewChat(inTopic: nil)
        let main = vm.activeSessionId
        var pages = ""
        lines.append("Modell \(model), \(vm.defaultAnswerMode)")
        await step("antwort", only: env["VERSO_FEATURE_FAST"] == nil ? nil : []) {
            vm.sendMessage(text: "Erkläre mir die Glykolyse: Ort, Phasen, Bilanz und Regulation.")
            let done = await settle(vm)
            pages = answer()
            return (done && pages.count > 400 && pages.lowercased().contains("atp"), failure() + pages.prefix(200))
        }
        await step("titel_thema", only: only) {
            vm.autoLabelingEnabled = true; defer { vm.autoLabelingEnabled = false }
            await vm.generateTitle(sessionId: main, previousTitle: vm.activeSession?.title ?? "")
            let session = vm.sessions.first { $0.id == main }
            return (session?.topicId == bio.id && !(session?.title.isEmpty ?? true), "Titel „\(session?.title ?? "")“, Thema \(vm.topic(id: session?.topicId)?.name ?? "–"), Vorschlag \(session?.suggestedTopicName ?? "–")")
        }
        vm.assignTopic(bio.id, toSession: main)
        await step("karten_merken", only: only) {
            guard let id = vm.activeSession?.messages.last(where: { $0.role == "assistant" })?.id else { return (false, "keine Antwort") }
            vm.rememberAsFlashcards(messageId: id)
            _ = await wait(180) { !vm.cards.isEmpty || vm.flashcardNotice?.isError == true }
            return (!vm.cards.isEmpty && vm.cards.allSatisfy { $0.topicId == bio.id && !$0.front.isEmpty && (!$0.back.isEmpty || $0.kind == .cloze) },
                    vm.cards.map { "\($0.front) → \($0.back)" }.joined(separator: " | "))
        }
        await step("karten_erzeugen", only: only) {
            let before = vm.cards.count
            let status = await vm.generateCards(fromSession: main, count: 5)
            return (vm.cards.count - before >= 3, "\(status) · \(vm.cards.dropFirst(before).map(\.front).joined(separator: " | "))")
        }
        await step("glossar", only: only) {
            let added = await vm.updateGlossary(topicId: bio.id)
            return ((added ?? 0) >= 3, vm.glossary(for: bio.id).map { "\($0.term): \($0.definition)" }.joined(separator: " | "))
        }
        await step("vortest", only: only) {
            let questions = await vm.generatePretest(topicId: bio.id, examScope: "Glykolyse, Citratzyklus, Atmungskette") ?? []
            return ((4...12).contains(questions.count), questions.joined(separator: " | "))
        }
        await step("lernplan", only: only) {
            var request = StudyPlanRequest(topicId: bio.id)
            request.examScope = "Glykolyse, Citratzyklus, Atmungskette, Gluconeogenese"
            request.examDate = bio.examDate; request.chatId = main
            request.pretest = [("Was macht die PFK-1?", ""), ("Wo läuft die Glykolyse ab?", "Im Zytosol")]
            guard let steps = await vm.generatePlanSteps(request) else { return (false, vm.lastInvisiblePromptError ?? "nil") }
            vm.setPlan(StudyPlan(title: "Biochemie", steps: steps, examDate: bio.examDate, minutesPerDay: 45), for: bio.id)
            let dated = steps.compactMap(\.dueDate), inRange = dated.allSatisfy { $0 <= bio.examDate!.addingTimeInterval(86_400) }
            return ((4...20).contains(steps.count) && inRange && dated == dated.sorted(), "\(steps.count) Schritte, \(dated.count) mit Tag: " + steps.map { "\($0.title) [\($0.kind.rawValue)]" }.joined(separator: " | "))
        }
        await step("schritt_starten", only: only) {
            guard let next = vm.topic(id: bio.id)?.plan?.steps.first else { return (false, "kein Plan") }
            vm.startPlanStep(topicId: bio.id, stepId: next.id)
            let done = await settle(vm)
            let linked = vm.topic(id: bio.id)?.plan?.steps.first?.linkedSessionId
            return (done && linked == vm.activeSessionId && answer().count > 150, failure() + "\(next.title): " + answer().prefix(200))
        }
        await step("klausur", only: only) {
            var options = ExamOptions(topicId: bio.id); options.count = 4; options.kinds = [.explain, .short, .choice]
            guard let exam = await vm.createExam(options) else { return (false, vm.lastInvisiblePromptError ?? "nil") }
            for (index, question) in exam.questions.enumerated() {
                vm.setExamAnswer(exam.id, questionId: question.id, answer: question.kind == .choice ? "\(question.correctChoice ?? 0)"
                                 : index == 0 ? "Das weiß ich leider nicht genau, irgendwas mit Zucker." : question.modelAnswer)
            }
            await vm.submitExam(exam.id)
            guard let done = vm.exam(id: exam.id) else { return (false, "weg") }
            let grades = done.questions.map { done.grade(for: $0) }
            let good = zip(done.questions, grades).dropFirst().allSatisfy { ($0.1?.score ?? 0) >= 3 }
            let first = done.questions[0].kind == .choice || (grades[0]?.score ?? 4) <= 1
            return (done.status == .done && !done.hasFailedGrades && good && first && exam.questions.count == 4,
                    "\(done.percent) % · " + zip(done.questions, grades).map { "\($0.kind.rawValue) \($1?.score ?? -1)/4 \($0.prompt)" }.joined(separator: " | ") + " · Fehlerlog \(vm.mistakes.count)")
        }
        await step("erklaer_zurueck", only: only) {
            vm.startExplainBack(term: "Pyruvatkinase", topicId: bio.id)
            vm.sendExplainBackAnswer("Die Pyruvatkinase ist ein Enzym der Glykolyse im Mitochondrium und macht aus PEP Pyruvat, dabei entsteht ATP.")
            _ = await wait(200) { vm.explainBackChecking.isEmpty }
            guard let message = vm.activeSession?.messages.last, let feedback = message.explainFeedback else { return (false, failure() + answer()) }
            let before = vm.cards.count
            vm.cardsFromExplainGaps(messageId: message.id)
            _ = await wait(150) { vm.cards.count > before || vm.flashcardNotice?.isError == true }
            let spotted = (feedback.wrong + feedback.missing).joined().lowercased().contains("zytos") || (feedback.wrong + feedback.missing).joined().lowercased().contains("cytos")
            return (spotted && !feedback.correct.isEmpty && vm.cards.count > before, "falscher Ort erkannt \(spotted), Karten +\(vm.cards.count - before): " + feedback.markdown)
        }
        await step("karte_nochmal", only: only) {
            guard let card = vm.cards.first else { return (false, "keine Karte") }
            vm.startReview(.topic(bio.id)); vm.explainCardAgain(card)
            let done = await settle(vm)
            let kept = vm.reviewSession != nil
            vm.endReview()
            return (done && kept && answer().count > 100, failure() + answer().prefix(200))
        }
        await step("fehlertraining", only: only) {
            if vm.mistakes.isEmpty { var m = MistakeEntry(kind: .quiz, question: "Wo läuft die Glykolyse ab?"); m.givenAnswer = "Mitochondrium"; m.correctAnswer = "Zytosol"; m.topicId = bio.id; vm.mistakes = [m] }
            vm.startMistakeTraining()
            let done = await settle(vm)
            let card = vm.activeSession?.messages.last { $0.quizCard != nil }?.quizCard
            return (done && card != nil, failure() + (card?.question ?? answer()))
        }
        for (id, argument, expected) in [("diagram", "Glykolyse", "```mermaid"), ("simple", "", ""), ("summary", "", "#"), ("fall", "", "")] {
            await step("befehl_" + id, only: only) {
                vm.activeSessionId = main
                let count = vm.activeSession?.messages.count ?? 0
                self.command(id, argument, vm)
                let done = await settle(vm)
                let text = answer()
                return (done && (vm.activeSession?.messages.count ?? 0) > count && text.count > 100 && (expected.isEmpty || text.contains(expected)), failure() + text.prefix(260))
            }
        }
        await step("neu_erzeugen", only: only) {
            vm.activeSessionId = main
            let count = vm.activeSession?.messages.count ?? 0
            vm.regenerateLastAnswer()
            let done = await settle(vm)
            return (done && (vm.activeSession?.messages.count ?? 0) <= count && answer().count > 100, failure() + answer().prefix(120))
        }
        await step("bild", only: only) {
            vm.createNewChat(inTopic: bio.id)
            let picture = NSImage(size: NSSize(width: 520, height: 260), flipped: false) { rect in
                NSColor.white.setFill(); rect.fill()
                ("Hexokinase\nGlucose → Glucose-6-phosphat" as NSString).draw(at: NSPoint(x: 30, y: 110), withAttributes: [.font: NSFont.systemFont(ofSize: 28), .foregroundColor: NSColor.black])
                return true
            }
            guard let tiff = picture.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return (false, "Bild") }
            vm.sendMessage(text: "Was steht auf diesem Bild und was bedeutet es?", imageBase64: png.base64EncodedString())
            let done = await settle(vm)
            return (done && answer().lowercased().contains("hexokinase"), failure() + answer().prefix(200))
        }
        let pdf = out.appendingPathComponent("Lernzettel.pdf")
        await step("lernzettel_pdf", only: only) {
            guard let sheet = vm.topicStudySheet(topicId: bio.id) else { return (false, "leer") }
            try sheet.write(to: self.out.appendingPathComponent("Lernzettel.md"), atomically: true, encoding: .utf8)
            let ok = await StudySheetExporter.shared.renderPDF(sheet, to: pdf)
            let document = PDFDocument(url: pdf)
            return (ok && (document?.string?.contains("Glykolyse") ?? false), "\(document?.pageCount ?? 0) Seiten, \(sheet.count) Zeichen")
        }
        await step("pdf_lesen", only: only) {
            if !FileManager.default.fileExists(atPath: pdf.path) { _ = await StudySheetExporter.shared.renderPDF("# Niere\nDie GFR beträgt 120 ml/min.", to: pdf) }
            vm.createNewChat(inTopic: bio.id)
            vm.addDocument(url: pdf)
            _ = await wait(60) { vm.activeSession?.messages.last?.documentAttachment?.status == .completed }
            vm.sendMessage(text: "Fasse das angehängte Dokument in drei Stichpunkten zusammen.")
            let done = await settle(vm)
            return (done && answer().count > 80, failure() + answer().prefix(260))
        }
        await step("anki", only: only) {
            let result = try AnkiPackage.build(vm.cards, topics: vm.topics, noTopicName: "Ohne Thema", imageData: { ChatViewModel.cardImagePNG($0) })
            try result.data.write(to: self.out.appendingPathComponent("karten.apkg"))
            return (result.notes == vm.cards.count && result.notes > 0, "\(result.notes) Notizen, \(result.data.count) Bytes")
        }
        await step("formel_vorlesen", only: only) {
            await vm.prepareFormulas(in: "Es gilt $v = \\frac{V_{max} [S]}{K_m + [S]}$.")
            let formula = FormulaSpeaker.formulas(in: "Es gilt $v = \\frac{V_{max} [S]}{K_m + [S]}$.").first ?? ""
            let spoken = FormulaSpeaker.spokenByModel(formula, language: .de)
            return (spoken != nil && !(spoken ?? "\\").contains("\\"), spoken ?? "nil")
        }
        await step("zusammenfassen", only: only) {
            vm.activeSessionId = main
            let count = vm.sessions.count
            vm.compactChat()
            let done = await wait(400) { vm.activeSessionId != main || vm.sessions.count > count }
            let text = vm.activeSession?.messages.map(\.content).joined(separator: " ") ?? ""
            return (done && text.lowercased().contains("glykolyse"), "\(text.count) Zeichen: \(text.prefix(200))")
        }
        XCTAssertFalse(lines.contains { $0.hasPrefix("--") }, lines.filter { $0.hasPrefix("--") }.joined(separator: "\n"))
    }
}
