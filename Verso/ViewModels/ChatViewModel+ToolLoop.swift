import Foundation
import SwiftUI
import AppKit
import Combine
import os

// Tool-Loop nach dem Stream: Tool-Calls ausführen, Ergebnisse einspeisen, Registry-Sync.
extension ChatViewModel {
    // MARK: - Nach Streaming: Tool-Calls ausführen oder fertig

    static var toolLimitFallbackAnswer: String { L("Ich konnte nach mehreren Tool-Aufrufen keine brauchbare Antwort finden. Versuch's gerne mit einer präziseren Frage oder einer anderen Quelle.") }

    func handleFinished(profile: EndpointProfile, sessionIdx: Int, assistantMsgId: UUID,
                        sessionId: UUID, prevMessages: [[String: Any]]) {
        guard sessions.indices.contains(sessionIdx),
              let mIdx = sessions[sessionIdx].messages.firstIndex(where: { $0.id == assistantMsgId }) else {
            finishExchange(sessionId: sessionId); return
        }

        // Geführt und Nur Text: Aufrufe gibt es nicht; ein versehentlicher Marker bleibt einfach Text.
        if answerMode(for: profile) != .agentic {
            sessions[sessionIdx].messages[mIdx].toolCalls = nil
            if runCodeFromAnswer(profile: profile, sessionIdx: sessionIdx, mIdx: mIdx, prevMessages: prevMessages) { return }
            if answerWasTruncated { sessions[sessionIdx].messages[mIdx].stopNote = .truncated }
            finishExchange(sessionId: sessionId)
            return
        }

        // --- Inline-Fallback-Parser ---
        // Für Modelle/Server ohne natives Function-Calling. Das Thinking bleibt sichtbar, nur
        // das Tool-Markerfragment wird entfernt.
        // Hat der Server echte tool_calls geliefert, werden eingebettete Marker ignoriert – sie stammen
        // dann eher aus zitierten Webinhalten als aus einer Absicht des Modells. Aus dem Thinking werden
        // Calls nur übernommen, wenn die sichtbare Antwort leer ist.
        var inlineCalls: [ToolCallParser.ParsedCall] = []
        let hasNativeCalls = !(sessions[sessionIdx].messages[mIdx].toolCalls ?? []).isEmpty
        if !hasNativeCalls {
            let (contentCalls, cleanedContent) = ToolCallParser.extractInlineCalls(
                from: sessions[sessionIdx].messages[mIdx].content)
            if !contentCalls.isEmpty {
                inlineCalls.append(contentsOf: contentCalls)
                sessions[sessionIdx].messages[mIdx].content = cleanedContent
            }
            let visibleIsEmpty = sessions[sessionIdx].messages[mIdx].content
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if contentCalls.isEmpty, visibleIsEmpty,
               let thinking = sessions[sessionIdx].messages[mIdx].thinking, !thinking.isEmpty {
                let (thinkingCalls, cleanedThinking) = ToolCallParser.extractInlineCalls(from: thinking)
                if !thinkingCalls.isEmpty {
                    inlineCalls.append(contentsOf: thinkingCalls)
                    sessions[sessionIdx].messages[mIdx].thinking = cleanedThinking.isEmpty ? nil : cleanedThinking
                }
            }
            // Nur aktive Tools dürfen über den Ersatz-Parser ausgelöst werden.
            inlineCalls = inlineCalls.filter { ToolRegistry.shared.tool(named: $0.name)?.isEnabled == true }
        }

        if !inlineCalls.isEmpty {
            let existing = sessions[sessionIdx].messages[mIdx].toolCalls ?? []
            var seen = Set(existing.map { "\($0.name)\u{001F}\($0.arguments)" })
            let syntheticCalls = inlineCalls.compactMap { parsed -> ToolCallInfo? in
                let key = "\(parsed.name)\u{001F}\(parsed.arguments)"
                guard seen.insert(key).inserted else { return nil }
                return ToolCallInfo(id: "inline_\(UUID().uuidString.prefix(8))",
                                    index: nil, name: parsed.name, arguments: parsed.arguments)
            }
            sessions[sessionIdx].messages[mIdx].toolCalls = existing + syntheticCalls
        }

        guard let receivedToolCalls = sessions[sessionIdx].messages[mIdx].toolCalls,
              !receivedToolCalls.isEmpty else {
            if runCodeFromAnswer(profile: profile, sessionIdx: sessionIdx, mIdx: mIdx, prevMessages: prevMessages) { return }
            if !answerWasTruncated, addForgottenQuizCard(sessionIdx: sessionIdx) { return }
            if answerWasTruncated { sessions[sessionIdx].messages[mIdx].stopNote = .truncated }
            finishExchange(sessionId: sessionId); return
        }

        // OpenAI verlangt, dass assistant.tool_calls[].id und tool.tool_call_id exakt übereinstimmen.
        // Ollama und einige kompatible Server lassen die ID leer. Die deterministische Ersatz-ID bleibt
        // über UI, Folge-Turn und gespeicherte Historie identisch.
        var toolCalls = Self.normalizedToolCalls(receivedToolCalls, messageID: assistantMsgId)

        // Die Regeln (Rundenlimit, Wiederholungen, abgeschnittene Aufrufe) stehen in AgentLoop. Die Tools
        // bleiben auch nach dem Limit in der Anfrage: oMLX nimmt sie sonst aus der Chat-Vorlage, und der
        // gesamte Prompt müsste neu berechnet werden.
        let next = agentLoop.plan(toolCalls, maxRounds: maxToolRounds, truncated: answerWasTruncated,
                                  quizIsComplete: QuizProgress(messages: sessions[sessionIdx].messages).isComplete)
        func apply(_ verdicts: [AgentLoop.Verdict]) {
            for (index, verdict) in verdicts.enumerated() {
                guard case .refuse(let text, let note) = verdict else { continue }
                toolCalls[index].result = text
                toolCalls[index].limitNote = note
            }
            sessions[sessionIdx].messages[mIdx].toolCalls = toolCalls
        }
        switch next {
        case .stop(let verdicts, let reason):
            apply(verdicts)
            if sessions[sessionIdx].messages[mIdx].content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                sessions[sessionIdx].messages[mIdx].content = Self.toolLimitFallbackAnswer
            }
            if reason == .limit { sessions[sessionIdx].messages[mIdx].stopNote = .toolLimit }
            finishExchange(sessionId: sessionId)
            return
        case .askForAnswer(let verdicts):
            apply(verdicts)
            continueAfterToolRound(profile: profile, sessionIdx: sessionIdx, mIdx: mIdx,
                                   assistantMsgId: assistantMsgId, sessionId: sessionId,
                                   prevMessages: prevMessages, generation: streamGeneration)
            return
        case .runTools(let verdicts):
            apply(verdicts)
        }
        let capturedCalls = toolCalls
        let capturedSessionID = sessions[sessionIdx].id.uuidString
        // Generation für den asynchronen Tool-Lauf festhalten: Nach einem cancelStreaming() während der
        // Ausführung ist sie rotiert, und der abgebrochene Task fasst isStreaming und den Folge-Stream nicht
        // mehr an.
        let generation = streamGeneration

