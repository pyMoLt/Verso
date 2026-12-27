import Foundation
import SwiftUI
import AppKit
import Combine
import os

// Unsichtbare Prompts und Hintergrund-Jobs (Titel, Bildbeschreibung, Verifizieren).
extension ChatViewModel {
    // MARK: - Invisible Prompts für Hintergrund-Generierung (Quiz/Flashcards/Verify)
    
    /// Sendet einen Prompt ohne ihn in der Session zu speichern und gibt die gesammelte Antwort zurück.
    /// Bettet Bilder aus `context` (z.B. Screenshots im Chatverlauf) als Vision-Content ein, statt sie
    /// stillschweigend zu verwerfen – sonst "sieht" z.B. das Quiz/die Karteikarten nichts von den
    /// Screenshots, obwohl der Chat-Kontext primär aus Bildern bestehen kann (Kernfunktion der App).
    /// - Parameter useBackgroundJobModel: true für reine Hintergrund-Jobs (Titel, Zusammenfassung) –
    ///   nutzt dann Server und Modell der Hintergrundaufgaben statt des vollen Chat-Modells und
    ///   wendet bei aktivem `disableThinkingForBackgroundJobs` die Best-effort-"No Thinking"-
    ///   Modifikatoren an. Bewusst NICHT für Quiz/Karteikarten-Generierung genutzt, da dort die
    ///   inhaltliche Qualität (korrekte Fragen/Antworten) wichtiger ist als Geschwindigkeit.
    /// Richtet die Python-Umgebung ein (bzw. neu) und meldet den Fortschritt an die UI.
    func setupPythonEnvironment(force: Bool = false) {
        Task.detached(priority: .utility) { [weak self] in
            let viewModel = self
            let report: @Sendable (PythonEnvironmentStatus) -> Void = { status in
                Task { @MainActor in viewModel?.pythonEnvironmentStatus = status }
            }
            if force {
                await PythonEnvironmentInstaller.shared.ensureInstalled(force: true, onStatus: report)
            } else {
                await CodingEnvironment.shared.setupEnvironmentIfNeeded(onStatus: report)
            }
        }
    }

    func sendInvisiblePrompt(_ prompt: String, context: [ChatMessage],
                             imageBase64: String? = nil,
                             useBackgroundJobModel: Bool = false,
                             maxTokens: Int? = nil,
                             jsonSchema: (name: String, schema: [String: Any])? = nil) async -> String? {
        lastInvisiblePromptError = nil
        guard let main = activeProfile else {
            AppLog.chat.error("sendInvisiblePrompt: kein Endpunkt konfiguriert")
            lastInvisiblePromptError = L("kein Endpunkt eingerichtet")
            return nil
        }
        // Modell auf diesem Mac: nur Text. Bilder und alles, was dort nicht klappt, übernimmt das Hauptmodell.
        if useBackgroundJobModel, backgroundModelSource == .onDevice {
            if let text = await localAnswer(prompt, context: context, imageBase64: imageBase64, maxTokens: maxTokens, jsonSchema: jsonSchema?.name) { return text }
            if Task.isCancelled { return nil }
        } else if useBackgroundJobModel {
            // Eigener Server oder eigenes Modell für den Hintergrund: Klappt es dort nicht, übernimmt das Hauptmodell.
            let helper = backgroundProfile(for: main)
            if helper.id != main.id || ChatRequestBuilder(profile: helper).model(for: .background(useBackgroundModel: true, disableThinking: false)) != main.model {
                if await isReachable(helper, comparedTo: main),
                   let text = await invisiblePrompt(prompt, context: context, imageBase64: imageBase64, profile: helper, helperModel: true,
                                                    withoutThinking: disableThinkingForBackgroundJobs, maxTokens: maxTokens, jsonSchema: jsonSchema) {
                    return text
                }
                if Task.isCancelled { return nil }
                AppLog.chat.info("Hintergrundmodell ohne Antwort, Hauptmodell übernimmt")
                lastInvisiblePromptError = nil
            }
        }
        return await invisiblePrompt(prompt, context: context, imageBase64: imageBase64, profile: main, helperModel: false,
                                     withoutThinking: useBackgroundJobModel && disableThinkingForBackgroundJobs,
                                     maxTokens: maxTokens, jsonSchema: jsonSchema)
    }

