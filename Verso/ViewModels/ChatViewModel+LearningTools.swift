import Foundation

// MARK: - Probeklausur, Erklär's mir zurück, Glossar

/// Einstellungen für eine neue Probeklausur.
struct ExamOptions {
    var topicId: UUID
    var count = 10
    var kinds: Set<ExamQuestionKind> = [.explain, .short, .caseStudy]
    var timeLimitMinutes: Int?
    var useCards = true
    var useChats = true
    var useDocuments = true
}

extension ChatViewModel {

    // MARK: Probeklausur erzeugen (7.4)

    /// Erzeugt und speichert eine Klausur; nil, wenn das Modell nicht erreichbar war oder keine
    /// Fragen lieferte (`lastInvisiblePromptError` sagt dann, warum).
    func createExam(_ options: ExamOptions) async -> ExamSession? {
        guard let topic = topic(id: options.topicId) else { return nil }
        var material: [String] = []
        if options.useCards {
            let sample = cards(in: .topic(topic.id)).filter { !$0.suspended }.shuffled().prefix(25)
            let lines = sample.map { card in
                card.kind == .cloze ? "- \(Cloze.answer(card.front))" : "- \(card.front) — \(card.back)"
            }
            if !lines.isEmpty { material.append("Karteikarten (Frage — Antwort):\n" + lines.joined(separator: "\n")) }
        }
        if options.useChats {
            let digest = topicChatDigest(topicId: topic.id, limit: 12)
            if !digest.isEmpty { material.append("Themen der bisherigen Chats:\n" + digest) }
        }
        if options.useDocuments {
            let excerpt = topicDocumentExcerpt(topicId: topic.id, limit: 5_000)
            if !excerpt.isEmpty { material.append("Auszüge aus Dokumenten:\n" + excerpt) }
        }
        let kinds = options.kinds.isEmpty ? [.explain] : options.kinds
        let kindNames = ExamQuestionKind.allCases.filter(kinds.contains).map { kind -> String in
            switch kind {
            case .explain: return "explain (Zusammenhang erklären, Freitext)"
            case .short: return "short (Kurzantwort in 1–2 Sätzen)"
            case .caseStudy: return "case (kurze Fallaufgabe mit Anwendung)"
            case .choice: return "choice (Multiple Choice mit 4 Antworten, genau eine richtig)"
            }
        }
        let materialText = material.isEmpty ? "Es liegt kein Material vor – nimm den üblichen Prüfungsstoff des Themas." : material.joined(separator: "\n\n")
        var questions: [ExamQuestion] = []
        // Lokale Modelle liefern manchmal zu wenige Fragen: Der Rest wird einmal nachgefordert.
        for _ in 0..<2 where questions.count < options.count {
            let missing = options.count - questions.count
            let known = questions.isEmpty ? "" : "\nDiese Fragen gibt es schon, stelle andere:\n" + questions.map { "- \($0.prompt)" }.joined(separator: "\n") + "\n"
            let prompt = """
            Erstelle eine Probeklausur zum Thema „\(topic.name)“ mit genau \(missing) \(missing == 1 ? "Frage" : "Fragen") auf Prüfungsniveau.
            Erlaubte Fragearten: \(kindNames.joined(separator: "; ")). Mische die erlaubten Arten.
            Zu jeder Frage: "rubric" = die Punkte, die eine volle Antwort enthalten muss (Stichpunkte), \
            "model_answer" = kurze Musterlösung. Bei choice: "choices" mit 4 Antworten und "answer_index" (ab 0); \
            sonst "choices": [] und "answer_index": -1.
            Frage Verständnis und Anwendung ab, nicht nur Auswendiggelerntes. \(languageHint)
            \(known)
            \(materialText)

            Antworte nur mit JSON: {"questions": [{"q": "…", "kind": "explain", "rubric": "…", "model_answer": "…", "choices": [], "answer_index": -1}]}
            """
            guard let raw = await sendInvisiblePrompt(prompt, context: [], useBackgroundJobModel: false,
                                                      maxTokens: max(4_000, missing * 500),
                                                      jsonSchema: ("mock_exam", ExamParser.questionsSchema)) else {
                if questions.isEmpty { return nil }
                break   // lieber eine kürzere Klausur als gar keine
            }
            questions += ExamParser.questions(from: raw, allowed: kinds).filter { new in !questions.contains { $0.prompt.caseInsensitiveCompare(new.prompt) == .orderedSame } }.prefix(missing)
        }
        guard !questions.isEmpty else {
            lastInvisiblePromptError = L("Die Antwort des Modells enthielt keine Fragen.")
            return nil
        }
        var exam = ExamSession(topicId: topic.id, title: L("Probeklausur \(topic.name)"), questions: questions)
        exam.timeLimitMinutes = options.timeLimitMinutes
        exam.startedAt = Date()
        exams.insert(exam, at: 0)
        ExamStore.save(exam)
        return exam
    }

