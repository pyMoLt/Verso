import AppKit
@testable import Verso

/// Beispielthema mit allem, was es gibt, für die Bildstrecke der Dialoge (VERSO_GALLERY_DEMO).
@MainActor
enum GalleryDemo {
    static let format = #"""
    # Glykolyse im Überblick
    Die **Glykolyse** baut *Glucose* zu ***Pyruvat*** ab – ~~elf~~ zehn Schritte, `Zytosol`. Netto entstehen 2 ATP, siehe [Wikipedia](https://de.wikipedia.org/wiki/Glykolyse).

    ## Ablauf
    1. Vorbereitung
       - Hexokinase: Glucose → G6P
       - Phosphofruktokinase-1
         - gehemmt durch ATP
         - aktiviert durch AMP und Fructose-2,6-bisphosphat
    2. Ertrag
       1. GAPDH liefert NADH
       2. Pyruvatkinase liefert ATP

    - [x] Investitionsphase
    - [ ] Ertragsphase

    ### Formeln
    Im Text steht $\Delta G = \Delta G^{\circ\prime} + RT\ln Q$, abgesetzt:

    $$v = \frac{V_{max}\,[S]}{K_m + [S]} \qquad \int_0^\infty e^{-x^2}\,dx = \frac{\sqrt{\pi}}{2}$$

    $$\ce{C6H12O6 + 2 NAD+ + 2 ADP + 2 P_i -> 2 C3H4O3 + 2 NADH + 2 H+ + 2 ATP + 2 H2O}$$

    > **Merke:** Fructose-1,6-bisphosphat aktiviert die Pyruvatkinase.
    > Das heißt Vorwärtsaktivierung.

    ### Tabelle
    | Schritt | Enzym | ΔG°′ (kJ/mol) | Regulation | Besonderheit in Erythrozyten |
    |:--|:--|--:|:-:|:--|
    | 1 | Hexokinase | −16,7 | G6P hemmt | Isoform I |
    | 3 | PFK-1 | −14,2 | ATP hemmt, AMP aktiviert | Schlüsselenzym |
    | 10 | Pyruvatkinase | −31,4 | F-1,6-BP aktiviert | Mangel führt zu hämolytischer Anämie |

    ### Code
    ```python
    import numpy as np
    def michaelis_menten(s, vmax=100.0, km=2.0):
        """Reaktionsgeschwindigkeit, hier mit einer absichtlich sehr langen Zeile, die seitlich rollen muss."""
        return vmax * s / (km + s)  # µmol/min
    print(michaelis_menten(np.linspace(0, 20, 5)))
    ```

    ```mermaid
    flowchart LR
      A[Glucose] --> B[G6P] --> C[F6P] --> D[F-1,6-BP] --> E[Pyruvat]
      E -->|aerob| F[Acetyl-CoA]
      E -->|anaerob| G[Laktat]
    ```

    ---
    #### Zum Schluss
    Kurz gesagt: Sechs Kohlenstoffe hinein, zweimal drei heraus. 🧬
    """#

    static func fill(_ vm: ChatViewModel) throws {
        let day = 86_400.0, now = Date()
        var bio = Topic(name: "Biochemie", color: .violet, symbol: "flask", examDate: now.addingTimeInterval(23 * day))
        bio.reviewsPerDay = 8
        bio.plan = StudyPlan(title: "Biochemie bis zur Prüfung", steps: [
            PlanStep(title: "Glykolyse: Bilanz und Orte", detail: "ATP und NADH je Schritt", dueDate: now.addingTimeInterval(-2 * day), isDone: true),
            PlanStep(title: "Regulation der Glykolyse", detail: "PFK-1, Hexokinase, Pyruvatkinase", dueDate: now.addingTimeInterval(-day), kind: .review, isDone: true),
            PlanStep(title: "Gluconeogenese", detail: "Umgehungsreaktionen und ihre Enzyme, Abgleich mit der Glykolyse", dueDate: now),
            PlanStep(title: "Citratzyklus frei erklären", dueDate: now.addingTimeInterval(3 * day), kind: .explainBack),
            PlanStep(title: "Probeklausur Stoffwechsel", dueDate: now.addingTimeInterval(14 * day), kind: .exam),
        ], examDate: bio.examDate, minutesPerDay: 45)
        let enzymes = Topic(name: "Enzymkinetik", parentId: bio.id, color: .ocean, symbol: "function")
        let physio = Topic(name: "Physiologie", color: .coral)
        vm.topics = [bio, enzymes, physio]

        let image = UUID()
        let picture = NSImage(size: NSSize(width: 640, height: 360), flipped: false) { rect in
            NSColor.white.setFill(); rect.fill()
            NSColor.systemTeal.setStroke()
            let path = NSBezierPath(); path.lineWidth = 5; path.move(to: NSPoint(x: 40, y: 40))
            path.curve(to: NSPoint(x: 600, y: 310), controlPoint1: NSPoint(x: 90, y: 300), controlPoint2: NSPoint(x: 260, y: 300)); path.stroke()
            ("Sättigungskurve" as NSString).draw(at: NSPoint(x: 230, y: 150), withAttributes: [.font: NSFont.systemFont(ofSize: 26)])
            return true
        }
        try FileManager.default.createDirectory(at: AppStorageLocation.imageFile(id: image).deletingLastPathComponent(), withIntermediateDirectories: true)
        if let tiff = picture.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try png.write(to: AppStorageLocation.imageFile(id: image))
        }
        var shot = ChatMessage(role: "user", content: "Was zeigt diese Kurve? Bitte mit `Km` und einem Beispiel.")
        shot.imageID = image
        let folder = FileManager.default.temporaryDirectory
        let script = ChatMessage(role: "document", content: "", documentAttachment: DocumentAttachment(url: folder.appendingPathComponent("VL 04 Glykolyse.pdf"), status: .completed))
        var formatChat = ChatSession(title: "Glykolyse", messages: [script, ChatMessage(role: "user", content: "Erklär mir die Glykolyse mit allem Drum und Dran."), ChatMessage(role: "assistant", content: format)])
        var imageChat = ChatSession(title: "Sättigungskurve", messages: [shot, ChatMessage(role: "assistant", content: "Das ist eine **Sättigungskurve**. Bei $K_m$ ist die halbe Höchstgeschwindigkeit erreicht.")])
        var broken = ChatMessage(role: "assistant", content: "")
        broken.errorMessage = L("Der Endpunkt ist nicht erreichbar.")
        var errorChat = ChatSession(title: "Fehlerfall", messages: [ChatMessage(role: "user", content: "Was ist Osmose?"), broken])
        formatChat.topicId = bio.id; formatChat.topicSource = .auto; imageChat.topicId = enzymes.id; errorChat.topicId = physio.id
        vm.sessions = [formatChat, imageChat, errorChat]
        vm.activeSessionId = formatChat.id

        func card(_ front: String, _ back: String, _ topic: UUID, new: Bool = false, kind: FlashcardKind = .basic) -> Flashcard {
            var card = Flashcard(front: front, back: back, dueDate: now.addingTimeInterval(-3600), topicId: topic, kind: kind)
            card.createdAt = now; card.sourceTitle = "Glykolyse"; card.sourceSessionId = formatChat.id
            if !new { card.stability = 4; card.difficulty = 5; card.repetitionCount = 2; card.lastReviewedAt = now.addingTimeInterval(-4 * day) }
            return card
        }
        var cards: [Flashcard] = [card("Welcher Metabolit aktiviert die Pyruvatkinase allosterisch?", "**Fructose-1,6-bisphosphat** (Vorwärtsaktivierung). Es gilt $K_{0,5}$ sinkt.", bio.id),
                    card("Die PFK-1 wird durch {{c1::AMP}} aktiviert und durch {{c1::ATP}} gehemmt.", "", bio.id, kind: .cloze)]
        for number in 1...11 { cards.append(card("Frage \(number) zur Glykolyse", "Antwort \(number)", bio.id)) }
        cards += [card("Was ist die GFR?", "Glomeruläre Filtrationsrate, etwa 120 ml/min", physio.id), card("Was ist Osmose?", "Wasserdurchtritt durch eine Membran", physio.id, new: true)]
        vm.cards = cards
        vm.trashedCards = [TrashedCard(card: card("Was hemmt die Hexokinase?", "Glucose-6-phosphat, das **Produkt** der Reaktion.", bio.id), deletedAt: now.addingTimeInterval(-6 * day)),
                           TrashedCard(card: card("Was ist ein Isoenzym?", "Gleiche Reaktion, anderes Protein", physio.id), deletedAt: now.addingTimeInterval(-20 * day))]
        vm.reviewLog = (0..<60).map { (number: Int) -> ReviewLogEntry in ReviewLogEntry(date: now.addingTimeInterval(-Double(number % 12 + 1) * day), cardId: cards[number % 10].id, topicId: bio.id, rating: number % 7 == 0 ? "again" : "good", wasNew: number % 5 == 0, seconds: 9) }
        var mistake = MistakeEntry(kind: .quiz, question: "Welches Enzym ist geschwindigkeitsbestimmend?")
        mistake.givenAnswer = "Hexokinase"; mistake.correctAnswer = "Phosphofruktokinase-1"; mistake.topicId = bio.id; mistake.subject = "Biochemie"
        vm.mistakes = [mistake]
        vm.glossaries[bio.id] = [GlossaryEntry(term: "Allosterie", definition: "Regulation eines Enzyms an einer Stelle außerhalb des aktiven Zentrums.", sourceSessionId: formatChat.id),
                                 GlossaryEntry(term: "Km", definition: "Substratkonzentration bei halber Höchstgeschwindigkeit."),
                                 GlossaryEntry(term: "Substratkettenphosphorylierung", definition: "ATP-Bildung durch direkte Übertragung einer Phosphatgruppe von einem energiereichen Zwischenprodukt, ohne Atmungskette.")]
        let questions = [ExamQuestion(prompt: "Erkläre, warum die **PFK-1** das Schlüsselenzym der Glykolyse ist.", kind: .explain, rubric: "", modelAnswer: "Sie katalysiert den ersten *spezifischen*, irreversiblen Schritt; $\\Delta G \\ll 0$."),
                         ExamQuestion(prompt: "Welches Enzym liefert NADH?", kind: .choice, rubric: "", modelAnswer: "GAPDH", choices: ["Hexokinase", "GAPDH", "Enolase", "Aldolase"], correctChoice: 1),
                         ExamQuestion(prompt: "Ein Patient hat eine hämolytische Anämie bei Pyruvatkinase-Mangel. Warum?", kind: .caseStudy, rubric: "", modelAnswer: "Erythrozyten gewinnen ATP nur aus der Glykolyse.")]
        var running = ExamSession(topicId: bio.id, title: "Biochemie", questions: questions, timeLimitMinutes: 30, startedAt: now)
        running.answers[questions[0].id.uuidString] = "Weil sie den ersten irreversiblen Schritt nur für die Glykolyse macht."
        var done = ExamSession(topicId: bio.id, title: "Biochemie", createdAt: now.addingTimeInterval(-day), questions: questions)
        done.answers = running.answers; done.answers[questions[1].id.uuidString] = "1"; done.status = .done; done.finishedAt = now
        done.grades = [questions[0].id.uuidString: ExamGrade(score: 3, feedback: "Richtig, der irreversible Schritt ist genannt.", missing: ["Regulation durch ATP und AMP"]),
                       questions[1].id.uuidString: ExamGrade(score: 4, feedback: "Richtig."), questions[2].id.uuidString: ExamGrade(score: 0, feedback: "Keine Antwort.", missing: ["ATP nur aus Glykolyse", "Ionenpumpen fallen aus"])]
        vm.exams = [running, done]
        let workspace = ChatWorkspace(sessionID: formatChat.id.uuidString)
        try workspace.prepare()
        try "Tag;Thema\n1;Glykolyse".write(to: workspace.root.appendingPathComponent("lernplan.csv"), atomically: true, encoding: .utf8)
        vm.refreshFlashcardIndex()
    }

    static func pages(_ vm: ChatViewModel) -> [(String, (ChatViewModel) -> Void)] {
        let bio = vm.topics[0].id, format = vm.sessions[0].id, image = vm.sessions[1].id, broken = vm.sessions[2].id
        let running = vm.exams[0].id, done = vm.exams[1].id
        func chat(_ id: UUID) -> (ChatViewModel) -> Void { { $0.overlay = nil; $0.reviewSession = nil; $0.activeSessionId = id; $0.navigate(to: .chat) } }
        func over(_ overlay: AppOverlay, on id: UUID) -> (ChatViewModel) -> Void { { chat(id)($0); $0.overlay = overlay } }
        typealias Entry = (String, (ChatViewModel) -> Void)
        let first: [Entry] = [
            ("format", chat(format)), ("chat-image", chat(image)), ("chat-error", chat(broken)),
            ("topic", { $0.navigate(to: .topic(bio)) }), ("today", { $0.navigate(to: .learn(.today)) }),
            ("mistakes", { $0.navigate(to: .learn(.mistakes)) }), ("stats", { $0.navigate(to: .learn(.stats)) }),
            ("cards-search", { $0.showCards(matching: "aktiviert") }),
            ("review-front", { $0.startReview(.topic(bio)); if let first = $0.cards.first?.id { $0.reviewSession?.queue = [first] + $0.cards[1...3].map(\.id) } }),
            ("review-back", { $0.reviewSession?.isRevealed = true }),
            ("review-cloze", { $0.reviewSession?.queue.removeFirst(); $0.reviewSession?.isRevealed = false }),
            ("review-cloze-back", { $0.reviewSession?.isRevealed = true }),
            ("review-end", { $0.reviewSession?.queue = []; $0.reviewSession?.reviewed = 8; $0.reviewSession?.again = 2 }),
        ]
        let second: [Entry] = [
            ("exam-setup", { $0.reviewSession = nil; $0.navigate(to: .topic(bio)); $0.overlay = .examSetup(topicId: bio) }),
            ("exam-running", { $0.overlay = nil; $0.navigate(to: .exam(running)) }), ("exam-done", { $0.navigate(to: .exam(done)) }),
            ("dlg-plan-new", over(.studyPlan(topicId: bio, edit: false, chatId: format), on: format)),
            ("dlg-plan-edit", over(.studyPlan(topicId: bio, edit: true), on: format)),
            ("dlg-glossary", over(.glossary(topicId: bio), on: format)),
            ("dlg-card-new", over(.cardEditor(cardId: nil, topicId: bio), on: format)),
            ("dlg-card-edit", over(.cardEditor(cardId: vm.cards[0].id, topicId: bio), on: format)),
            ("dlg-files", over(.chatFiles, on: format)), ("dlg-screens", over(.chatScreenshots, on: image)),
            ("dlg-gallery", over(.screenshotGallery, on: image)),
            ("trash", { $0.overlay = nil; $0.navigate(to: .trash) }), ("trash-cards", { _ in }),
        ]
        // Vorschau in „Darstellung“ mit verschiedenen Einstellungen.
        func look(_ accent: AppearanceAccent, _ glass: AppearanceGlass, _ background: AppearanceBackground, font: Double = 1, topic: Bool = true, dock: Bool = true) -> (ChatViewModel) -> Void {
            { $0.overlay = nil; $0.appearance.accent = accent; $0.appearance.glass = glass; $0.appearance.background = background
              $0.chatFontSize = font; $0.colorFieldFollowsTopic = topic; $0.showMenuBarIcon = true; $0.isMenuBarApp = !dock; $0.openSettings(tab: "Appearance") }
        }
        let third: [Entry] = [("look-teal", look(.teal, .frosted, .off)), ("look-coral", look(.coral, .clear, .vivid, font: 1.25)),
                              ("look-graphite", look(.graphite, .solid, .off, topic: false, dock: false)), ("look-ocean", look(.ocean, .frosted, .subtle, topic: false)),
                              ("line", { $0.navigate(to: .chat) })]
        return first + second + third
    }
}