    /// Profil der Hintergrundaufgaben: der gewählte Server, sonst der des Hauptmodells.
    func backgroundProfile(for main: EndpointProfile) -> EndpointProfile {
        guard backgroundModelSource == .otherEndpoint else { return main }
        return profiles.first { $0.id == backgroundProfileID } ?? main
    }

    /// Antwort des Hintergrundmodells auf diesem Mac; `nil`, wenn es fehlt, Bilder im Spiel sind oder es scheitert.
    private func localAnswer(_ prompt: String, context: [ChatMessage], imageBase64: String?, maxTokens: Int?, jsonSchema: String?) async -> String? {
        guard let model = localBackgroundModelID, model.isInstalled, imageBase64 == nil,
              !context.contains(where: { Self.imagePayloadBase64(for: $0) != nil }) else { return nil }
        var messages = context.map { LocalLLMMessage(role: $0.role, content: $0.content) } + [LocalLLMMessage(role: "user", content: prompt)]
        if messages.first?.role != "system" { messages.insert(LocalLLMMessage(role: "system", content: Self.backgroundSystemPrompt), at: 0) }
        do {
            return try await LocalBackgroundLLMEngine.shared.complete(model, messages: messages, maxTokens: maxTokens ?? Self.localTokenLimit(jsonSchema), wantsJSON: jsonSchema != nil)
        } catch {
            if !(error is CancellationError) { AppLog.chat.info("Hintergrundmodell auf diesem Mac ohne Antwort, Hauptmodell übernimmt: \(error.localizedDescription)") }
            return nil
        }
    }

    /// Ein Titel ist kurz, ein Glossar braucht mehr Platz.
    nonisolated static func localTokenLimit(_ schema: String?) -> Int { schema == "chat_title" ? 128 : 512 }

    /// Ein anderer Server wird vorher kurz gefragt: Ist er aus, soll niemand auf einen langen Timeout warten.
    private func isReachable(_ helper: EndpointProfile, comparedTo main: EndpointProfile) async -> Bool {
        guard helper.id != main.id else { return true }
        return (try? await EndpointManager.fetchProviderModels(for: helper)) != nil
    }