    func exam(id: UUID) -> ExamSession? { exams.first { $0.id == id } }

    func updateExam(_ id: UUID, save: Bool = true, _ change: (inout ExamSession) -> Void) {
        guard let index = exams.firstIndex(where: { $0.id == id }) else { return }
        change(&exams[index])
        if save { ExamStore.save(exams[index]) }
    }

    func setExamAnswer(_ examId: UUID, questionId: UUID, answer: String) {
        updateExam(examId, save: false) { $0.answers[questionId.uuidString] = answer }
    }

    func saveExam(_ examId: UUID) {
        if let exam = exam(id: examId) { ExamStore.save(exam) }
    }

    func deleteExam(_ id: UUID) {
        exams.removeAll { $0.id == id }
        ExamStore.delete(id)
    }

    /// Angefangene Klausur eines Themas, die noch nicht abgegeben ist.
    func runningExam(topicId: UUID) -> ExamSession? {
        let family = topicFamily(topicId)
        return exams.first { $0.status != .done && ($0.topicId.map(family.contains) ?? false) }
    }

    /// Letzte abgeschlossene Klausur eines Themas (mit Unterthemen).
    func lastFinishedExam(topicId: UUID) -> ExamSession? {
        let family = topicFamily(topicId)
        return exams.first { $0.status == .done && ($0.topicId.map(family.contains) ?? false) }
    }

    // MARK: Bewerten (7.5)

