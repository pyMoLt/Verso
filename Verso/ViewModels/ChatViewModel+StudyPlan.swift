import Foundation

// MARK: - Lernplan

/// Was in einen neuen Lernplan einfließt (Dialog „Lernplan erstellen“).
struct StudyPlanRequest {
    var topicId: UUID
    var examScope = ""
    var useDocuments = true
    var useChats = true
    /// Dieser eine Chat mit Verlauf, zusätzlich zur Übersicht aller Chats.
    var chatId: UUID?
    var useWeb = false
    /// Vortest: Frage und Antwort (leer = „weiß ich nicht“).
    var pretest: [(question: String, answer: String)] = []
    var examDate: Date?
    var minutesPerDay: Int? = 45

    var sources: [PlanSource] {
        var result: [PlanSource] = []
        if !examScope.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { result.append(.examScope) }
        if useDocuments { result.append(.documents) }
        if useChats || chatId != nil { result.append(.chats) }
        if useWeb { result.append(.web) }
        if !pretest.isEmpty { result.append(.pretest) }
        return result
    }
}

extension ChatViewModel {

    // MARK: Lesen

    /// Plan, der für ein Thema gilt: der eigene, sonst der des Oberthemas.
    func planOwner(for topicId: UUID?) -> Topic? {
        guard let topic = topic(id: topicId) else { return nil }
        if topic.plan != nil { return topic }
        if let parent = self.topic(id: topic.parentId), parent.plan != nil { return parent }
        return nil
    }