    private func invisiblePrompt(_ prompt: String, context: [ChatMessage], imageBase64: String?, profile: EndpointProfile,
                                 helperModel: Bool, withoutThinking: Bool, maxTokens: Int?,
                                 jsonSchema: (name: String, schema: [String: Any])?) async -> String? {
        let applyNoThink = withoutThinking && !profile.serverDefaultsOnly
        let effectivePrompt = applyNoThink ? prompt + "\n/no_think" : prompt

        var messages: [[String: Any]] = context.map { msg in
            if let b64 = Self.imagePayloadBase64(for: msg) {
                return EndpointManager.userImageMessage(text: msg.content, base64: b64, provider: profile.provider)
            }
            return ["role": msg.role, "content": msg.content]
        }
        if let b64 = imageBase64 {
            messages.append(EndpointManager.userImageMessage(text: effectivePrompt, base64: b64, provider: profile.provider))
        } else {
            messages.append(["role": "user", "content": effectivePrompt])
        }
        // Immer mit System-Nachricht: Manche Chat-Vorlagen verlangen eine (z. B. Sage-A1.5 mit
        // serverseitig eingeschaltetem Verification-Modus – sonst HTTP 400).
        if !messages.contains(where: { ($0["role"] as? String) == "system" }) {
            messages.insert(["role": "system", "content": Self.backgroundSystemPrompt], at: 0)
        }

        let builder = ChatRequestBuilder(profile: profile)
        let purpose = ChatRequestBuilder.Purpose.background(useBackgroundModel: helperModel,
                                                            disableThinking: applyNoThink)
        let request: URLRequest
        do {
            request = try builder.urlRequest(
                // Die Obergrenze gilt der Ausgabe, nicht dem Gedankengang. Denkt das Modell (oft die Vorgabe des
                // Servers), bleibt so genug Platz für die eigentliche Antwort.
                payload: builder.payload(messages: messages, purpose: purpose, stream: false, maxTokens: applyNoThink ? maxTokens : nil,
                                         jsonSchema: jsonSchema),
                stream: false)
        } catch {
            AppLog.chat.error("sendInvisiblePrompt: Request-Aufbau fehlgeschlagen")
            return nil
        }

        // LM Studio: Ein EIGENES Hintergrundmodell sicherstellen und danach wieder freigeben.
        // Ist kein Hintergrundmodell gesetzt, läuft der Job auf dem bereits geladenen
        // Hauptmodell – kein zweites Laden, kein versehentliches Entladen danach.
        let manager = LMStudioModelManager.shared
        var lmsInstanceId: String?
        let hasSeparateBackgroundModel = helperModel && (builder.model(for: purpose) != profile.model || profile.id != activeProfileID)
        if hasSeparateBackgroundModel && manager.isLMStudioLocal(profile: profile) {
            let lmsModelId = manager.effectiveLMStudioModelId(profile: profile, useBackground: true)
            lmsInstanceId = await manager.acquire(modelId: lmsModelId, baseURL: profile.baseURL, apiKey: profile.apiKey)
        }
        defer {
            if let instanceId = lmsInstanceId {
                Task {
                    let lmsModelId = manager.effectiveLMStudioModelId(profile: profile, useBackground: true)
                    await manager.release(instanceId: instanceId, modelId: lmsModelId, baseURL: profile.baseURL, apiKey: profile.apiKey)
                }
            }
        }

        do {
            return try await LLMClient.complete(request)
        } catch {
            // Fehler werden nie zur „Antwort“ (z. B. als Chat-Titel).
            AppLog.chat.error("sendInvisiblePrompt: \(error.localizedDescription) (\(profile.name))")
            lastInvisiblePromptError = SourceHealth.isConnectionFailure(error)
                ? L("\(profile.name) nicht erreichbar")
                : L("\(profile.name): \(UserFacingError.reason(error))")
            return nil
        }
    }

