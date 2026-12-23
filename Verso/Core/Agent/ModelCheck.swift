import Foundation

/// „Modell prüfen“: drei kurze Anfragen zeigen, ob ein Modell mit Werkzeugen umgehen kann. Das Ergebnis
/// ist ein Vorschlag, umgestellt wird nur auf Knopfdruck.
nonisolated struct ModelCheck: Equatable, Sendable {
    /// Antwortet auf eine normale Frage ohne Werkzeug.
    var answersDirectly = false
    /// Ruft ein passendes Werkzeug mit gültigen Angaben auf.
    var callsTool = false
    /// Nutzt das Ergebnis in der Antwort.
    var usesResult = false
    var seconds = 0.0

    var recommendation: AnswerMode {
        if callsTool && usesResult && answersDirectly { return .agentic }
        return .guided
    }

    var summary: String {
        if recommendation == .agentic { return L("Dieses Modell kommt gut mit Werkzeugen zurecht. Empfehlung: Agentisch.") }
        if !callsTool { return L("Dieses Modell ruft Werkzeuge nicht zuverlässig auf. Empfehlung: Geführt.") }
        if !usesResult { return L("Dieses Modell ruft Werkzeuge auf, nutzt ihr Ergebnis aber nicht richtig. Empfehlung: Geführt.") }
        return L("Dieses Modell greift auch ohne Anlass zu Werkzeugen. Empfehlung: Geführt.")
    }

    private static let tool: [String: Any] = [
        "type": "function",
        "function": [
            "name": "word_lookup", "description": "Schlägt ein Wort im Wörterbuch des Nutzers nach und liefert die dort eingetragene Notiz.",
            "parameters": ["type": "object", "properties": ["word": ["type": "string"]], "required": ["word"]] as [String: Any],
        ] as [String: Any],
    ]

    /// Wirft, wenn der Server nicht antwortet. `complete` bekommt Nachrichten und Werkzeuge.
    static func run(ask: ([[String: Any]], [[String: Any]]) async throws -> (text: String, calls: [ToolCallInfo])) async throws -> ModelCheck {
        let start = Date()
        var check = ModelCheck()
        let system: [String: Any] = ["role": "system", "content": "Du bist ein Lernassistent. Nutze Werkzeuge nur, wenn sie nötig sind."]
        let plain = try await ask([system, ["role": "user", "content": "Was ist Wasser chemisch? Ein Satz."]], [tool])
        check.answersDirectly = plain.calls.isEmpty && plain.text.count > 10

        let request: [String: Any] = ["role": "user", "content": "Welche Notiz steht in meinem Wörterbuch bei „Quittung“?"]
        let second = try await ask([system, request], [tool])
        if let call = second.calls.first(where: { $0.name == "word_lookup" }), ToolArguments.string(ToolArguments.object(call.arguments), "word").lowercased().contains("quittung") {
            check.callsTool = true
            let id = call.id.isEmpty ? "call_1" : call.id
            let third = try await ask([system, request,
                                       ["role": "assistant", "content": "", "tool_calls": [["id": id, "type": "function", "function": ["name": call.name, "arguments": call.arguments]]]],
                                       ["role": "tool", "tool_call_id": id, "content": "Notiz: Bis Dienstag bei Frau Marder abgeben."]], [tool])
            check.usesResult = third.calls.isEmpty && third.text.contains("Marder")
        }
        check.seconds = Date().timeIntervalSince(start)
        return check
    }
}

extension ChatViewModel {
    /// Prüft das Modell eines Profils auf seinem Server.
    func checkModel(_ profile: EndpointProfile) async throws -> ModelCheck {
        let builder = ChatRequestBuilder(profile: profile)
        let format = ProviderAdapters.adapter(for: profile.provider).wireFormat
        return try await ModelCheck.run { messages, tools in
            let request = try builder.urlRequest(payload: builder.payload(messages: messages, purpose: .chat, stream: true, tools: tools, maxTokens: 1_500), stream: true)
            var text = "", calls: [ToolCallInfo] = []
            for try await event in LLMClient.stream(request, format: format) {
                switch event {
                case .content(let chunk): text += chunk
                case .toolCall(let info): Self.merge(info, into: &calls)
                default: break
                }
            }
            if calls.isEmpty { calls = ToolCallParser.inlineCalls(in: text) }
            return (text, calls)
        }
    }
}