    /// Offene Schritte aller Themen, die heute fällig sind (Tagesansicht).
    func planStepsDueToday(scope: LearnScope = .all) -> [(topic: Topic, step: PlanStep)] {
        topics.filter { topic in
            switch scope {
            case .all: return !topic.isArchived
            case .noTopic: return false
            case .topic(let id): return topicFamily(id).contains(topic.id)
            }
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        .flatMap { topic in (topic.plan?.stepsDue() ?? []).map { (topic, $0) } }
    }

    // MARK: Ändern

    func setPlan(_ plan: StudyPlan?, for topicId: UUID) {
        updateTopic(topicId) { $0.plan = plan }
    }

    func updatePlan(for topicId: UUID, _ change: (inout StudyPlan) -> Void) {
        updateTopic(topicId) { topic in
            guard var plan = topic.plan else { return }
            change(&plan)
            topic.plan = plan
        }
    }

    func setPlanStepDone(topicId: UUID, stepId: UUID, done: Bool) {
        updatePlan(for: topicId) { $0.setDone(stepId, done) }
    }

    /// Macht aus Modell-Schritten Planschritte mit Datum (Tag 1 = heute).
    static func planSteps(from raw: [StudyPlanParser.RawStep], examDate: Date?, start: Date = Date()) -> [PlanStep] {
        let hasDays = raw.contains { $0.day != nil }
        let dates = hasDays ? StudyPlan.dates(forDays: raw.map(\.day), start: start, examDate: examDate) : []
        return raw.enumerated().map { index, step in
            PlanStep(title: step.title, detail: step.detail,
                     dueDate: hasDays ? dates[index] : nil, kind: step.kind)
        }
    }

    // MARK: Schritt starten

    /// Startet einen Schritt je nach Art: Lernen → Chat mit Auftrag (verknüpft), Wiederholen →
    /// Lernrunde des Themas, Erklär's mir zurück → eigener Chat, Probeklausur → Einrichten.
    func startPlanStep(topicId: UUID, stepId: UUID) {
        guard let topic = topic(id: topicId), let plan = topic.plan,
              let step = plan.steps.first(where: { $0.id == stepId }) else { return }
        // Schon gestartet und der Chat ist noch da: dorthin zurück.
        if let linked = step.linkedSessionId, sessions.contains(where: { $0.id == linked }) {
            activeSessionId = linked
            showChat()
            return
        }
        switch step.kind {
        case .review:
            learnScope = .topic(topicId)
            if dueCount(topic: topicId) > 0 { startReview(.topic(topicId)) } else { navigate(to: .learn(.today)) }
        case .exam:
            overlay = .examSetup(topicId: topicId)
        case .explainBack:
            if let sessionId = startExplainBack(term: step.title, topicId: topicId) {
                updatePlan(for: topicId) { $0.link(stepId, session: sessionId) }
            }
        case .learn:
            createNewChat(inTopic: topicId)
            guard let sessionId = activeSession?.id else { return }
            updatePlan(for: topicId) { $0.link(stepId, session: sessionId) }
            let detail = step.detail.isEmpty ? "" : " (\(step.detail))"
            let prompt = L("Lernplan-Schritt „\(step.title)“\(detail) im Thema \(topic.name): Erkläre mir das Wichtigste dazu Schritt für Schritt, so wie es für die Prüfung gebraucht wird. Stelle mir am Ende zwei kurze Kontrollfragen.")
            if isStreaming {
                NotificationCenter.default.post(name: .prefillInput, object: nil, userInfo: ["text": prompt])
            } else {
                sendMessage(text: prompt, displayText: L("Lernplan: \(step.title)"))
            }
        }
    }

    // MARK: Lernplan aus dem Chat

    /// Öffnet „Lernplan erstellen“ mit dem aktiven Chat als Quelle. Ein genanntes Thema wird
    /// genommen oder angelegt; ohne Thema fragt Verso nach dem Namen.
    func openPlanDialogForChat(topicName: String = "") {
        let name = topicName.trimmingCharacters(in: .whitespacesAndNewlines)
        let session = activeSession
        let topicId: UUID?
        if !name.isEmpty {
            topicId = createTopic(name: name)?.id
            if let topicId, let session, topic(for: session) == nil { assignTopic(topicId, toSession: session.id) }
        } else if let session {
            topicId = planTopic(for: session, title: L("Lernplan erstellen"))
        } else {
            topicId = TopicPrompt.askName(title: L("Lernplan erstellen"), message: L("Zu welchem Thema gehört der Plan?"))
                .flatMap { createTopic(name: $0)?.id }
        }
        guard let topicId else { return }
        let hasContent = session?.messages.contains { $0.role == "user" || $0.role == "assistant" } ?? false
        overlay = .studyPlan(topicId: topicId, edit: false, chatId: hasContent ? session?.id : nil)
    }

    /// Thema des Chats; fehlt es, fragt Verso nach dem Namen, legt es an und ordnet den Chat zu.
    private func planTopic(for session: ChatSession, title: String) -> UUID? {
        if let id = session.topicId.flatMap({ topic(id: $0)?.id }) { return id }
        guard let name = TopicPrompt.askName(title: title, message: L("Zu welchem Thema gehört der Plan?"),
                                             initial: session.suggestedTopicName ?? (session.messages.isEmpty ? "" : session.displayTitle)),
              let created = createTopic(name: name) else { return nil }
        assignTopic(created.id, toSession: session.id)
        return created.id
    }

    /// Verlauf eines Chats für den Plan: Anhänge gekürzt, bei langen Chats zählt das Ende.
    func chatTranscript(sessionId: UUID, limit: Int) -> String {
        guard let session = (sessions + archivedSessions).first(where: { $0.id == sessionId }) else { return "" }
        var parts: [String] = []
        var used = 0
        for message in session.messages.reversed() where message.role == "user" || message.role == "assistant" {
            var text = (message.displayText ?? message.content).trimmingCharacters(in: .whitespacesAndNewlines)
            if let attachment = message.documentAttachment {
                text += "\n[\(attachment.url.lastPathComponent)] " + attachment.extractedText.prefix(1_500)
            }
            guard !text.isEmpty else { continue }
            guard used < limit else { break }
            let line = (message.role == "user" ? "Lernender: " : "Verso: ") + String(text.prefix(min(2_000, limit - used)))
            parts.append(line)
            used += line.count
        }
        return parts.reversed().joined(separator: "\n\n")
    }

    // MARK: Als Lernplan anheften

    /// Ist die Liste einer Antwort wirklich ein Lernplan? Entweder nennt sie Tage oder Wochen, oder
    /// die Frage bat darum. Sonst bekäme jede Aufzählung den Vorschlag.
    static func isPlanList(_ text: String, question: String) -> Bool {
        let steps = planCandidates(in: text)
        guard steps.count >= 3 else { return false }
        if steps.filter({ $0.day != nil }).count >= 2 { return true }
        let pattern = #"lern-?plan|lernzeitplan|(study|learning|revision) ?(plan|schedule)"#
        return question.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Zeigt unter dieser Antwort „Als Lernplan übernehmen“.
    func suggestsPlan(for message: ChatMessage) -> Bool {
        guard message.role == "assistant", Self.planCandidates(in: message.content).count >= 3,
              let session = sessions.first(where: { $0.messages.contains { $0.id == message.id } }),
              session.kind != .explainBack,
              let index = session.messages.firstIndex(where: { $0.id == message.id }) else { return false }
        let question = session.messages[..<index].last { $0.role == "user" }
        return Self.isPlanList(message.content, question: (question?.displayText ?? question?.content) ?? "")
    }

    /// Listenpunkte, die eine Antwort als Lernplan hergibt (mindestens zwei).
    static func planCandidates(in text: String) -> [StudyPlanParser.RawStep] {
        let steps = StudyPlanParser.steps(fromAnswer: text)
        return steps.count >= 2 ? steps : []
    }

    /// Übernimmt die Liste einer Antwort als Lernplan des Chat-Themas. Ohne Thema wird eins
    /// angelegt; ein vorhandener Plan wird nach Rückfrage ersetzt oder ergänzt.
    func pinMessageAsPlan(messageId: UUID) {
        guard let session = sessions.first(where: { $0.messages.contains { $0.id == messageId } }),
              let message = session.messages.first(where: { $0.id == messageId }) else { return }
        let raw = Self.planCandidates(in: message.content)
        guard !raw.isEmpty else {
            addSystemMessage(text: L("In dieser Antwort steht keine Liste, die ein Lernplan sein könnte."))
            return
        }
        adoptPlan(raw, session: session)
    }

    /// Schritte als Plan des Chat-Themas anlegen (Liste einer Antwort oder Datei). Liefert das Thema.
    @discardableResult
    func adoptPlan(_ raw: [StudyPlanParser.RawStep], session: ChatSession) -> UUID? {
        guard let topicId = planTopic(for: session, title: L("Lernplan anheften")), let topic = topic(id: topicId) else { return nil }
        let steps = Self.planSteps(from: raw, examDate: topic.examDate)
        if let existing = topic.plan, !existing.steps.isEmpty {
            switch StudyPlanPrompt.confirmReplace(topicName: topic.name) {
            case .replace:
                break
            case .append:
                updatePlan(for: topicId) { $0.steps.append(contentsOf: steps) }
                return topicId
            case .cancel:
                return nil
            }
        }
        var plan = StudyPlan(title: L("Lernplan \(topic.name)"), steps: steps, examDate: topic.examDate,
                             sources: [.chatAnswer])
        plan.showsInChat = true
        setPlan(plan, for: topicId)
        return topicId
    }

    // MARK: Erzeugen (7.2) und Vortest (7.3)

    /// Kurze Fragen, mit denen der Plan bei Lücken ansetzen kann.
    func generatePretest(topicId: UUID, examScope: String) async -> [String]? {
        guard let topic = topic(id: topicId) else { return nil }
        let scope = examScope.trimmingCharacters(in: .whitespacesAndNewlines)
        let prompt = """
        Erstelle einen kurzen Vortest für das Thema „\(topic.name)“: 6 offene Fragen, die zeigen, \
        was der Lernende schon kann und wo Lücken sind. Von Grundlagen zu schwierigeren Fragen, \
        jede in einem Satz. \(languageHint)
        \(scope.isEmpty ? "" : "Prüfungsstoff:\n\(String(scope.prefix(2_000)))\n")
        Antworte nur mit JSON: {"questions": ["…"]}
        """
        guard let raw = await sendInvisiblePrompt(prompt, context: [], useBackgroundJobModel: false,
                                                  jsonSchema: ("pretest", StudyPlanParser.pretestSchema)) else { return nil }
        let questions = StudyPlanParser.pretestQuestions(from: raw)
        return questions.isEmpty ? nil : questions
    }

    /// Erzeugt Schritte für die Vorschau; nil, wenn das Modell nicht erreichbar war.
    func generatePlanSteps(_ request: StudyPlanRequest) async -> [PlanStep]? {
        guard let topic = topic(id: request.topicId) else { return nil }
        var sections: [String] = []
        let scope = request.examScope.trimmingCharacters(in: .whitespacesAndNewlines)
        if !scope.isEmpty { sections.append("Prüfungsstoff:\n" + String(scope.prefix(3_000))) }
        if request.useDocuments {
            let excerpt = topicDocumentExcerpt(topicId: topic.id, limit: 5_000)
            if !excerpt.isEmpty { sections.append("Auszüge aus Dokumenten:\n" + excerpt) }
        }
        if let chatId = request.chatId {
            let transcript = chatTranscript(sessionId: chatId, limit: 7_000)
            if !transcript.isEmpty { sections.append("Dieser Chat ist die wichtigste Grundlage (Verlauf):\n" + transcript) }
        }
        if request.useChats {
            let digest = topicChatDigest(topicId: topic.id, limit: 15)
            if !digest.isEmpty { sections.append("Bisherige Chats (Titel und erste Frage):\n" + digest) }
        }
        if request.useWeb, searchEnabled {
            let web = await planWebResearch(topicName: topic.name)
            if !web.isEmpty { sections.append("Websuche nach Kernthemen:\n" + web) }
        }
        if !request.pretest.isEmpty {
            let lines = request.pretest.map { item in
                "- \(item.question)\n  Antwort: \(item.answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "(weiß ich nicht)" : String(item.answer.prefix(300)))"
            }
            sections.append("Vortest (setze bei den Lücken an):\n" + lines.joined(separator: "\n"))
        }

        var frame: [String] = []
        let calendar = Calendar.current
        if let examDate = request.examDate,
           let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: Date()), to: calendar.startOfDay(for: examDate)).day {
            frame.append(days > 0 ? "Die Prüfung ist in \(days) Tagen (Tag \(days + 1) = Prüfungstag, der Plan endet spätestens an Tag \(days))."
                                  : "Die Prüfung ist sehr bald – plane kompakt in wenigen Tagen.")
        }
        if let minutes = request.minutesPerDay { frame.append("Zeit pro Tag: etwa \(minutes) Minuten.") }

        let prompt = """
        Erstelle einen Lernplan für das Thema „\(topic.name)“ mit 5 bis 12 Schritten in sinnvoller Reihenfolge.
        Jeder Schritt hat einen kurzen Titel (höchstens 8 Wörter), eine Beschreibung in einem Satz, \
        den Tag (1 = heute) und eine Art: learn (Neues lernen), review (Karten wiederholen), \
        explainBack (einen Begriff in eigenen Worten zurückerklären) oder exam (Probeklausur).
        Baue Wiederholungen in Abständen ein und setze eine Probeklausur kurz vor das Ende.
        \(frame.joined(separator: " "))
        \(languageHint)

        \(sections.isEmpty ? "Es liegt kein Material vor – plane nach dem üblichen Stoff des Themas." : sections.joined(separator: "\n\n"))

        Antworte nur mit JSON: {"steps": [{"title": "…", "detail": "…", "day": 1, "kind": "learn"}]}
        """
        guard let raw = await sendInvisiblePrompt(prompt, context: [], useBackgroundJobModel: false,
                                                  maxTokens: 2_000,
                                                  jsonSchema: ("study_plan", StudyPlanParser.planSchema)) else { return nil }
        return Self.planSteps(from: StudyPlanParser.steps(from: raw), examDate: request.examDate)
    }