    /// Gibt ab und bewertet Frage für Frage. Multiple Choice und leere Antworten ohne Modell.
    func submitExam(_ examId: UUID) async {
        guard let initial = exam(id: examId), initial.status != .done else { return }
        updateExam(examId) {
            $0.status = .grading
            $0.finishedAt = Date()
        }
        for question in initial.questions {
            guard exam(id: examId)?.grade(for: question) == nil || exam(id: examId)?.grade(for: question)?.failed == true else { continue }
            let answer = (exam(id: examId)?.answer(for: question) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let grade = await gradeExamAnswer(question, answer: answer)
            updateExam(examId) { $0.grades[question.id.uuidString] = grade }
        }
        updateExam(examId) { $0.status = .done }
        recordExamMistakes(examId)
    }

    func gradeExamAnswer(_ question: ExamQuestion, answer: String) async -> ExamGrade {
        if question.kind == .choice, let correct = question.correctChoice, let choices = question.choices {
            let chosen = Int(answer)
            let right = chosen == correct
            return ExamGrade(score: right ? ExamScoring.maxPerQuestion : 0,
                             feedback: right ? L("Richtig.") : L("Richtig wäre: \(choices.indices.contains(correct) ? choices[correct] : "")"),
                             missing: [])
        }
        guard !answer.isEmpty else {
            return ExamGrade(score: 0, feedback: L("Keine Antwort."), missing: [])
        }
        let prompt = """
        Bewerte die Antwort auf eine Prüfungsfrage mit 0 bis 4 Punkten (4 = vollständig und richtig, \
        0 = falsch oder am Thema vorbei). Halte dich an die Bewertungshinweise, sei fair, aber so streng \
        wie in einer echten Prüfung. "feedback": Begründung in 1–2 Sätzen. "missing": fehlende oder falsche \
        Punkte als Stichpunkte (leer, wenn nichts fehlt). \(languageHint)

        Frage: \(question.prompt)
        Bewertungshinweise: \(question.rubric)
        Musterlösung: \(question.modelAnswer)
        Antwort: \(String(answer.prefix(4_000)))

        Antworte nur mit JSON: {"score": 0, "feedback": "…", "missing": ["…"]}
        """
        guard let raw = await sendInvisiblePrompt(prompt, context: [], useBackgroundJobModel: false,
                                                  jsonSchema: ("exam_grade", ExamParser.gradeSchema)),
              let grade = ExamParser.grade(from: raw) else {
            return ExamGrade(score: 0, feedback: L("Bewertung nicht möglich – deine Antwort bleibt gespeichert."),
                             missing: [], failed: true)
        }
        return grade
    }

    /// Schwache Antworten landen in den Schwachstellen des Themas.
    private func recordExamMistakes(_ examId: UUID) {
        guard let exam = exam(id: examId) else { return }
        for question in exam.weakQuestions {
            var entry = MistakeEntry(kind: .exam, question: question.prompt)
            entry.givenAnswer = exam.answer(for: question).isEmpty ? nil : String(exam.answer(for: question).prefix(500))
            entry.correctAnswer = question.modelAnswer
            entry.explanation = exam.grade(for: question)?.feedback
            entry.topicId = exam.topicId
            entry.subject = topic(id: exam.topicId)?.name
            recordMistake(entry)
        }
    }

    /// „Karten daraus“: je schwacher Antwort eine Karte (Frage → Musterlösung). Gibt die Anzahl zurück.
    @discardableResult
    func cardsFromWeakAnswers(_ examId: UUID) -> Int {
        guard let exam = exam(id: examId) else { return 0 }
        let existing = Set(cards.map { $0.front })
        let new = exam.weakQuestions
            .filter { !existing.contains($0.prompt) }
            .map { question in
                Flashcard(front: question.prompt,
                          back: question.modelAnswer.isEmpty ? question.rubric : question.modelAnswer,
                          topicId: exam.topicId)
            }
        return addCards(new, fromSession: nil, group: L("Probeklausur"), topicId: .some(exam.topicId)).count
    }

    // MARK: Erklär's mir zurück (7.6)

    /// Legt einen Chat „Erklär's mir zurück“ im Thema an und öffnet ihn. Gibt seine ID zurück.
    @discardableResult
    func startExplainBack(term: String, topicId: UUID?) -> UUID? {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        createNewChat(inTopic: topicId)
        guard let index = sessions.firstIndex(where: { $0.id == activeSessionId }) else { return nil }
        sessions[index].kind = .explainBack
        sessions[index].explainTerm = trimmed
        sessions[index].title = String(L("Erklär's mir zurück: \(trimmed)").prefix(60))
        sessions[index].titleRefined = true
        sessions[index].messages.append(ChatMessage(
            role: "assistant",
            content: L("Erkläre mir **\(trimmed)** in eigenen Worten – so, als würdest du es jemandem beibringen. Danach sage ich dir, was stimmt, was noch fehlt und was nicht ganz passt.")))
        SessionStore.shared.save(sessions[index])
        return sessions[index].id
    }

    /// Antwort in einem „Erklär's mir zurück“-Chat: Nutzerblase sofort, dann die strukturierte Rückmeldung.
    func sendExplainBackAnswer(_ text: String) {
        guard let index = sessions.firstIndex(where: { $0.id == activeSessionId }),
              sessions[index].kind == .explainBack else { return }
        let sessionId = sessions[index].id
        let term = sessions[index].explainTerm ?? sessions[index].title
        let previousFollowUp = sessions[index].messages.last { $0.explainFeedback != nil }?.explainFeedback?.followUp
        sessions[index].messages.append(ChatMessage(role: "user", content: text))
        let pendingId = UUID()
        sessions[index].messages.append(ChatMessage(id: pendingId, role: "assistant", content: L("Ich prüfe deine Erklärung …")))
        explainBackChecking.insert(sessionId)
        let topicName = topic(id: sessions[index].topicId)?.name
        Task {
            let prompt = """
            Ein Studierender erklärt einen Fachbegriff in eigenen Worten. Prüfe die Erklärung fachlich.
            "correct": was stimmt (kurze Stichpunkte), "missing": wichtige Punkte, die fehlen, \
            "wrong": was falsch oder ungenau ist, "followUp": eine Rückfrage, die zum Weiterdenken anregt.
            Sei konkret und knapp, lobe nicht übertrieben. \(languageHint)

            Begriff: \(term)\(topicName.map { "\nThema: \($0)" } ?? "")\(previousFollowUp.map { "\nDie letzte Rückfrage war: \($0)" } ?? "")
            Erklärung: \(String(text.prefix(4_000)))

            Antworte nur mit JSON: {"correct": ["…"], "missing": ["…"], "wrong": ["…"], "followUp": "…"}
            """
            let raw = await sendInvisiblePrompt(prompt, context: [], useBackgroundJobModel: false,
                                                jsonSchema: ("explain_back", ExplainBackParser.schema))
            explainBackChecking.remove(sessionId)
            guard let sIndex = sessions.firstIndex(where: { $0.id == sessionId }),
                  let mIndex = sessions[sIndex].messages.firstIndex(where: { $0.id == pendingId }) else { return }
            if let raw, let feedback = ExplainBackParser.feedback(from: raw) {
                sessions[sIndex].messages[mIndex].content = feedback.markdown
                sessions[sIndex].messages[mIndex].explainFeedback = feedback
            } else if let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                sessions[sIndex].messages[mIndex].content = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                sessions[sIndex].messages[mIndex].content = ""
                sessions[sIndex].messages[mIndex].errorMessage = lastInvisiblePromptError ?? L("Endpunkt nicht erreichbar")
            }
            sessions[sIndex].messages[mIndex].timestamp = Date()
            SessionStore.shared.save(sessions[sIndex])
        }
    }

