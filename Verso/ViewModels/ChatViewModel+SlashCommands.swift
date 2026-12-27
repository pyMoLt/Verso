import Foundation

extension ChatViewModel {
    func setupSlashCommands() {
        let registry = slashCommandRegistry

        // Idempotent bei Mehrfachaufruf auf dieser Instanz.
        if !registry.commands.isEmpty { return }

        registry.register(command: SlashCommand(
            id: "compact", aliases: ["c"], description: "Fasst den Chat zusammen und startet eine neue Session", paramHint: "[Fokus]",
            action: { [weak self] arg in
                self?.compact(focus: arg)
            }
        ))

        registry.register(command: SlashCommand(
            id: "clear", aliases: ["new", "n"], description: "Neuer leerer Chat", paramHint: nil,
            action: { [weak self] _ in
                self?.createNewChat()
            }
        ))

        registry.register(command: SlashCommand(
            id: "model", aliases: ["m"], description: "Modell des aktiven Profils anzeigen/wechseln", paramHint: "[name]",
            action: { [weak self] arg in
                self?.handleModelCommand(arg)
            }
        ))

        registry.register(command: SlashCommand(
            id: "endpoint", aliases: ["ep"], description: "Endpunkt-Profil anzeigen/wechseln", paramHint: "[name]",
            action: { [weak self] arg in
                self?.handleEndpointCommand(arg)
            }
        ))

        registry.register(command: SlashCommand(
            id: "youtube", aliases: ["yt"], description: "YouTube-Transkript als Dokument importieren", paramHint: "<URL>",
            action: { [weak self] arg in
                guard let self,
                      let url = URL(string: arg.trimmingCharacters(in: .whitespacesAndNewlines)),
                      YouTubeTranscriptService.videoID(from: url) != nil else {
                    self?.addSystemMessage(text: L("Ungültige YouTube-URL – z. B. `/youtube https://www.youtube.com/watch?v=…` (oder einfach die URL direkt senden)."))
                    return
                }
                self.importYouTubeTranscript(from: url)
            }
        ))

        registry.register(command: SlashCommand(
            id: "verify", aliases: ["v"], description: "Prüft die letzte KI-Antwort per Websuche", paramHint: nil,
            action: { [weak self] _ in
                self?.verifyLastResponse()
            }
        ))

        registry.register(command: SlashCommand(
            id: "export", aliases: ["ex"], description: "Exportiert den Chat als Markdown", paramHint: nil,
            action: { [weak self] _ in
                self?.exportActiveChat()
            }
        ))

        registry.register(command: SlashCommand(
            id: "settings", aliases: ["s", "config"], description: "Einstellungen öffnen", paramHint: "[tab]",
            action: { arg in
                let tab = SlashCommandHelpers.settingsTabID(for: arg)
                NotificationCenter.default.post(name: .openSettingsRequested, object: nil, userInfo: ["tab": tab])
            }
        ))

        // MARK: Lernen & Recherche

        registry.register(command: SlashCommand(
            id: "search", aliases: ["web", "w"], description: "Gezielt im Web recherchieren (mit Belegen)", paramHint: "<Thema>",
            action: { [weak self] arg in
                guard self?.searchEnabled == true else {
                    self?.addSystemMessage(text: L("Die Web-Recherche ist ausgeschaltet – einschalten unter Einstellungen → Recherche."))
                    return
                }
                self?.sendSlashPrompt(arg, usage: "/search <Thema>") {
                    "Recherchiere mit `web_search` zu „\($0)“ und fasse die wichtigsten belegten Fakten mit Quellenangaben [W#] zusammen."
                }
            }
        ))

        registry.register(command: SlashCommand(
            id: "quiz", aliases: ["q", "abfragen", "test"], description: "Lass dich abfragen (Quizkarten im Chat)", paramHint: "[Anzahl] [leicht|mittel|schwer|sehr schwer] [Thema]",
            action: { [weak self] arg in
                let quiz = Self.parseQuizArguments(arg)
                self?.sendMessage(text: Self.quizPrompt(count: quiz.count, topic: quiz.topic, difficulty: quiz.difficulty),
                                  displayText: "/quiz" + (arg.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : " " + arg.trimmingCharacters(in: .whitespacesAndNewlines)))
            }
        ))

        registry.register(command: SlashCommand(
            id: "lernplan", aliases: ["plan", "studyplan"], description: "Lernplan aus diesem Chat erstellen", paramHint: "[Thema]",
            action: { [weak self] arg in self?.openPlanDialogForChat(topicName: arg) }
        ))

        registry.register(command: SlashCommand(
            id: "fall", aliases: ["case", "aufgabe", "uebung"], description: "Fall oder Übungsaufgabe zum Thema, Schritt für Schritt", paramHint: "[Thema]",
            action: { [weak self] arg in
                let topic = arg.trimmingCharacters(in: .whitespacesAndNewlines)
                self?.sendMessage(text: Self.casePrompt(topic: topic), displayText: "/fall" + (topic.isEmpty ? "" : " " + topic))
            }
        ))

        registry.register(command: SlashCommand(
            id: "simple", aliases: ["eli5", "einfacher"], description: "Letzte Erklärung einfacher wiederholen", paramHint: nil,
            action: { [weak self] _ in
                self?.sendMessage(text: "Erkläre das noch einmal deutlich einfacher – mit einer Analogie aus dem Alltag und ohne Fachjargon.", displayText: "/simple")
            }
        ))

        registry.register(command: SlashCommand(
            id: "summary", aliases: ["sum", "lernzettel", "zettel"], description: "Lernzettel zum Chat (exportierbar als PDF/Markdown)", paramHint: "[Fokus]",
            action: { [weak self] arg in
                let focus = arg.trimmingCharacters(in: .whitespacesAndNewlines)
                self?.sendMessage(text: Self.studySheetPrompt(focus: focus), displayText: "/summary" + (focus.isEmpty ? "" : " " + focus))
            }
        ))

        registry.register(command: SlashCommand(
            id: "grafik", aliases: ["graph", "plot", "chart"], description: "Grafik oder interaktive Darstellung zum Thema erstellen", paramHint: "[interaktiv] [Thema]",
            action: { [weak self] arg in self?.sendChartRequest(arg) }
        ))

        registry.register(command: SlashCommand(
            id: "diagram", aliases: ["diagramm", "mermaid"], description: "Ablauf als Diagramm darstellen", paramHint: "[Thema]",
            action: { [weak self] arg in
                let topic = arg.trimmingCharacters(in: .whitespacesAndNewlines)
                self?.sendMessage(text: "Stelle \(topic.isEmpty ? "das zuletzt besprochene Thema" : "„\(topic)“") als übersichtliches Mermaid-Diagramm dar (```mermaid-Codeblock, flowchart oder sequenceDiagram; Knotentexte immer in Anführungszeichen, z. B. A[\"Thrombin (IIa)\"], Zeilenumbruch mit <br>, keine festen Farben) und erkläre es kurz.", displayText: "/diagram" + (arg.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : " " + arg.trimmingCharacters(in: .whitespacesAndNewlines)))
            }
        ))

        registry.register(command: SlashCommand(
            id: "mode", aliases: ["modus"], description: "Lernmodus wechseln", paramHint: "<anfänger|detailliert|prüfung|tutor|sokratisch|kompakt|visuell>",
            action: { [weak self] arg in self?.handleModeCommand(arg) }
        ))

        registry.register(command: SlashCommand(
            id: "think", aliases: ["denken"], description: "Denkprozess des Modells an/aus", paramHint: "<an|aus|standard>",
            action: { [weak self] arg in self?.handleThinkCommand(arg) }
        ))

        registry.register(command: SlashCommand(
            id: "retry", aliases: ["r", "nochmal"], description: "Letzte Antwort neu erzeugen", paramHint: nil,
            action: { [weak self] _ in self?.regenerateLastAnswer() }
        ))

        registry.register(command: SlashCommand(
            id: "tools", aliases: ["t"], description: "Aktive Tools anzeigen", paramHint: nil,
            action: { [weak self] _ in
                let lines = ToolRegistry.shared.tools.map { "- \($0.isEnabled ? "✅" : "⬜️") **\(L(dynamic: $0.displayName))** (`\($0.name)`)" }
                self?.addSystemMessage(text: L("**Tools:**") + "\n" + lines.joined(separator: "\n") + "\n\n" + L("Ändern: `/settings tools`"))
            }
        ))

        registry.register(command: SlashCommand(
            id: "screenshot", aliases: ["shot", "ss"], description: "Bildschirmbereich aufnehmen", paramHint: nil,
            action: { _ in NotificationCenter.default.post(name: .screenshotRequested, object: nil) }
        ))

        registry.register(command: SlashCommand(
            id: "help", aliases: ["h", "?"], description: "Verfügbare Befehle anzeigen", paramHint: nil,
            action: { [weak self] _ in
                guard let self else { return }
                // Aus der Registry erzeugt – neue Befehle erscheinen automatisch in der Hilfe.
                let lines = self.slashCommandRegistry.commands.map { cmd -> String in
                    let usage = "/" + cmd.id + (cmd.paramHint.map { " " + $0 } ?? "")
                    let aliases = cmd.aliases.isEmpty ? "" : " (auch " + cmd.aliases.map { "/" + $0 }.joined(separator: ", ") + ")"
                    return "- `\(usage)` — \(cmd.description)\(aliases)"
                }
                self.addSystemMessage(text: L("**Verfügbare Slash-Befehle:**") + "\n" + lines.joined(separator: "\n"))
            }
        ))
    }