    /// Ein Schritt im geführten Ablauf. Der Text bleibt unsichtbar, der Gedankengang erscheint in `showIn`,
    /// damit während langer Schritte zu sehen ist, was passiert. Denken richtet sich nach Modus und Modell.
    /// `onText`: sobald das Modell zu schreiben beginnt.
    func guidedStep(_ messages: [[String: Any]], profile: EndpointProfile, maxTokens: Int,
                    jsonSchema: (name: String, schema: [String: Any])? = nil,
                    showIn target: (session: UUID, message: UUID)? = nil, onText: () -> Void = {}, forceFormat: Bool = false) async -> String? {
        let settings = ModelSettingsRegistry.shared.settings(for: profile.model)
        let thinking = settings.thinking ?? defaultThinking(for: profile)
        // Ein erzwungenes Format schaltet bei manchen Servern (oMLX) das Denken ab, und die Antworten werden
        // deutlich schlechter. Mit Denken deshalb erst frei; nur Unlesbares holt der zweite Versuch in Form.
        if let jsonSchema, thinking != .off, !forceFormat {
            let free = await guidedStep(messages, profile: profile, maxTokens: maxTokens, showIn: target, onText: onText)
            if Task.isCancelled || free.flatMap(Self.jsonObject) != nil || (free == nil && lastInvisiblePromptError != nil) { return free }
            return await guidedStep(messages, profile: profile, maxTokens: maxTokens, jsonSchema: jsonSchema, showIn: target, onText: onText, forceFormat: true)
        }
        let builder = ChatRequestBuilder(profile: profile)
        // Die Obergrenze gilt der Ausgabe; mit Denken würde sie den Gedankengang mitzählen und abschneiden.
        let limit = thinking == .off ? maxTokens : nil
        let fitting = Self.trimmedToContextBudget(messages, contextWindow: settings.contextWindow ?? profile.contextSizeOverride, maxTokens: maxTokens)
        let streams = settings.streaming ?? true
        lastInvisiblePromptError = nil
        do {
            let request = try builder.urlRequest(payload: builder.payload(messages: fitting, purpose: .step, stream: streams, maxTokens: limit,
                                                                          jsonSchema: jsonSchema, defaultThinking: defaultThinking(for: profile)), stream: streams)
            var text = "", thoughts = "", lastShown = Date.distantPast
            func show(force: Bool = false) {
                guard let target, !thoughts.isEmpty, force || Date().timeIntervalSince(lastShown) > 0.2,
                      let s = sessions.firstIndex(where: { $0.id == target.session }),
                      let m = sessions[s].messages.firstIndex(where: { $0.id == target.message }) else { return }
                sessions[s].messages[m].thinking = (sessions[s].messages[m].thinking ?? "") + thoughts
                thoughts = ""
                lastShown = Date()
            }
            for try await event in LLMClient.stream(request, format: ProviderAdapters.adapter(for: profile.provider).wireFormat, buffered: !streams) {
                switch event {
                case .thinking(let chunk):
                    thoughts += chunk
                    show()
                case .content(let chunk):
                    if text.isEmpty, !chunk.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { show(force: true); onText() }
                    if !text.isEmpty || !chunk.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { text += chunk }
                default: break
                }
            }
            show(force: true)
            return Task.isCancelled || text.isEmpty ? nil : text
        } catch {
            AppLog.chat.error("guidedStep: \(error.localizedDescription) (\(profile.name))")
            lastInvisiblePromptError = L("\(profile.name): \(UserFacingError.reason(error))")
            return nil
        }
    }

    /// Schritt mit einem einzelnen Auftrag.
    func guidedStep(_ prompt: String, profile: EndpointProfile, maxTokens: Int, jsonSchema: (name: String, schema: [String: Any])? = nil,
                    showIn target: (session: UUID, message: UUID)? = nil, onText: () -> Void = {}) async -> String? {
        await guidedStep([["role": "system", "content": Self.backgroundSystemPrompt], ["role": "user", "content": prompt]],
                         profile: profile, maxTokens: maxTokens, jsonSchema: jsonSchema, showIn: target, onText: onText)
    }

    /// System-Nachricht für Hintergrund-Aufträge ohne eigene.
    static let backgroundSystemPrompt = "Du bist Verso, ein Lernassistent für das Studium. Halte dich genau an die Anweisung und das verlangte Antwortformat."

    /// Zwingt das Modell, seine letzte Antwort aktiv per Websuche zu überprüfen.
    /// Aufrufbar über den "Verifizieren"-Button an einer Nachricht oder den `/verify`-Befehl.
    func verifyLastResponse() {
        guard let session = activeSession,
              session.messages.last(where: { $0.role == "assistant" && !$0.content.isEmpty }) != nil
        else {
            addSystemMessage(text: L("Nichts zu verifizieren – es gibt noch keine Antwort in diesem Chat."))
            return
        }

        let notice = searchEnabled ? "" :
            "\n\n(Hinweis: Die Websuche ist aktuell deaktiviert – aktiviere sie in den Einstellungen für eine echte Verifikation.)"
        sendMessage(text: """
            Verifiziere deine letzte Antwort aktiv per Websuche. Gehe so vor:
            1. Identifiziere die zentralen, überprüfbaren Fakten-Aussagen in deiner letzten Antwort.
            2. Suche gezielt nach jeder Aussage, um sie zu bestätigen oder zu widerlegen.
            3. Gib für jede Aussage an: ✅ Bestätigt / ⚠️ Teilweise / ❌ Widerlegt / ❓ Nicht auffindbar – jeweils mit Quelle.
            4. Fasse am Ende zusammen, ob deine vorherige Antwort insgesamt verlässlich war.\(notice)
            """)
    }