    /// „Karten aus Lücken“: Karten zu dem, was fehlte oder falsch war.
    func cardsFromExplainGaps(messageId: UUID) {
        guard let session = sessions.first(where: { $0.messages.contains { $0.id == messageId } }),
              let feedback = session.messages.first(where: { $0.id == messageId })?.explainFeedback,
              !feedback.gaps.isEmpty else { return }
        let term = session.explainTerm ?? session.title
        let sessionId = session.id
        backgroundJobStatus = L("Erstelle Karteikarten …")
        Task {
            let generated = await generateFlashcards(
                instruction: "Erstelle 1 bis 4 Karteikarten, die genau diese Lücken beim Begriff „\(term)“ schließen.",
                context: "Begriff: \(term)\nFehlt: \(feedback.missing.joined(separator: "; "))\nFalsch oder ungenau: \(feedback.wrong.joined(separator: "; "))")
            if backgroundJobStatus == L("Erstelle Karteikarten …") { backgroundJobStatus = nil }
            guard let generated, !generated.isEmpty else {
                flashcardNotice = FlashcardNotice(text: L("Karten konnten nicht erstellt werden – \(lastInvisiblePromptError ?? L("Endpunkt nicht erreichbar"))."),
                                                  sessionId: sessionId, cardIds: [], isError: true)
                return
            }
            let ids = addFlashcards(generated.prefix(4).map(\.card), to: sessionId, setTitle: L("Erklär's mir zurück"))
            flashcardNotice = FlashcardNotice(text: ids.count == 1 ? L("1 Karte gemerkt") : L("\(ids.count) Karten gemerkt"),
                                              sessionId: sessionId, cardIds: ids)
        }
    }