    // MARK: - Prompts für /quiz, /fall, /summary

    /// „/quiz 5 Citratzyklus“ → (5, "Citratzyklus"); „/quiz Niere“ → (nil, "Niere").
    /// „/quiz 10 schwer Niere“: Anzahl und Schwierigkeit in beliebiger Reihenfolge am Anfang,
    /// der Rest ist das Thema.
    nonisolated static func parseQuizArguments(_ raw: String) -> (count: Int?, difficulty: StudyDifficulty?, topic: String) {
        var words = raw.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        var count: Int?
        var difficulty: StudyDifficulty?
        while let first = words.first {
            if count == nil, let n = Int(first), (1...30).contains(n) {
                count = n
                words.removeFirst()
            } else if difficulty == nil, words.count >= 2, let level = StudyDifficulty.parse(first + " " + words[1]) {
                difficulty = level
                words.removeFirst(2)
            } else if difficulty == nil, let level = StudyDifficulty.parse(first) {
                difficulty = level
                words.removeFirst()
            } else {
                break
            }
        }
        return (count, difficulty, words.joined(separator: " "))
    }

    /// Ohne angegebene Schwierigkeit gilt die Standard-Stufe aus den Tool-Regeln im System-Prompt.
    nonisolated static func quizPrompt(count: Int?, topic: String, difficulty: StudyDifficulty? = nil) -> String {
        let focus = topic.isEmpty ? "zum Stoff dieses Chats" : "zu „\(topic)“"
        let amount = count.map { "Stelle insgesamt \($0) Fragen" } ?? "Stelle so lange Fragen, bis ich aufhöre"
        let ending = count.map { _ in " Nach der letzten Frage: kurze Auswertung (wie viele richtig, was ich wiederholen sollte)." } ?? ""
        let level = difficulty.map { " Schwierigkeit für dieses Quiz: \($0.label) – \($0.quizGuidance)" } ?? ""
        return """
        Frag mich \(focus) ab. \(amount), jede einzeln als `quiz_card` (nie als reinen Text): meist Multiple Choice \
        mit 4 Optionen und richtiger Lösung, gelegentlich eine Freitextfrage. Verschiedene Aspekte, keine \
        Wiederholungen.\(level) Warte jeweils auf meine Antwort, gib kurzes Feedback mit Begründung und stelle \
        dann die nächste Frage wieder als `quiz_card`.\(ending)
        """
    }