        // Der Tool-Task wird referenziert, damit cancelStreaming() ihn stoppen kann.
        toolContinuationTask = Task { [weak self] in
            // Tools über Registry parallel ausführen
            var updated = capturedCalls
            var artifactsByIndex: [Int: [ToolArtifact]] = [:]
            let work = Task { await Self.runTools(capturedCalls, sessionID: capturedSessionID) }
            await MainActor.run { self?.toolExecutionTask = work }
            let results = await work.value
            await MainActor.run { self?.toolExecutionTask = nil }
            for (i, result) in results {
                updated[i].result = result.formatted
                updated[i].source = result.source
                if !result.artifacts.isEmpty { artifactsByIndex[i] = result.artifacts }
            }
            // „Jetzt antworten“ hat die Ausführung beendet: Offene Aufrufe bekommen eine klare Antwort.
            for i in updated.indices where updated[i].result == nil { updated[i].result = AgentLoop.answerNowMessage }
            let failed = Set(results.filter { $0.1.isError }.map(\.0))

            // Nach cancelStreaming() ist isStreaming bereits false und die Warteschlange angehalten. Ein
            // abgebrochener Task verlässt die Runde hier still, um einen neu gestarteten Stream nicht zu stören.
            if Task.isCancelled { return }
            guard let self else { return }
            let generationStillCurrent = await MainActor.run { self.streamGeneration == generation }
            guard generationStillCurrent else { return }

            await MainActor.run { [weak self] in
                guard let self else { return }
                self.toolContinuationTask = nil
                guard let sessionIdx = self.sessions.firstIndex(where: { $0.id == sessionId }) else {
                    self.failCurrentExchange(sessionId: sessionId, targetMsgId: assistantMsgId,
                                              message: "Die Session wurde während der Tool-Ausführung gelöscht.")
                    return
                }
                // Message-Index nach dem asynchronen Tool-Lauf neu suchen: Die Nachricht kann inzwischen entfernt
                // oder verschoben sein.
                guard let mIdx = self.sessions[sessionIdx].messages.firstIndex(where: { $0.id == assistantMsgId }) else {
                    self.failCurrentExchange(sessionId: sessionId, targetMsgId: assistantMsgId,
                                              message: "Die Nachricht wurde während der Tool-Ausführung gelöscht.")
                    return
                }

                let inserted = self.applyArtifacts(artifactsByIndex, to: &updated, sessionIdx: sessionIdx)
                let waitsForUser = inserted.waitsForUser

                // Beleg- und Bildnummern im ganzen Chat eindeutig machen, bevor die Ergebnisse ans
                // Modell gehen (nach den Artefakten, damit die Abbildungen mitnummeriert werden).
                let earlierCalls = self.sessions[sessionIdx].messages[..<mIdx].flatMap { $0.toolCalls ?? [] }
                updated = Self.renumberCitations(in: updated, after: earlierCalls)

                let ran = updated.indices.filter { capturedCalls[$0].result == nil }
                let outcome = self.agentLoop.record(ran.map { (updated[$0], failed.contains($0)) }, maxRounds: self.maxToolRounds)
                for (position, note) in zip(ran, outcome.notes) { if let note { updated[position].result? += "\n\n" + note } }
                // Letzte erlaubte Runde: Das letzte Tool-Ergebnis trägt den Abschluss-Hinweis.
                if outcome.isFinal, let last = updated.indices.last { updated[last].limitNote = .finalRound }
                self.sessions[sessionIdx].messages[mIdx].toolCalls = updated
                for id in inserted.outputs { self.dropSupersededOutput(newer: id, sessionIdx: sessionIdx) }

                // Nach einer Abfragekarte wartet die App auf die Antwort des Nutzers – das Modell
                // soll die Lösung nicht gleich hinterherschreiben.
                if waitsForUser {
                    self.finishExchange(sessionId: sessionId)
                    return
                }

                self.continueAfterToolRound(profile: profile, sessionIdx: sessionIdx, mIdx: mIdx,
                                            assistantMsgId: assistantMsgId, sessionId: sessionId,
                                            prevMessages: prevMessages, generation: generation)
            }
        }
    }

    /// Führt die offenen Aufrufe einer Runde aus. Suchen und Lesen im Netz laufen gleichzeitig.
    /// Datei-Werkzeuge teilen sich den Arbeitsordner und laufen in der Reihenfolge des Modells
    /// („anlegen, dann ausführen“).
    nonisolated static func runTools(_ calls: [ToolCallInfo], sessionID: String) async -> [(Int, ToolResult)] {
        let open = calls.enumerated().filter { $0.element.result == nil }.map { ($0.offset, $0.element) }
        let ordered = open.filter { ToolRegistry.usesWorkspace($0.1.name) }
        return await withTaskGroup(of: [(Int, ToolResult)].self) { group in
            for (i, tc) in open where !ToolRegistry.usesWorkspace(tc.name) {
                group.addTask {
                    [(i, await ToolRegistry.shared.execute(name: tc.name, arguments: tc.arguments, sessionID: sessionID))]
                }
            }
            if !ordered.isEmpty {
                group.addTask {
                    var results: [(Int, ToolResult)] = []
                    for (i, tc) in ordered {
                        guard !Task.isCancelled else { break }
                        results.append((i, await ToolRegistry.shared.execute(name: tc.name, arguments: tc.arguments, sessionID: sessionID)))
                    }
                    return results
                }
            }
            var all: [(Int, ToolResult)] = []
            for await batch in group { all += batch }
            return all
        }
    }

    /// Fügt Ergebnisse in den Chat ein: Ausgaben und Karten als eigene Nachrichten, alles andere am Aufruf.
    func applyArtifacts(_ byIndex: [Int: [ToolArtifact]], to calls: inout [ToolCallInfo], sessionIdx: Int) -> (waitsForUser: Bool, outputs: [UUID]) {
        var waitsForUser = false
        var outputs: [UUID] = []
        for (index, artifacts) in byIndex.sorted(by: { $0.key < $1.key }) {
            for artifact in artifacts {
                switch artifact {
                case .image(let base64):
                    sessions[sessionIdx].messages.append(ChatMessage(role: "assistant", content: "", imageBase64: base64, imageID: UUID()))
                case .html(let html, let allowedHosts, let id):
                    var message = ChatMessage(id: id, role: "assistant", content: "", htmlArtifact: html)
                    message.htmlAllowedHosts = allowedHosts.isEmpty ? nil : allowedHosts
                    sessions[sessionIdx].messages.append(message)
                    outputs.append(id)
                case .files(let refs):
                    calls[index].files = refs
                case .modelImages(let ids):
                    calls[index].modelImages = ids
                case .quiz(let card):
                    var message = ChatMessage(role: "assistant", content: "")
                    message.quizCard = card
                    sessions[sessionIdx].messages.append(message)
                    waitsForUser = true
                case .modelImage(let number):
                    // Nur für das Modell: apiMessages(for:) hängt den Screenshot nach den
                    // Tool-Ergebnissen an – in dieser Runde wie in jeder späteren Anfrage.
                    calls[index].recalledScreenshot = number
                case .researchImages(let refs):
                    calls[index].researchImages = (calls[index].researchImages ?? []) + refs
                case .researchStatus(let statuses):
                    calls[index].researchStatus = statuses
                case .researchPhases(let phases):
                    calls[index].researchPhases = phases
                }
            }
        }
        return (waitsForUser, outputs)
    }

    // MARK: Eingreifen

    /// „Jetzt antworten“: Werkzeugarbeit beenden, das Modell antwortet mit dem, was es hat.
    func answerNow() {
        guard isStreaming else { return }
        agentLoop.answerNow = true
        toolExecutionTask?.cancel()
    }

    /// Zweimal hintereinander nur Fehlschläge: Das Modell ist mit Werkzeugen wohl überfordert. Nur ein
    /// Hinweis – umgestellt wird nie von selbst.
    func watchToolTrouble(sessionId: UUID) {
        guard let profile = answeringProfile, answerMode(for: profile) == .agentic,
              let messages = sessions.first(where: { $0.id == sessionId })?.messages else { return }
        let start = (messages.lastIndex { $0.role == "user" } ?? -1) + 1
        let calls = messages[start...].flatMap { $0.toolCalls ?? [] }.filter { ToolRegistry.usesWorkspace($0.name) }
        guard !calls.isEmpty else { return }
        let key = ModelSettings.key(for: profile.model)
        if calls.contains(where: { $0.result?.hasPrefix("<TOOL_ERROR>") == false }) {
            toolTrouble[key] = 0
        } else {
            toolTrouble[key, default: 0] += 1
            if toolTrouble[key] == 2 { toolTroubleModel = profile.model }
        }
    }

    /// „Weitermachen“ an einer unvollständigen Antwort (Höchstlänge oder Rundenlimit erreicht).
    func continueAnswer(messageId: UUID) {
        guard !isStreaming, let sIdx = sessions.firstIndex(where: { $0.messages.contains { $0.id == messageId } }),
              let mIdx = sessions[sIdx].messages.firstIndex(where: { $0.id == messageId }) else { return }
        let wasCut = sessions[sIdx].messages[mIdx].stopNote == .truncated
        sessions[sIdx].messages[mIdx].stopNote = nil
        sendMessage(text: wasCut ? "Schreib genau dort weiter, wo deine Antwort abgebrochen ist. Wiederhole nichts."
                                 : "Arbeite an der Aufgabe weiter, wo du aufgehört hast, und beantworte sie dann.",
                    displayText: L("Weitermachen"))
    }

    /// Nachrichten, die der Nutzer während der Werkzeugarbeit geschickt hat, kommen zwischen zwei Schritte
    /// statt erst nach der Antwort. Mit Bild warten sie in der Schlange.
    private func takeInterjections(sessionIdx: Int) -> [[String: Any]] {
        let id = sessions[sessionIdx].id
        let texts = queuedMessages.filter { $0.sessionId == id && $0.imageBase64 == nil }
        guard !texts.isEmpty else { return [] }
        queuedMessages.removeAll { item in texts.contains { $0.id == item.id } }
        return texts.map { item in
            sessions[sessionIdx].messages.append(ChatMessage(role: "user", content: item.text))
            return ["role": "user", "content": item.text]
        }
    }

    /// Startet die nächste Modell-Runde nach einer Tool-Runde. Assistant-Turn und Tool-Ergebnisse
    /// kommen aus `apiMessages(for:)` – derselben Funktion, die später den Chat-Verlauf baut. So
    /// ist diese Runde Byte für Byte identisch mit dem Verlauf der nächsten Frage (inkl.
    /// `reasoning_content`), und der Prefix-Cache des Servers greift.
    func continueAfterToolRound(profile: EndpointProfile, sessionIdx: Int, mIdx: Int,
                                assistantMsgId: UUID, sessionId: UUID,
                                prevMessages: [[String: Any]], generation: UUID) {
        guard let url = EndpointManager.chatCompletionsURL(for: profile) else {
            failCurrentExchange(sessionId: sessionId, targetMsgId: assistantMsgId,
                                message: L("Ungültige Endpunkt-URL im Profil „\(profile.name)“."))
            return
        }
        let session = sessions[sessionIdx]
        var nextMessages = prevMessages
        nextMessages.append(contentsOf: apiMessages(for: session.messages[mIdx],
                                                    provider: profile.provider,
                                                    question: session.messages[..<mIdx].last { $0.role == "user" },
                                                    recalledScreenshot: screenshotLookup(in: session.messages)))
        nextMessages.append(contentsOf: takeInterjections(sessionIdx: sessionIdx))

        let newMsgId = UUID()
        sessions[sessionIdx].messages.append(ChatMessage(id: newMsgId, role: "assistant", content: ""))

        // Der Folge-Stream startet ausdrücklich im „streaming“-Zustand, damit UI und Token-Strom
        // übereinstimmen.
        isStreaming = true
        startStream(profile: profile, url: url, messages: nextMessages,
                    targetMsgId: newMsgId, sessionId: sessionId,
                    isFallbackAttempt: isUsingFallback,
                    generation: generation)
    }

    /// Screenshot-Nummer → Base64 für `recall_screenshot`-Bilder im Request (lazy pro Nummer).
    func screenshotLookup(in messages: [ChatMessage]) -> (Int) -> String? {
        let numbers = Self.screenshotNumbers(in: messages)
        return { number in
            guard let id = numbers.first(where: { $0.value == number })?.key,
                  let msg = messages.first(where: { $0.id == id }) else { return nil }
            return Self.imagePayloadBase64(for: msg)
        }
    }

    // MARK: - Tool-Registry-Sync

    /// Injiziert konfigurierbare Werte (searxngURL, maxBrowseCharacters) in die Registry-Tools.
    /// Muss nach loadSettings() und nach Settings-Änderungen aufgerufen werden.
    /// Screenshots einer Session für `recall_screenshot` (Base64 ggf. von Platte).
    func chatScreenshots(sessionID: String?) -> [ChatScreenshot] {
        guard let sessionID, let session = sessions.first(where: { $0.id.uuidString == sessionID }) else { return [] }
        let numbers = Self.screenshotNumbers(in: session.messages)
        return session.messages.compactMap { msg in
            guard let number = numbers[msg.id], let b64 = Self.imagePayloadBase64(for: msg) else { return nil }
            let caption = msg.content.isEmpty ? "" : "Frage dazu: „\(msg.content.prefix(120))“"
            return ChatScreenshot(number: number, base64: b64, caption: caption)
        }.sorted { $0.number < $1.number }
    }

    /// Korrigierte Fassung derselben HTML-Datei in dieser Runde: Die vorige verschwindet aus dem Chat,
    /// damit der Nutzer nicht zwei fast gleiche Ausgaben untereinander sieht.
    func dropSupersededOutput(newer id: UUID, sessionIdx: Int) {
        let messages = sessions[sessionIdx].messages
        let start = (messages.lastIndex { $0.role == "user" } ?? -1) + 1
        let refs = messages[start...].flatMap { $0.toolCalls ?? [] }.flatMap { $0.researchImages ?? [] }.filter(\.isHTML)
        guard let name = refs.first(where: { $0.imageID == id })?.caption else { return }
        let old = Set(refs.filter { $0.caption == name && $0.imageID != id }.map(\.imageID))
        guard !old.isEmpty else { return }
        sessions[sessionIdx].messages.removeAll { old.contains($0.id) && $0.htmlArtifact != nil }
    }

    /// Server des Rerankers: der gewählte, sonst der des Hauptmodells.
    var rerankerProfile: EndpointProfile? { profiles.first { $0.id == research.rerankerProfileID } ?? activeProfile }

    /// Der eingestellte Reranker; `nil`, wenn er aus ist oder keiner gewählt wurde.
    var selectedReranker: Reranker? {
        guard research.rerankerMode == .auto else { return nil }
        switch research.rerankerPlace {
        case .mac:
            return research.localReranker.flatMap { $0.isInstalled ? LocalReranker(model: $0, timeout: research.rerankerTimeout) : nil }
        case .server:
            let model = research.rerankerModel.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !model.isEmpty, let profile = rerankerProfile else { return nil }
            return ServerReranker(profile: profile, model: model, timeout: research.rerankerTimeout)
        }
    }

    /// Überträgt Recherche-Einstellungen, Reranker und Exa-Key in die Web-Tools.
    func syncResearchConfiguration() {
        let settings = research
        let reranker = selectedReranker
        let registry = ToolRegistry.shared
        if let tool = registry.tool(named: "web_search") as? WebSearchTool {
            tool.configuration.settings = settings
            tool.configuration.reranker = reranker
            tool.configuration.exaAPIKey = exaAPIKey
            tool.configuration.braveAPIKey = braveAPIKey
        }
        if let tool = registry.tool(named: "browse_url") as? BrowseURLTool {
            tool.configuration.settings = settings
            tool.configuration.reranker = reranker
            tool.currentQuestionProvider = { [weak self] sessionID in
                guard let self else { return nil }
                let session = (sessionID.flatMap { sid in self.sessions.first(where: { $0.id.uuidString == sid }) })
                    ?? self.activeSession
                return session?.messages.last(where: { $0.role == "user" })?.content
            }
        }
    }

    /// Übergibt die MCP-Server an den Manager und ihre Werkzeuge an die Registry.
    func syncMCPTools() {
        MCPManager.shared.update(servers: mcpServers)
        ToolRegistry.shared.mcpEnabled = mcpEnabled
        ToolRegistry.shared.setExternalTools(MCPManager.shared.makeTools())
        if !mcpEnabled { MCPManager.shared.terminateAll() }
    }

    func syncToolRegistry() {
        let registry = ToolRegistry.shared
        syncMCPTools()
        if let searchTool = registry.tool(named: "web_search") as? WebSearchTool {
            searchTool.searxngURL = searxngURL
            searchTool.configuration.searxngHeaders = searxngHeaders(for: activeSearXNGServer)
            searchTool.isEnabled = searchEnabled
        }
        if let browseTool = registry.tool(named: "browse_url") as? BrowseURLTool {
            browseTool.maxBrowseCharacters = maxBrowseCharacters
        }
        syncResearchConfiguration()
        DownloadPermissions.shared.allowedDomains = { [weak self] in self?.downloadAllowedDomains ?? [] }
        DownloadPermissions.shared.addAllowedDomain = { [weak self] host in
            guard let self, !self.downloadAllowedDomains.contains(host) else { return }
            self.downloadAllowedDomains.append(host)
        }
        HTMLLibraryPermissions.shared.allowedDomains = { [weak self] in self?.htmlLibraryDomains ?? [] }
        HTMLLibraryPermissions.shared.addAllowedDomain = { [weak self] host in
            guard let self, !self.htmlLibraryDomains.contains(host) else { return }
            self.htmlLibraryDomains.append(host)
        }
        if let recall = registry.tool(named: "recall_screenshot") as? RecallScreenshotTool {
            recall.screenshotProvider = { [weak self] sessionID in self?.chatScreenshots(sessionID: sessionID) ?? [] }
        }
        connectFileTools()
        // Tool-Zustände leben in der Registry, nicht als @Published; der globale Einstellungs-Autosave
        // bekommt ihre Änderungen nicht mit. syncToolRegistry() läuft nur bei Änderungen durch den Nutzer
        // (und einmal im Init) – hier wird deshalb direkt gespeichert.
        saveSettings()
    }

    /// Aktiviert oder deaktiviert Web-Suche und URL-Browsing gemeinsam, passend zum Schalter in
    /// SearchTabView. Ruft sofort saveSettings() und syncToolRegistry() auf: Erst syncToolRegistry()
    /// überträgt die Werte in die laufenden Tool-Instanzen.
    func setSearchAndBrowsingEnabled(_ enabled: Bool) {
        searchEnabled = enabled
        if let browseTool = ToolRegistry.shared.tool(named: "browse_url") {
            browseTool.isEnabled = enabled
        }
        syncToolRegistry()
        saveSettings()
    }

    static func normalizedToolCalls(_ calls: [ToolCallInfo], messageID: UUID) -> [ToolCallInfo] {
        calls.enumerated().map { offset, call in
            guard call.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return call }
            var normalized = call
            normalized.id = "call_\(messageID.uuidString.lowercased())_\(offset)"
            return normalized
        }
    }
}