    // MARK: Glossar (7.7)

    func glossary(for topicId: UUID) -> [GlossaryEntry] {
        if let cached = glossaries[topicId] { return cached }
        let loaded = GlossaryStore.load(topicId)
        DispatchQueue.main.async { [weak self] in
            if self?.glossaries[topicId] == nil { self?.glossaries[topicId] = loaded }
        }
        return loaded
    }

    func setGlossary(_ entries: [GlossaryEntry], for topicId: UUID) {
        glossaries[topicId] = entries
        GlossaryStore.save(entries, for: topicId)
    }

    func deleteGlossaryEntry(_ entryId: UUID, topicId: UUID) {
        setGlossary(glossary(for: topicId).filter { $0.id != entryId }, for: topicId)
    }

    /// Nach einer Antwort in einem Themen-Chat: zählen und ab drei neuen Antworten im Hintergrund
    /// Begriffe sammeln, wenn das Modell frei ist.
    func noteAnswerForGlossary(sessionId: UUID) {
        guard autoGlossary,
              let session = sessions.first(where: { $0.id == sessionId }), session.kind != .explainBack,
              let topicId = topic(for: session)?.id,
              session.messages.last?.role == "assistant" else { return }
        glossaryPendingAnswers[topicId, default: 0] += 1
        guard glossaryPendingAnswers[topicId, default: 0] >= 3, !glossaryUpdating.contains(topicId) else { return }
        glossaryPendingAnswers[topicId] = 0
        Task {
            await waitUntilIdle()
            await updateGlossary(topicId: topicId, answers: 6)
        }
    }

    /// Sammelt Fachbegriffe aus den letzten Antworten des Themas. Gibt die Zahl neuer Begriffe zurück
    /// oder nil, wenn das Modell nicht erreichbar war.
    @discardableResult
    func updateGlossary(topicId: UUID, answers count: Int = 8) async -> Int? {
        guard let topic = topic(id: topicId), !glossaryUpdating.contains(topicId) else { return 0 }
        let family = topicFamily(topicId)
        let answers = sessions
            .filter { ($0.topicId.map(family.contains) ?? false) && $0.kind != .explainBack }
            .flatMap { session in session.messages.filter { $0.role == "assistant" && !$0.content.isEmpty && $0.errorMessage == nil }
                .map { (session.id, $0) } }
            .sorted { ($0.1.timestamp ?? .distantPast) > ($1.1.timestamp ?? .distantPast) }
            .prefix(count)
        guard !answers.isEmpty else { return 0 }
        glossaryUpdating.insert(topicId)
        defer { glossaryUpdating.remove(topicId) }
        let existing = glossary(for: topicId)
        let known = existing.map(\.term).prefix(80).joined(separator: ", ")
        let context = answers.map { String($0.1.content.prefix(1_500)) }.joined(separator: "\n---\n")
        let prompt = """
        Sammle aus diesen Antworten zum Thema „\(topic.name)“ bis zu 8 Fachbegriffe, die man für die Prüfung \
        kennen muss, jeweils mit einer Definition in einem Satz. Nur echte Fachbegriffe, keine allgemeinen Wörter.\
        \(known.isEmpty ? "" : " Diese Begriffe gibt es schon, nenne sie nicht noch einmal: \(known).") \(languageHint)

        Antworten:
        \(context)

        Antworte nur mit JSON: {"terms": [{"term": "…", "definition": "…"}]}
        """
        guard let raw = await sendInvisiblePrompt(prompt, context: [], useBackgroundJobModel: true,
                                                  jsonSchema: ("glossary", GlossaryParser.schema)) else { return nil }
        let terms = GlossaryParser.terms(from: raw)
        let sources = Array(answers)
        let merged = GlossaryParser.merge(terms, into: glossary(for: topicId)) { term in
            sources.first { $0.1.content.localizedCaseInsensitiveContains(term) }?.0
        }
        let added = merged.count - glossary(for: topicId).count
        setGlossary(merged, for: topicId)
        return added
    }