    /// Sprache der Ausgabe für Modell-Aufträge (Oberflächensprache).
    var languageHint: String {
        appLanguage == .german ? "Schreibe auf Deutsch." : "Write in English."
    }

    // MARK: Material eines Themas

    /// Gekürzte Texte der Dokumente aus den Chats des Themas (mit Unterthemen).
    func topicDocumentExcerpt(topicId: UUID, limit: Int) -> String {
        let family = topicFamily(topicId)
        var seen: Set<String> = []
        var parts: [String] = []
        var used = 0
        for session in (sessions + archivedSessions) where session.topicId.map(family.contains) ?? false {
            for message in session.messages {
                guard let attachment = message.documentAttachment else { continue }
                let name = attachment.url.lastPathComponent
                let text = attachment.extractedText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty, seen.insert(name).inserted, used < limit else { continue }
                let share = min(1_500, limit - used)
                parts.append("[\(name)]\n" + String(text.prefix(share)))
                used += share
            }
        }
        return parts.joined(separator: "\n\n")
    }

    /// Titel und erste Frage der Chats eines Themas (neueste zuerst).
    func topicChatDigest(topicId: UUID, limit: Int) -> String {
        let family = topicFamily(topicId)
        return (sessions + archivedSessions)
            .filter { $0.topicId.map(family.contains) ?? false }
            .sorted { $0.lastActivityDate > $1.lastActivityDate }
            .prefix(limit)
            .map { session in
                let question = session.messages.first { $0.role == "user" }.map { ($0.displayText ?? $0.content) } ?? ""
                let short = question.replacingOccurrences(of: "\n", with: " ").prefix(150)
                return "- \(session.displayTitle)" + (short.isEmpty ? "" : ": \(short)")
            }
            .joined(separator: "\n")
    }

    /// Wenige Suchtreffer zu den Kernthemen; leer bei Fehlern (der Plan entsteht trotzdem).
    private func planWebResearch(topicName: String) async -> String {
        let query = appLanguage == .german ? "\(topicName) Prüfung wichtigste Themen" : "\(topicName) exam key topics"
        let headers = searxngHeaders(for: activeSearXNGServer)
        guard let results = try? await SearchService.shared.search(query: query, baseURL: searxngURL, limit: 5,
                                                                   timeout: 25, headers: headers) else { return "" }
        return String(SearchService.formatResults(results, query: query).prefix(2_500))
    }
}