    /// /fall passt sich dem Fach des Chats an: klinischer Fall, Informatik- oder Matheaufgabe.
    nonisolated static func casePrompt(topic: String) -> String {
        let focus = topic.isEmpty ? "dem Thema dieses Chats" : "„\(topic)“"
        return """
        Erstelle zu \(focus) eine größere, zusammenhängende Übung, die zum Fach des Chats passt, und führe mich \
        Schritt für Schritt hindurch:
        - Medizin/Biowissenschaften: ein klinischer Fall (Patientenvorstellung → Anamnese → Untersuchung → Labor/Bildgebung → \
        Differenzialdiagnose → Diagnose → Therapie). Decke immer nur den nächsten Schritt auf.
        - Informatik: eine Aufgabe in Etappen (z. B. Problem verstehen → Datenstruktur/Ansatz wählen → Algorithmus oder Code \
        schreiben → Fehler finden/Komplexität bestimmen). Code zum Ausprobieren darf über `run_file` laufen.
        - Mathematik/Physik/Chemie: eine mehrteilige Aufgabe mit Teilaufgaben a), b), c) …, aufeinander aufbauend.
        - Andere Fächer: ein realistisches Anwendungsszenario mit mehreren Entscheidungsschritten.
        Stelle mir bei jedem Schritt eine konkrete Frage oder Entscheidung – bei Auswahlmöglichkeiten als `quiz_card`, \
        sonst als Freitext – und warte auf meine Antwort. Gib dann kurzes Feedback (was stimmt, was fehlt) und gehe weiter. \
        Verrate die Lösung eines Schritts erst nach meiner Antwort. Am Ende: kurze Auswertung mit den wichtigsten Lernpunkten.
        """
    }