    /// Glossarbegriff als Karte in den Stapel des Themas.
    func glossaryEntryAsCard(_ entry: GlossaryEntry, topicId: UUID) {
        let front = L("Was bedeutet „\(entry.term)“?")
        guard !cards.contains(where: { $0.front == front && $0.topicId == topicId }) else { return }
        addCards([Flashcard(front: front, back: entry.definition, topicId: topicId)],
                 fromSession: entry.sourceSessionId, group: L("Glossar"), topicId: .some(topicId))
    }
}

// MARK: - Lernzettel je Thema

extension ChatViewModel {
    /// Markdown-Lernzettel eines Themas (mit Unterthemen).
    func topicStudySheet(topicId: UUID) -> String? {
        guard let topic = topic(id: topicId) else { return nil }
        let family = topicFamily(topicId)
        let chats = (sessions + archivedSessions)
            .filter { ($0.topicId.map(family.contains) ?? false) && $0.kind != .explainBack }
            .sorted { $0.date < $1.date }
            .prefix(30)
            .map { session in
                TopicStudySheet.ChatPart(
                    title: session.displayTitle,
                    answers: session.messages
                        .filter { $0.role == "assistant" && $0.errorMessage == nil && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                        .suffix(3)
                        .map { TopicStudySheet.trimmedAnswer($0.content) })
            }
        return TopicStudySheet.markdown(topicName: topic.name, examDate: topic.examDate, plan: planOwner(for: topicId)?.plan,
                                        glossary: glossary(for: topicId), cards: cards(in: .topic(topicId)),
                                        chats: Array(chats))
    }

    func exportStudySheet(topicId: UUID, asPDF: Bool) {
        guard let markdown = topicStudySheet(topicId: topicId), let topic = topic(id: topicId) else { return }
        let name = L("Lernzettel \(topic.name)")
        if asPDF {
            StudySheetExporter.shared.exportPDF(markdown, suggestedName: name)
        } else {
            StudySheetExporter.shared.exportMarkdown(markdown, suggestedName: name)
        }
    }
}

// MARK: - Erinnerung

extension ChatViewModel {
    /// Plant die Erinnerungen der nächsten Woche neu (nur Tage mit fälligen Karten).
    func rescheduleLearningReminder() {
        guard reminderEnabled else {
            if reminderScheduled {
                LearningReminder.cancelAll()
                reminderScheduled = false
            }
            return
        }
        let reviews = withoutPausedTopics(cards).filter { !$0.suspended && !$0.isNew }.map(\.dueDate)
        let newToday = studyQueue(.all).filter(\.isNew).count
        let planned = LearningReminder.plan(reviewDueDates: reviews, newCards: newToday, minutes: reminderMinutes)
        LearningReminder.schedule(planned, secondsPerCard: LearnStats.secondsPerCard(reviewLog))
        reminderScheduled = true
    }
}

// MARK: - Vorlesen

extension ChatViewModel {
    func applyReadAloudSettings() {
        let controller = ReadAloudController.shared
        controller.settings = readAloudSettings
        controller.appLanguage = appLanguage == .german ? .de : .en
        if controller.speed != readAloudSettings.speed { controller.speed = readAloudSettings.speed }
        SpeechEngineHost.shared.unloadPolicy = readAloudSettings.unloadPolicy
    }

    func applyTranscriptionSettings() {
        let model = transcriptionModel, language = transcriptionLanguage, app: SpeechLanguage = appLanguage == .german ? .de : .en
        Task { await TranscriptionService.shared.configure(model: model, language: language, appLanguage: app) }
    }

