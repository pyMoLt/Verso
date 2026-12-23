import Foundation
import os

// MARK: - ToolRegistry

/// Zentrale Registrierung aller verfügbaren Tools.
/// - Nur **aktivierte** Tools tauchen im API-Schema und im System-Prompt auf.
/// - Reihenfolge ist stabil (für KV-Cache-Reuse wichtig, s. FINDINGS.md §1).
final class ToolRegistry {
    static let shared = ToolRegistry()

    var currentSessionID: String?

    private(set) var tools: [AppTool]

    private init() {
        tools = [
            WebSearchTool(),
            BrowseURLTool(),
            RunFileTool(),
            WriteFileTool(),
            EditFileTool(),
            ReadFileTool(),
            QuizCardTool(),
            AskUserTool(),
            CalculateTool(),
            RecallScreenshotTool()
        ]
    }

    /// Die Datei-Werkzeuge gehören zusammen und haben einen gemeinsamen Schalter.
    static let fileTools = ["run_file", "write_file", "edit_file", "read_file"]
    /// Schlüssel dieses Schalters in den gespeicherten Einstellungen.
    static let fileToolsKey = "coding_sandbox"
    /// Werkzeug älterer Fassungen: Modelle rufen es in älteren Chats noch auf, angeboten wird es nicht.
    private let legacyCodingTool = CodingTool()

    nonisolated static func usesWorkspace(_ name: String) -> Bool { ["run_file", "write_file", "edit_file", "read_file", "coding_sandbox"].contains(name) }

    var fileToolsEnabled: Bool {
        get { tool(named: "run_file")?.isEnabled ?? false }
        set { for tool in tools where Self.fileTools.contains(tool.name) { tool.isEnabled = newValue } }
    }

    /// Werkzeuge mit eigenem Schalter in den Einstellungen.
    var switchableTools: [AppTool] { tools.filter { !Self.fileTools.contains($0.name) || $0.name == "run_file" } }

    // MARK: - Aktive Tools

    /// Standard-Schwierigkeit für `quiz_card` (Einstellungen → Lernen). Ändert den System-Prompt
    /// nur, wenn der Nutzer die Einstellung wechselt – nicht von Anfrage zu Anfrage.
    var quizDifficulty: StudyDifficulty = .medium

    /// Werkzeuge angeschlossener MCP-Server, aus `MCPManager`.
    private(set) var externalTools: [AppTool] = []
    /// Funktionen → MCP-Server; aus heißt: keine externen Werkzeuge im Chat.
    var mcpEnabled = true

    func setExternalTools(_ tools: [AppTool]) { externalTools = tools }

    /// Eingebaute und (falls eingeschaltet) externe Werkzeuge.
    var allTools: [AppTool] { tools + (mcpEnabled ? externalTools : []) }

    /// Angebotene Werkzeuge. Was die Datei-Werkzeuge mit abdecken, fehlt dann: Weniger Auswahl macht
    /// vor allem kleine Modelle zuverlässiger.
    var enabledTools: [AppTool] {
        let covered: Set<String> = fileToolsEnabled ? ["calculate", "recall_screenshot"] : []
        return allTools.filter { $0.isEnabled && !covered.contains($0.name) }
    }

    /// OpenAI-kompatibles Schema-Array — nur für aktive Tools.
    var schemas: [[String: Any]] { enabledTools.map { $0.openAISchema } }

    /// Prompt-Erweiterung für aktive Tools: kurze Regeln für den System-Prompt. Die Tool-Beschreibungen
    /// stehen bereits im `tools`-Schema des Requests und werden hier nicht wiederholt.
    var systemPromptAddition: String {
        let names = Set(enabledTools.map(\.name))
        guard !names.isEmpty else { return "" }
        var rules = ["Nutze Tools nur, wenn sie wirklich helfen – einfache Fragen beantwortest du direkt."]
        if names.contains("web_search") {
            rules.append("Bei Fakten, Zahlen, Leitlinien oder Aktuellem, bei denen du unsicher bist: `web_search` (führe keine redundanten Folgesuchen durch, sobald die benötigten Fakten vorliegen). Zitiere [W#] nur für Belege, die dir `web_search` in diesem Gespräch tatsächlich geliefert hat – ohne Suche keine [W#]-Angaben, und erfinde keine Quellen.")
        }
        if names.contains("run_file") {
            rules.append("Berechnungen mit mehreren Schritten, Datenauswertung, Grafiken und interaktive Darstellungen führst du mit `run_file` aus, statt Code in den Chat zu schreiben – Python oder HTML, je nachdem was passt (Python für Zahlen und Plots, HTML für Interaktives). Änderungen an einer vorhandenen Datei: `edit_file` mit run = true. Geht es um den Code selbst (erklären, besprechen, üben), schreibe ihn in den Chat.")
            rules.append("Dateien liegen im Arbeitsordner dieses Chats und bleiben dort. Grafiken und Ausgaben zeigst du, indem du ihre Nummer [B#] allein in eine Zeile schreibst – an der Stelle deiner Erklärung, zu der sie gehören.")
        }
        if names.contains("recall_screenshot") {
            rules.append("Musst du eine frühere Folie genau ansehen, hole sie mit `recall_screenshot`.")
        }
        if names.contains("quiz_card") {
            rules.append("Will der Nutzer abgefragt oder getestet werden („frag mich ab“, „teste mich“, „Quiz“), jede Frage einzeln als `quiz_card` stellen (nicht als Text) und auf die Antwort warten; nach dem Feedback die nächste Frage wieder als `quiz_card`. Nennt er eine Anzahl, genau so viele Fragen, danach kurze Auswertung.")
            rules.append("Schwierigkeit der Abfragen: \(quizDifficulty.label) – \(quizDifficulty.quizGuidance) Nennt der Nutzer eine andere Stufe, gilt seine.")
        }
        if names.contains("ask_user") {
            rules.append("Ist unklar, worum es geht (z. B. „dazu“ ohne vorherigen Inhalt), rate nicht: frag mit `ask_user` nach.")
        }
        if names.contains(where: { $0.hasPrefix("mcp_") }) {
            rules.append("Werkzeuge mit `mcp_` am Anfang kommen von Servern, die der Nutzer angeschlossen hat (Name in eckigen Klammern in der Beschreibung). Nutze sie, wenn ihre Beschreibung zur Frage passt.")
        }
        rules.append("Meldet ein Tool <TOOL_ERROR>, lies die Ursache, korrigiere die Argumente oder fahre ohne Tool fort. Erfinde nie ein Ergebnis oder eine Ausführung.")
        return "\n\n---\n**Tools:**\n" + rules.map { "- " + $0 }.joined(separator: "\n")
    }