    // MARK: - Hintergrund-Jobs
    // Laufen erst nach einer vollständig abgeschlossenen Antwort-Runde (kein Streaming mehr aktiv),
    // damit sie nicht um Netzwerk- und Modell-Kapazität mit der Konversation konkurrieren.
    // Status wird über `backgroundJobStatus` in der MetricsBar sichtbar gemacht.

    /// Beendet die aktuelle Antwort-Runde mit einer sichtbaren Fehlermeldung an der Ziel-Bubble, ohne
    /// die nächste wartende Nachricht nachzureichen: Nach einem fehlgeschlagenen Start (ungültige URL,
    /// Payload-Fehler, gelöschte Session) ginge sie an denselben nicht erreichbaren Endpunkt.
    func failCurrentExchange(sessionId: UUID, targetMsgId: UUID, message: String) {
        if let sIdx = sessions.firstIndex(where: { $0.id == sessionId }),
           let mIdx = sessions[sIdx].messages.firstIndex(where: { $0.id == targetMsgId }) {
            sessions[sIdx].messages[mIdx].errorMessage = message
        }
        suppressQueueAutoAdvance = true
        isStreaming = false
        suppressQueueAutoAdvance = false
    }

    /// Beendet eine Antwort-Runde und stößt ggf. Hintergrund-Jobs an. Einziger Ort, an dem
    /// `isStreaming` nach erfolgreichem Abschluss (nicht Fehler/Abbruch) zurückgesetzt wird.
    func finishExchange(sessionId: UUID) {
        isStreaming = false
        watchToolTrouble(sessionId: sessionId)
        runBackgroundJobsIfNeeded(sessionId: sessionId)
        refreshCompactionHint() // Auto-Kompakt-Angebot prüfen
        if currentIntent == .pdf {
            currentIntent = .none
            if answerMode == .guided { attachPDF(sessionId: sessionId) }
        }
    }

    func runBackgroundJobsIfNeeded(sessionId: UUID) {
        guard let sessionIdx = sessions.firstIndex(where: { $0.id == sessionId }) else { return }
        let session = sessions[sessionIdx]

        // Ein temporärer Chat braucht weder Titel noch Thema.
        if autoLabelingEnabled, !session.isTemporary {
            // `sendMessage()` setzt sofort einen groben Titel aus den ersten 40 Zeichen der Nachricht.
            // Ausgelöst wird deshalb, solange der Titel noch dieser Präfix (oder „Neuer Chat“) ist. Das deckt
            // auch Runden mit mehreren Textnachrichten ab (Tool-Runde mit Zwischentext).
            let stillDefaultTitle: Bool
            if session.title == "Neuer Chat" || session.title == "New Chat" {
                stillDefaultTitle = true
            } else if let firstUser = session.messages.first(where: { $0.role == "user" }) {
                // Slash-Befehle setzen den Titel aus der kurzen Anzeige (displayText), nicht aus dem Prompt.
                stillDefaultTitle = session.title == String((firstUser.displayText ?? firstUser.content).prefix(40))
            } else {
                stillDefaultTitle = false
            }
            let userTurns = session.messages.filter { $0.role == "user" }.count
            // Nach N Fragen einmal nachschärfen: Der Fokus eines Chats wandert oft.
            let needsRefinement = !stillDefaultTitle && session.titleRefined != true && userTurns >= max(2, titleRefinementTurns)
            if (stillDefaultTitle || needsRefinement), !titlingInProgress.contains(sessionId) {
                let titleBeforeGeneration = session.title
                let refine = needsRefinement
                Task {
                    // Siehe waitUntilIdle(): eine gequeute Folgenachricht kann isStreaming
                    // zwischen dem Aufruf hier und der eigentlichen Ausführung bereits wieder auf
                    // true gesetzt haben (siehe isStreaming-didSet) – dann NICHT parallel zur neu
                    // gestarteten Konversation um Modell-/Netzwerkkapazität konkurrieren.
                    await self.waitUntilIdle()
                    await self.generateTitle(sessionId: sessionId, previousTitle: titleBeforeGeneration, refine: refine)
                }
            }
        }

        // Glossar des Themas: gebündelt nach einigen Antworten.
        noteAnswerForGlossary(sessionId: sessionId)

        if autoImageToTextEnabled,
           let msg = session.messages.last(where: { $0.role == "user" && $0.imageBase64 != nil && $0.imageDescription == nil }),
           !describingImages.contains(msg.id) {
            let base64 = msg.imageBase64!
            let msgId = msg.id
            Task {
                await self.waitUntilIdle()
                await self.describeImage(sessionId: sessionId, messageId: msgId, base64: base64)
            }
        }
    }