    /// Sprachmodelle anderer Apps auf diesem Mac einmal übernehmen.
    func adoptSpeechModels() {
        guard !AppStorageLocation.isRunningUnitTests else { return }   // sonst landen echte Modelle in den Testdaten
        SpeechModelStore.shared.adoptLocalModels(speaking: readAloudEnabled, transcription: transcriptionEnabled,
                                                 language: appLanguage == .german ? .de : .en)
    }

    /// Stimme aus der Vorlese-Leiste wechseln: ab dem laufenden Satz mit der neuen weiter.
    func changeReadAloudVoice(_ voice: SpeechVoice) {
        readAloudSettings.voices[voice.language.rawValue] = voice.id
        applyReadAloudSettings()
        ReadAloudController.shared.voiceChanged()
    }

    /// Lässt das KI-Modell die Formeln einer Antwort in Worte fassen (ein Durchgang, gemerkt).
    /// Antwortet es nicht rechtzeitig oder unbrauchbar, sprechen die einfachen Regeln.
    func prepareFormulas(in markdown: String) async {
        let language = readAloudSettings.fixedLanguage
            ?? SpeechLanguageDetector.detect(ReadAloudPreparer.plainText(markdown, formulas: .keep), previous: nil, fallback: appLanguage == .german ? .de : .en)
        let missing = Array(FormulaSpeaker.formulas(in: markdown).filter { FormulaSpeaker.spokenByModel($0, language: language) == nil }.prefix(12))
        guard !missing.isEmpty else { return }
        let list = missing.enumerated().map { "\($0.offset + 1): \($0.element)" }.joined(separator: "\n")
        let prompt = """
        Schreibe jede Formel so, wie man sie in der Sprache „\(language.rawValue)“ laut vorliest: nur Worte, keine Symbole, kurz.
        Beispiel: \\frac{v_{max}}{2} → „v max geteilt durch zwei“.

        \(list)
        """
        let schema: [String: Any] = ["type": "object", "required": ["spoken"], "additionalProperties": false,
                                     "properties": ["spoken": ["type": "array", "items": ["type": "string"]]]]
        let work = Task { await sendInvisiblePrompt(prompt, context: [], useBackgroundJobModel: true, maxTokens: 900, jsonSchema: ("formeln", schema)) }
        let timeout = Task { try await Task.sleep(nanoseconds: 25_000_000_000); work.cancel() }
        let raw = await work.value
        timeout.cancel()
        guard let raw, let spoken = Self.jsonObject(raw)?["spoken"] as? [String], spoken.count == missing.count else { return }
        for (latex, text) in zip(missing, spoken) where !text.trimmingCharacters(in: .whitespaces).isEmpty {
            FormulaSpeaker.remember(text, for: latex, language: language)
        }
    }

    /// „Ab hier vorlesen“ an einer Markierung.
    func readAloud(messageId: UUID, from selection: String) {
        guard readAloudEnabled, let message = activeSession?.messages.first(where: { $0.id == messageId }) else { return }
        let controller = ReadAloudController.shared
        let isRunning = controller.messageId == messageId && controller.isActive && !controller.segments.isEmpty
        let segments = isRunning ? controller.segments
            : ReadAloudPreparer.segments(from: message.content, fixedLanguage: readAloudSettings.fixedLanguage,
                                         fallback: appLanguage == .german ? .de : .en, formulaMode: .simple)
        let index = ReadAloudController.segmentIndex(of: selection, in: segments)
        if controller.messageId == messageId, controller.isActive { controller.jump(toSegment: index) } else { readAloud(messageId: messageId, segment: index) }
    }