    nonisolated static func studySheetPrompt(focus: String) -> String {
        """
        Erstelle einen Lernzettel zu diesem Chat\(focus.isEmpty ? "" : " mit Fokus auf „\(focus)“"), gut gegliedert in Markdown:
        # Titel des Themas
        ## Kernaussagen – 5 bis 10 Stichpunkte, präzise
        ## Begriffe – Tabelle (Begriff | Bedeutung)
        ## Zusammenhänge – ein Mermaid-Diagramm (flowchart, Knotentexte in Anführungszeichen, keine festen Farben)
        ## Merksätze / typische Fallstricke
        ## Prüfungsfragen – 5 Fragen, jeweils mit kurzer Antwort darunter
        Nur Inhalte aus diesem Chat (Screenshots/Folien eingeschlossen), nichts erfinden. Keine Einleitung, keine Schlussfloskel.
        """
    }

    /// Schickt einen Slash-Befehl mit Pflichtargument als Prompt; ohne Argument ein Hinweis.
    /// `/grafik`: Agentisch baut das Modell sie mit seinen Werkzeugen, geführt übernimmt der feste Ablauf,
    /// als „Nur Text“ bleibt ein Diagramm aus Text.
    func sendChartRequest(_ arg: String) {
        let request = Self.chartRequest(arg, hasHistory: activeSession?.messages.contains { $0.role == "assistant" && !$0.content.isEmpty } ?? false)
        guard let request else { return addSystemMessage(text: L("Bitte ein Thema angeben: `\("/grafik <Thema>")`")) }
        let shown = "/grafik" + (arg.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : " " + arg.trimmingCharacters(in: .whitespacesAndNewlines))
        guard ToolRegistry.shared.fileToolsEnabled, answerMode != .textOnly else {
            return sendMessage(text: "Stelle \(request.topic) als Mermaid-Diagramm oder, falls das besser passt, als Tabelle dar und erkläre es kurz.", displayText: shown)
        }
        if answerMode == .guided { guidedIntent = request.interactive ? .interactive : .chart }
        sendMessage(text: request.interactive
                    ? "Erstelle eine interaktive HTML-Darstellung mit Reglern zu \(request.topic), zeige sie und erkläre kurz, worauf man achten soll."
                    : "Erstelle mit Python eine übersichtliche, beschriftete Grafik zu \(request.topic), zeige sie und erkläre kurz, was man darauf sieht.", displayText: shown)
    }