    /// Wartet, bis `isStreaming` wieder `false` ist, damit Hintergrund-Jobs nicht mit einer
    /// nachgereichten Nachricht (siehe `isStreaming`-didSet) um dasselbe Modell konkurrieren.
    /// Zeitlich begrenzt (10 min) und abbruchfähig.
    func waitUntilIdle() async {
        let idleTimeout = Date().addingTimeInterval(600)
        while isStreaming && Date() < idleTimeout && !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
    }

    /// Namen der Themen – das Modell soll bevorzugt diese wiederverwenden.
    var knownSubjects: [String] {
        topics.filter { !$0.isArchived }.map(\.name).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// Hinweis für das Modell, welche Themen es gibt. Archivierte nur als zweite Wahl: Nennt es
    /// eines, fragt der Chip nach dem Wiederherstellen.
    var topicHint: String {
        let active = knownSubjects.prefix(40)
        let archived = archivedRootTopics.map(\.name).prefix(20)
        var hint = active.isEmpty ? "" : " Vorhandene Themen (genau so übernehmen, wenn eines passt; nur sonst ein neues nennen): \(active.joined(separator: ", "))."
        if !archived.isEmpty {
            hint += " Archivierte Themen (nur nennen, wenn kein anderes vorhandenes passt): \(archived.joined(separator: ", "))."
        }
        return hint
    }

    /// Auto-Labeling: Titel (2–4 Wörter) und Fach-Etikett in einem Aufruf. Nach der ersten Antwort
    /// und einmal nach der dritten Frage (`refine`), falls sich der Schwerpunkt verschoben hat.
    func generateTitle(sessionId: UUID, previousTitle: String, refine: Bool = false) async {
        titlingInProgress.insert(sessionId)
        defer { titlingInProgress.remove(sessionId) }

        guard let sessionIdx = sessions.firstIndex(where: { $0.id == sessionId }) else { return }
        let dialog = sessions[sessionIdx].messages.filter { $0.role == "user" || $0.role == "assistant" }
        // Beim Nachschärfen den ganzen bisherigen Verlauf (gekürzt), sonst den Anfang.
        let context = refine ? Array(dialog.suffix(10)) : Array(dialog.prefix(6))
        guard !context.isEmpty else { return }

        backgroundJobStatus = L("Generiere Titel …")
        defer { if backgroundJobStatus == L("Generiere Titel …") { backgroundJobStatus = nil } }

        let subjectHint = topicHint
        let schema: [String: Any] = [
            "type": "object",
            "properties": ["title": ["type": "string"], "subject": ["type": "string"]],
            "required": ["title", "subject"], "additionalProperties": false]
        let raw = await sendInvisiblePrompt(
            "Gib diesem Gespräch einen Titel aus 2–4 Wörtern, der das konkrete Fachthema nennt " +
            "(z. B. „Michaelis-Menten-Kinetik“, „Gerinnungskaskade Ablauf“, „Dijkstra-Algorithmus“). " +
            "Keine Füllwörter wie „Erklärung“, „Frage zu“ oder „Hilfe bei“, keine Anführungszeichen, keine Emojis. " +
            "Ordne es außerdem einem allgemeinen Fach zu (1–2 Wörter, z. B. „Physiologie“, „Biochemie“, „Algorithmen“, „Analysis“)." +
            subjectHint +
            (refine ? " Berücksichtige den gesamten bisherigen Verlauf, nicht nur den Anfang." : "") +
            " Antworte nur mit JSON: {\"title\": \"…\", \"subject\": \"…\"}",
            context: context,
            useBackgroundJobModel: true,
            jsonSchema: ("chat_title", schema)
        )
        // Fehler (Netzwerk/HTTP) werden nicht als Titel übernommen.
        guard let raw, !raw.isEmpty, let parsed = Self.parseTitleAndSubject(raw) else { return }

        guard let idx = sessions.firstIndex(where: { $0.id == sessionId }) else { return }
        // Nur überschreiben, wenn der Titel zwischenzeitlich nicht (z. B. vom Nutzer) geändert wurde.
        guard sessions[idx].title == previousTitle else { return }
        if !parsed.title.isEmpty { sessions[idx].title = parsed.title }
        if let subject = parsed.subject, !subject.isEmpty {
            // Bekanntes Thema → still zuordnen, neues → Vorschlag im Chip.
            applyModelTopic(subject, toSession: sessionId)
        }
        if refine || sessions[idx].messages.filter({ $0.role == "user" }).count >= 3 {
            sessions[idx].titleRefined = true
        }
    }

    /// Liest {"title", "subject"}; fällt auf reinen Text (nur Titel) zurück.
    nonisolated static func parseTitleAndSubject(_ raw: String) -> (title: String, subject: String?)? {
        func clean(_ text: String) -> String {
            let line = text.components(separatedBy: .newlines).first ?? text
            return String(line.trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'„“”.·")).prefix(40))
        }
        var text = raw.replacingOccurrences(of: "```json", with: "").replacingOccurrences(of: "```", with: "")
        if let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end {
            text = String(text[start...end])
        }
        if let data = text.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let title = clean(object["title"] as? String ?? "")
            let subject = (object["subject"] as? String).map { String(clean($0).prefix(30)) }
            return title.isEmpty && (subject ?? "").isEmpty ? nil : (title, subject)
        }
        let title = clean(raw)
        return title.isEmpty || title.count > 60 ? nil : (title, nil)
    }

    /// Bild-zu-Text: beschreibt einen angehängten Screenshot im Hintergrund, damit ältere
    /// Bilder im Verlauf als günstiger Text statt als erneut mitgeschicktes Rohbild zur
    /// Verfügung stehen (siehe `apiMessages`).
    func describeImage(sessionId: UUID, messageId: UUID, base64: String) async {
        // Schutz vor doppelter Ausführung: sendMessage und runBackgroundJobsIfNeeded stoßen beide einen
        // Task an; dasselbe Bild soll nur einmal beschrieben werden.
        guard !describingImages.contains(messageId) else { return }
        if let sIdx = sessions.firstIndex(where: { $0.id == sessionId }),
           let mIdx = sessions[sIdx].messages.firstIndex(where: { $0.id == messageId }),
           sessions[sIdx].messages[mIdx].imageDescription != nil {
            return // bereits beschrieben
        }
        describingImages.insert(messageId)
        defer { describingImages.remove(messageId) }

        backgroundJobStatus = L("Beschreibe Bild …")
        defer { if backgroundJobStatus == L("Beschreibe Bild …") { backgroundJobStatus = nil } }

        let description = await sendInvisiblePrompt(
            "Beschreibe kurz und präzise (2-4 Sätze), was auf diesem Screenshot zu sehen ist. " +
            "Antworte NUR mit der Beschreibung, ohne Einleitung.",
            context: [],
            imageBase64: base64,
            useBackgroundJobModel: true
        )
        // Bei Fehlern bleibt imageDescription nil – der Freeze-Mechanismus snapshotet dann
        // nil und die Nachricht wird ohne Bildkontext eingefroren (weiterhin korrekt).
        guard let description else { return }

        guard let sessionIdx = sessions.firstIndex(where: { $0.id == sessionId }),
              let msgIdx = sessions[sessionIdx].messages.firstIndex(where: { $0.id == messageId })
        else { return }
        sessions[sessionIdx].messages[msgIdx].imageDescription = description
    }
}