    // MARK: - Tool per Name finden und ausführen

    func tool(named name: String) -> AppTool? {
        if name == legacyCodingTool.name {
            legacyCodingTool.isEnabled = fileToolsEnabled
            return legacyCodingTool
        }
        return allTools.first { $0.name == name }
    }

    // MARK: - App-seitiger Retry-Layer (Nutzer-Feature)

    /// Insgesamt 3 Versuche (1 original + 2 Wiederholungen), Backoff 1 s → 3 s mit Jitter.
    private static let maxToolAttempts = 3
    private static let retryDelays: [TimeInterval] = [1.0, 3.0]

    func execute(name: String, arguments: String, sessionID: String?) async -> ToolResult {
        guard let tool = tool(named: name), tool.isEnabled else {
            return .failure("Tool '\(name)' ist nicht verfügbar oder deaktiviert.")
        }
        // Ungültiges JSON kleiner Modelle (Python-Literale, Kommas am Ende, abgeschnitten …) reparieren.
        var arguments = arguments
        if !ToolArgumentRepair.isValid(arguments), let repaired = ToolArgumentRepair.repair(arguments) {
            AppLog.tools.info("Tool '\(name)': Argumente repariert")
            arguments = repaired
        }
        ResearchUsage.record(tool: name)
        var result = await tool.run(arguments: arguments, sessionID: sessionID)
        var attempt = 1

        // Nur VORÜBERGEHENDE Fehler (Rate-Limit, 5xx, Timeout, Verbindungsabbruch) wiederholt
        // die App hier automatisch mit Abstand – nicht vom Modell selbst, sondern serverseitig
        // mit Jitter, damit sich parallele Retries nicht gegenseitig verstärken. Fatale Fehler
        // (Argumentfehler, blockiertes Scheme) gehen unverzüglich zurück: Das Modell muss sie
        // selbst korrigieren, Wiederholen wäre nur Latenz.
        while result.isError,
              result.errorKind == .transient,
              attempt < Self.maxToolAttempts,
              !Task.isCancelled {
            let delay = Self.retryDelays[min(attempt - 1, Self.retryDelays.count - 1)]
            let jitter = Double.random(in: 0...0.5)
            AppLog.tools.info("Tool '\(name)' vorübergehend fehlgeschlagen – automatischer Retry \(attempt + 1)/\(Self.maxToolAttempts) in \(String(format: "%.1f", delay + jitter)) s")
            try? await Task.sleep(nanoseconds: UInt64((delay + jitter) * 1_000_000_000))
            guard !Task.isCancelled else { break }
            result = await tool.run(arguments: arguments, sessionID: sessionID)
            attempt += 1
        }

        // Letzter Versuch gescheitert: rein sachliche Rückmeldung an das Modell, ohne Verhaltensanweisung.
        // Ein „wiederhole nicht sofort“ würde kleine Modelle auch dann noch bremsen, wenn das Rate-Limit
        // längst vorbei ist.
        if result.isError, result.errorKind == .transient, attempt >= Self.maxToolAttempts {
            let exhausted = ToolResult(
                content: result.content
                    + "\n\n[Status: Die App hat diesen Aufruf automatisch \(attempt)-mal nach kurzer Wartezeit wiederholt, ohne Erfolg.]",
                isError: true,
                errorKind: .transient,
                source: result.source,
                artifacts: result.artifacts,
                includesCorrectionGuidance: false
            )
            return exhausted
        }
        return result
    }

    // MARK: - Persistenz (isEnabled pro Tool)

    func loadEnabledStates(from dict: [String: Bool]) {
        for tool in tools where !Self.fileTools.contains(tool.name) {
            if let enabled = dict[tool.name] { tool.isEnabled = enabled }
        }
        if let enabled = dict["run_file"] ?? dict[Self.fileToolsKey] { fileToolsEnabled = enabled }
    }

    func enabledStates() -> [String: Bool] {
        var states = Dictionary(uniqueKeysWithValues: tools.filter { !Self.fileTools.contains($0.name) }.map { ($0.name, $0.isEnabled) })
        states[Self.fileToolsKey] = fileToolsEnabled
        return states
    }
}