    nonisolated static func chartRequest(_ arg: String, hasHistory: Bool) -> (topic: String, interactive: Bool)? {
        var words = arg.split(whereSeparator: \.isWhitespace).map(String.init)
        let interactive = words.first.map { ["interaktiv", "interaktive", "interactive"].contains($0.lowercased()) } ?? false
        if interactive { words.removeFirst() }
        if words.isEmpty { return hasHistory ? ("dem, was du gerade erklärt hast", interactive) : nil }
        return ("„\(words.joined(separator: " "))“", interactive)
    }

    private func sendSlashPrompt(_ arg: String, usage: String, _ prompt: (String) -> String) {
        let topic = arg.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !topic.isEmpty else {
            addSystemMessage(text: L("Bitte ein Thema angeben: `\(usage)`"))
            return
        }
        let name = usage.split(separator: " ").first.map(String.init) ?? usage
        sendMessage(text: prompt(topic), displayText: "\(name) \(topic)")
    }

    // MARK: - /mode, /think, /retry

    static func learningStyle(matching raw: String) -> LearningStyle? {
        let q = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return nil }
        let aliases: [String: LearningStyle] = [
            "anfänger": .beginner, "anfaenger": .beginner, "einfach": .beginner, "beginner": .beginner,
            "detailliert": .detailed, "detailed": .detailed, "detail": .detailed, "tief": .detailed,
            "prüfung": .exam, "pruefung": .exam, "exam": .exam, "prüfungsrelevant": .exam,
            "tutor": .tutor, "sokratisch": .socratic, "socratic": .socratic,
            "kompakt": .compact, "compact": .compact, "kurz": .compact, "visuell": .visual, "visual": .visual,
        ]
        if let style = aliases[q] { return style }
        return LearningStyle.allCases.first { $0.rawValue.lowercased().hasPrefix(q) }
    }

    func handleModeCommand(_ arg: String) {
        guard let style = Self.learningStyle(matching: arg) else {
            let list = LearningStyle.allCases.map { "- \(L(dynamic: $0.rawValue))" }.joined(separator: "\n")
            addSystemMessage(text: L("Aktueller Modus: **\(L(dynamic: learningStyle.rawValue))**\n\nVerfügbar:\n\(list)\n\nz. B. `/mode tutor`"))
            return
        }
        learningStyle = style
        saveSettings()
        addSystemMessage(text: L("Lernmodus: **\(L(dynamic: style.rawValue))**"))
    }

    func handleThinkCommand(_ arg: String) {
        guard let idx = profiles.firstIndex(where: { $0.id == activeProfileID }) else { return }
        let q = arg.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let mode: ThinkingMode?
        switch q {
        case "an", "on", "ja": mode = .on
        case "aus", "off", "nein": mode = .off
        case "standard", "default", "auto": mode = .serverDefault
        default: mode = nil
        }
        // Denken gehört zum Modell (Reiter „Modelle“), nicht zum Profil.
        let model = profiles[idx].model
        let key = ModelSettings.key(for: model)
        guard let mode else {
            let current = modelSettings[key]?.thinking ?? .serverDefault
            addSystemMessage(text: L("Thinking für „\(model)“: **\(current.label)**. Ändern mit `/think an`, `/think aus` oder `/think standard`."))
            return
        }
        var entry = modelSettings[key] ?? ModelSettings()
        entry.thinking = mode == .serverDefault ? nil : mode
        modelSettings[key] = entry.isEmpty ? nil : entry
        saveSettings()
        addSystemMessage(text: L("Thinking für „\(model)“: **\(mode.label)**"))
    }

    /// Verwirft die letzte Antwort und erzeugt sie zur selben Frage neu.
    func regenerateLastAnswer() {
        guard !isStreaming,
              let idx = sessions.firstIndex(where: { $0.id == activeSessionId }),
              let lastUser = sessions[idx].messages.lastIndex(where: { $0.role == "user" }) else {
            addSystemMessage(text: L("Es gibt keine Antwort, die neu erzeugt werden könnte."))
            return
        }
        let lastUserMessage = sessions[idx].messages[lastUser]
        sessions[idx].messages.removeSubrange(lastUser...)
        sendMessage(text: lastUserMessage.content, imageBase64: Self.imagePayloadBase64(for: lastUserMessage),
                    displayText: lastUserMessage.displayText)
    }

    // MARK: - /compact

    /// Einstieg für die Auto-Kompakt-Aktion der Chat-Leiste; compact(focus:) selbst ist file-private.
    func compactChat() {
        compact(focus: "")
    }

    /// Fasst den aktuellen Chatverlauf zusammen und startet damit einen neuen, kompakten Chat.
    /// Nutzt `sendInvisiblePrompt()` (wie Quiz/Flashcards), damit die Anfrage selbst nicht als
    /// Nachricht im neuen Chat erscheint.
    ///
    /// `focus`: optionaler Text nach `/compact` (z. B. `/compact konzentriere dich auf die Formeln`)
    /// lenkt die Zusammenfassung auf das Genannte.
    private func compact(focus: String) {
        guard let session = activeSession, !session.messages.isEmpty else { return }

        let dialog = session.messages.filter { $0.role == "user" || $0.role == "assistant" }
        let history = Self.compactionTranscript(of: dialog)

        let trimmedFocus = focus.trimmingCharacters(in: .whitespacesAndNewlines)
        let focusInstruction = trimmedFocus.isEmpty ? "" : " Lege dabei besonderen Fokus auf: \(trimmedFocus)."
        let targetTokens = min(max(compactSummaryTokens, 1_000), 16_000)
        let targetWords = targetTokens * 2 / 3

        let summaryRequest = """
Fasse das folgende Lerngespräch so zusammen, dass es ohne den Originalverlauf vollständig weitergeführt werden kann. \
Behalte alle behandelten Themen, Definitionen, Fakten, Zahlen, Formeln, Erklärungen, Beispiele und Zusammenhänge sowie \
die offenen Fragen und den Wissensstand des Nutzers. Gliedere nach Themen mit Zwischenüberschriften und Stichpunkten. \
Umfang: bis zu etwa \(targetWords) Wörter (≈ \(targetTokens) Tokens) – nutze den Platz für Details statt zu kürzen.\(focusInstruction) \
Antworte NUR mit der Zusammenfassung, ohne Einleitung:

\(history)
"""
        let keepCount = min(max(compactKeepLastMessages, 0), 6)
        let kept = Array(dialog.suffix(keepCount))

        Task {
            // Hauptmodell statt Hintergrundmodell: Die Zusammenfassung ersetzt den gesamten Verlauf, Qualität
            // geht hier vor Tempo. sendInvisiblePrompt liefert bei Fehlern nil – dann bleibt der alte Chat
            // unverändert.
            // Kein max_tokens: Die Zielgröße steht nur als Anweisung im Prompt. Eine harte Grenze würde die
            // Zusammenfassung mitten im Satz abschneiden (bei Thinking-Modellen zählen die Denk-Tokens mit).
            guard let summary = await sendInvisiblePrompt(summaryRequest, context: []) else {
                await MainActor.run {
                    addSystemMessage(text: L("Zusammenfassung fehlgeschlagen – \(lastInvisiblePromptError ?? L("Endpunkt nicht erreichbar")). Der Chat bleibt unverändert."))
                }
                return
            }
            await MainActor.run {
                createNewChat()
                guard let idx = sessions.firstIndex(where: { $0.id == activeSessionId }) else { return }
                sessions[idx].title = String("Zusammenfassung: \(session.title)".prefix(40))
                // Als Assistant-Nachricht, nicht als system: system-Nachrichten sind reine UI-Hinweise und werden
                // aus dem API-Payload gefiltert.
                sessions[idx].messages.append(ChatMessage(
                    id: UUID(), role: "assistant",
                    content: "Zusammenfassung aus „\(session.title)“:\n\n\(summary)"))
                // Die letzten Nachrichten wörtlich übernehmen (inkl. Screenshot), damit das
                // Modell weiß, woran gerade gearbeitet wurde.
                for msg in kept {
                    sessions[idx].messages.append(ChatMessage(
                        id: UUID(), role: msg.role, content: msg.content,
                        imageBase64: msg.imageBase64, imageID: msg.imageID))
                }
                shouldSuggestCompaction = false // neuer, kompakter Chat
            }
        }
    }

    /// Verlauf als Text für die Zusammenfassung. Nachrichten bleiben vollständig; nur wenn der
    /// gesamte Verlauf sehr groß ist, fallen die ÄLTESTEN zuerst weg. Screenshots gehen als
    /// ihre (eingefrorene) Bildbeschreibung ein.
    static func compactionTranscript(of messages: [ChatMessage], characterBudget: Int = 240_000) -> String {
        var parts: [String] = []
        var used = 0
        for msg in messages.reversed() {
            var text = msg.content
            if msg.imageID != nil || msg.imageBase64 != nil {
                let image = msg.frozenImageContext ?? msg.imageDescription ?? "(ohne Beschreibung)"
                text = "[Screenshot: \(image)]\n" + text
            }
            let line = "[\(msg.role == "user" ? "User" : "Assistent")]: \(text)"
            if used + line.count > characterBudget, !parts.isEmpty { break }
            parts.append(String(line.prefix(characterBudget)))
            used += line.count
        }
        return parts.reversed().joined(separator: "\n\n")
    }

    // MARK: - /model

    private func handleModelCommand(_ arg: String) {
        let trimmed = arg.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let idx = profiles.firstIndex(where: { $0.id == activeProfileID }) else {
            addSystemMessage(text: L("Kein aktives Profil vorhanden."))
            return
        }
        if trimmed.isEmpty {
            addSystemMessage(text: L("Aktuelles Modell (\(profiles[idx].name)): **\(profiles[idx].model)**"))
            return
        }
        // Modell-IDs enthalten keine Leerzeichen – ein Name mit Whitespace ist ein Tippfehler und wird
        // gleich hier gemeldet statt später als HTTP 400/404.
        guard trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            addSystemMessage(text: L("Ungültiger Modellname „\(trimmed)“ – Modell-IDs enthalten keine Leerzeichen."))
            return
        }
        let oldModel = profiles[idx].model
        profiles[idx].model = trimmed
        // Kontextfenster-Override des vorherigen Modells verwerfen; danach wird das Fenster des neuen
        // Modells automatisch abgefragt.
        profiles[idx].contextSizeOverride = nil
        saveSettings()
        refreshContextWindowForActiveProfile()
        addSystemMessage(text: L("Modell für „\(profiles[idx].name)“ geändert: \(oldModel) → **\(trimmed)**"))
    }

    // MARK: - /endpoint

    private func handleEndpointCommand(_ arg: String) {
        let trimmed = arg.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            let lines = profiles.map { p -> String in
                var tags: [String] = []
                if p.id == activeProfileID { tags.append("aktiv") }
                if p.id == fallbackProfileID { tags.append("fallback") }
                let suffix = tags.isEmpty ? "" : " (\(tags.joined(separator: ", ")))"
                return "- **\(p.name)**\(suffix): \(p.model)"
            }
            addSystemMessage(text: L("Verfügbare Profile:") + "\n" + lines.joined(separator: "\n"))
            return
        }
        // Exakter Treffer (ohne Groß/Klein) vor Präfix-Treffern; bei mehrdeutigem Präfix eine Liste statt
        // stummem erstem Treffer.
        let query = trimmed.lowercased()
        let exact = profiles.first(where: { $0.name.lowercased() == query })
        let prefixMatches = profiles.filter { $0.name.lowercased().hasPrefix(query) }
        guard let match = exact ?? (prefixMatches.count == 1 ? prefixMatches.first : nil) else {
            let names = profiles.map { $0.name }.joined(separator: ", ")
            let ambiguous = prefixMatches.count > 1
                ? " Der Begriff ist mehrdeutig (mögliche Treffer: \(prefixMatches.map { $0.name }.joined(separator: ", ")))."
                : ""
            addSystemMessage(text: L("Kein eindeutiges Profil namens „\(trimmed)“ gefunden. Verfügbar: \(names).\(ambiguous)"))
            return
        }
        activeProfileID = match.id
        saveSettings()
        refreshContextWindowForActiveProfile()
        addSystemMessage(text: L("Aktives Profil gewechselt zu **\(match.name)** (\(match.model))"))
    }

    // MARK: - /export

    /// Exportiert den aktiven Chat als Markdown-Datei nach ~/Downloads.
    /// Ganzer Chat als gesetztes PDF (Formeln, Tabellen, Diagramme).
    func exportActiveChatAsPDF() {
        guard let session = activeSession, !session.messages.isEmpty else { return }
        StudySheetExporter.shared.exportPDF(chatMarkdown(for: session), suggestedName: session.displayTitle)
    }

    func exportActiveChat() {
        guard let session = activeSession, !session.messages.isEmpty else {
            addSystemMessage(text: L("Nichts zu exportieren – der Chat ist leer."))
            return
        }

        // Markdown-Aufbau zentral in chatMarkdown(for:), gemeinsam mit dem Teilen-Button.
        let markdown = chatMarkdown(for: session)
        let safeTitle = session.title
            .components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|"))
            .joined(separator: "-")
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HHmmss"
        let filename = "Verso-\(safeTitle)-\(formatter.string(from: Date())).md"

        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let fileURL = downloads.appendingPathComponent(filename)

        do {
            try markdown.write(to: fileURL, atomically: true, encoding: .utf8)
            addSystemMessage(text: L("Chat exportiert nach: `\(fileURL.path)`"))
        } catch {
            addSystemMessage(text: L("Export fehlgeschlagen: \(UserFacingError.message(error))"))
        }
    }
}