    /// Stimme laden, während die Maus schon über dem Lautsprecher steht. Wer nach jedem Vorlesen entlädt, will das nicht.
    func prewarmVoice() {
        guard readAloudEnabled, readAloudSettings.unloadPolicy != .afterEach else { return }
        SpeechEngineHost.shared.prewarm(readAloudSettings.fixedLanguage ?? (appLanguage == .german ? .de : .en), settings: readAloudSettings)
    }

    /// Letzte fertige Antwort des geöffneten Chats (Menübefehl).
    var lastReadableAnswerId: UUID? {
        guard readAloudEnabled, !isStreaming else { return nil }
        return activeSession?.messages.last { $0.role == "assistant" && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }?.id
    }

    /// „Vorlesen“ an einer Antwort; läuft sie schon, hält ein zweiter Klick an.
    func readAloud(messageId: UUID, segment: Int = 0) {
        guard readAloudEnabled, let session = activeSession,
              let message = session.messages.first(where: { $0.id == messageId }) else { return }
        let controller = ReadAloudController.shared
        applyReadAloudSettings()
        if controller.messageId == messageId, controller.isActive {
            controller.togglePause()
        } else {
            let sessionId = session.id, markdown = message.content
            // „Sofort“ wartet nicht auf das Modell: Noch unbekannte Formeln liest die einfache Umschreibung.
            guard readAloudSettings.formulaMode == .model, readAloudSettings.start != .instant else {
                controller.start(messageId: messageId, sessionId: sessionId, markdown: markdown, segment: segment)
                return
            }
            controller.prepare(messageId: messageId, sessionId: sessionId)
            Task {
                await prepareFormulas(in: markdown)
                guard controller.messageId == messageId, controller.state == .preparing else { return }
                controller.start(messageId: messageId, sessionId: sessionId, markdown: markdown, segment: segment)
            }
        }
    }
}

// MARK: - Audiodatei transkribieren

extension ChatViewModel {
    /// Transkribiert eine Audio- oder Videodatei auf dem Gerät und hängt das Ergebnis als
    /// „Transkript – Datei.md“ an den Chat.
    func addAudioTranscript(url: URL) {
        guard transcriptionEnabled, let idx = sessions.firstIndex(where: { $0.id == activeSessionId }) else { return }
        let base = url.deletingPathExtension().lastPathComponent
        let folder = AppStorageLocation.root.appendingPathComponent("transcripts", isDirectory: true)
        let target = folder.appendingPathComponent(L("Transkript – \(base)") + ".md")
        let attachment = DocumentAttachment(url: target, status: .processing, progressText: L("Transkribiere …"))
        let messageId = UUID()
        sessions[idx].messages.append(ChatMessage(id: messageId, role: "document", content: "", documentAttachment: attachment))
        guard TranscriptionService.active(preferred: transcriptionModel) != nil else {
            updateDocument(id: messageId, status: .failed, progress: 0,
                           statusText: TranscriptionService.TranscriptionError.notInstalled.localizedDescription, extractedText: "")
            return
        }
        let accessed = url.startAccessingSecurityScopedResource()
        Task {
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            do {
                updateDocument(id: messageId, status: .processing, progress: 0.1, statusText: L("Lese Audio …"), extractedText: "")
                let samples = try await TranscriptionService.samples(from: url)
                updateDocument(id: messageId, status: .processing, progress: 0.3,
                               statusText: L("Transkribiere \(Int(Double(samples.count) / 16_000 / 60) + 1) min …"), extractedText: "")
                let sections = try await TranscriptionService.shared.transcribeSections(samples: samples)
                let markdown = TranscriptionService.markdown(fileName: url.lastPathComponent, sections: sections)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try markdown.write(to: target, atomically: true, encoding: .utf8)
                updateDocument(id: messageId, status: .completed, progress: 1, statusText: L("Transkript fertig"), extractedText: markdown)
            } catch {
                updateDocument(id: messageId, status: .failed, progress: 0,
                               statusText: (error as? LocalizedError)?.errorDescription ?? UserFacingError.reason(error), extractedText: "")
            }
        }
    }
}