// MARK: - Helfer

enum SlashCommandHelpers {
    /// Ordnet ein `/settings`-Argument (case-insensitive, deutsch oder englisch) einer Tab-ID zu,
    /// wie sie SettingsView intern verwendet ("ServerAndAI", "Learning", ...).
    static func settingsTabID(for arg: String) -> String {
        let key = arg.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let map: [String: String] = [
            "endpoint": "ServerAndAI", "endpoints": "ServerAndAI", "endpunkte": "ServerAndAI", "server": "ServerAndAI",
            "model": "ServerAndAI", "modell": "ServerAndAI", "energie": "Energy", "energy": "Energy", "leistung": "Energy",
            "learning": "Learning", "lernmodus": "Learning",
            "search": "Search", "websuche": "Search", "suche": "Search",
            "hotkeys": "Hotkeys", "tasten": "Hotkeys",
            "tools": "ToolsAndMCP", "werkzeuge": "ToolsAndMCP",
            "features": "ToolsAndMCP", "funktionen": "ToolsAndMCP",
            "mcp": "ToolsAndMCP",
            "advanced": "AdvancedAndData", "erweitert": "AdvancedAndData", "daten": "AdvancedAndData", "data": "AdvancedAndData",
            "appearance": "Appearance", "erscheinungsbild": "Appearance", "theme": "Appearance",
            "experimental": "Experimental"
        ]
        return map[key] ?? "ServerAndAI"
    }
}
