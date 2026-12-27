import Foundation

/// Baut jeden Chat-Request der App an einer Stelle: Modellwahl, Sampling-Parameter, Tools,
/// Thinking-Steuerung, Provider-Übersetzung, Header und Timeout.
nonisolated struct ChatRequestBuilder {

    enum Purpose {
        /// Sichtbare Chat-Antwort: alle Profil-Parameter und Tools.
        case chat
        /// Eigenständige Mini-UI (Inline-Erklärung): Hauptmodell, keine Tools. Denken laut Einstellung.
        case inline(thinking: ThinkingMode)
        /// Schritt eines geführten Ablaufs (Code, Quizfrage …): Einstellungen des Modells wie im Chat, ohne Tools.
        case step
        /// Hintergrund-Job (Titel, Bildbeschreibung, Quiz, Zusammenfassung).
        case background(useBackgroundModel: Bool, disableThinking: Bool)
    }

    let profile: EndpointProfile
    static let ollamaDefaultContext = 16_384

    /// Modell für einen Zweck. Ein leeres Hintergrundmodell bedeutet „Hauptmodell nutzen“ –
    /// dann wird kein zweites Modell geladen.
    func model(for purpose: Purpose) -> String {
        if case .background(let useBackgroundModel, _) = purpose, useBackgroundModel {
            let trimmed = profile.backgroundJobModel.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return profile.model
    }

    func payload(messages: [[String: Any]], purpose: Purpose, stream: Bool,
                 tools: [[String: Any]] = [], maxTokens: Int? = nil,
                 jsonSchema: (name: String, schema: [String: Any])? = nil,
                 defaultThinking: ThinkingMode? = nil) -> [String: Any] {
        var payload: [String: Any] = [
            "model": model(for: purpose),
            "messages": messages,
            "stream": stream,
        ]
        if stream {
            // Ohne dieses Flag liefert kein OpenAI-kompatibler Server das usage-Objekt im
            // letzten Chunk (Tok/s-Metriken). Unbekannte Felder ignorieren alle Server.
            payload["stream_options"] = ["include_usage": true]
        }

        // Eine Regel für jeden Zweck: Nur was der Nutzer eingestellt hat, geht mit. Alles andere entscheidet
        // der Server. Einstellungen des Modells (Reiter „Modelle“) haben Vorrang vor dem Profil.
        let modelSettings = ModelSettingsRegistry.shared.settings(for: model(for: purpose))
        let sendsOwnValues = !profile.serverDefaultsOnly
        if sendsOwnValues {
            let params = profile.params
            if let t = modelSettings.temperature ?? params.temperature { payload["temperature"] = t }
            if let p = modelSettings.topP ?? params.topP { payload["top_p"] = p }
            if let k = modelSettings.topK ?? params.topK { payload["top_k"] = k }
            if let m = modelSettings.maxTokens ?? params.maxTokens { payload["max_tokens"] = m }
            if let mp = modelSettings.minP { payload["min_p"] = mp }
            if let rp = modelSettings.repetitionPenalty { payload["repetition_penalty"] = rp }
            if let pp = modelSettings.presencePenalty ?? params.presencePenalty { payload["presence_penalty"] = pp }
            if let fp = params.frequencyPenalty { payload["frequency_penalty"] = fp }
            if let seed = params.seed { payload["seed"] = seed }
            if let stop = params.stop, !stop.isEmpty { payload["stop"] = stop }
            if let maxTokens { payload["max_tokens"] = maxTokens }
        }
        switch purpose {
        case .chat, .step:
            if !tools.isEmpty {
                payload["tools"] = tools
                payload["tool_choice"] = "auto"
            }
        case .inline, .background: break
        }
        if let jsonSchema {
            // Strukturierte Ausgabe (oMLX, LM Studio, OpenAI): erzwingt gültiges JSON statt
            // nachträglicher Reparatur der Modellantwort.
            payload["response_format"] = ["type": "json_schema",
                                          "json_schema": ["name": jsonSchema.name, "strict": true, "schema": jsonSchema.schema]]
        }
        let adapter = ProviderAdapters.adapter(for: profile.provider)
        guard sendsOwnValues else { return withPowerLimit(adapter.adapt(payload: payload)) }

        // Ollama nimmt sonst ein kleines Standardfenster und schneidet lange Anfragen vorn stillschweigend ab.
        if profile.provider == .ollama {
            payload["num_ctx"] = modelSettings.contextWindow ?? profile.contextSizeOverride ?? Self.ollamaDefaultContext
        }

        var settings = modelSettings
        switch purpose {
        case .chat, .step:
            settings.thinking = settings.thinking ?? defaultThinking
        case .inline(let thinking):
            if thinking != .serverDefault { settings.thinking = thinking }
        case .background(_, let disableThinking):
            if disableThinking { settings.thinking = .off }
        }
        payload = adapter.adapt(payload: Self.applyModelSettings(settings, to: payload))
        // Freie Felder gehen unverändert an den Server, auch wenn der Adapter ein gleichnamiges Feld entfernt.
        for (key, value) in settings.extraParameters {
            let name = key.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !Self.reservedKeys.contains(name) else { continue }
            payload[name] = ModelSettings.jsonValue(value)
        }
        return withPowerLimit(payload)
    }

    /// Leistungslimit der GPU für oMLX auf diesem Mac (Einstellungen → Leistung & Energie). Es schützt die
    /// Hardware und ist kein Modellwert, gilt also auch bei „Nur Server-Standard“. Ein eigener Parameter
    /// gleichen Namens hat Vorrang.
    private func withPowerLimit(_ payload: [String: Any]) -> [String: Any] {
        guard profile.isLocalOMLX, payload["gpu_power_limit_w"] == nil, let watts = EnergyState.omlxWatts, watts >= 5 else { return payload }
        var payload = payload
        payload["gpu_power_limit_w"] = min(1_000, watts)
        return payload
    }

    /// Felder, die Verso selbst füllt; freie Parameter überschreiben sie nicht.
    static let reservedKeys: Set<String> = ["model", "messages", "stream", "tools"]

    /// Ohne diese Felder ist eine Anfrage nicht vollständig. Alles andere ist ein Wunsch an den Server.
    private static let requiredKeys: Set<String> = ["model", "messages", "stream", "tools", "tool_choice", "response_format", "format"]

    /// Dieselbe Anfrage nur mit den nötigen Feldern, samt den Namen der weggelassenen.
    /// `nil`, wenn es nichts wegzulassen gibt.
    static func withoutOptionalParameters(_ request: URLRequest) -> (request: URLRequest, dropped: [String])? {
        guard let body = request.httpBody,
              var payload = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return nil }
        let dropped = payload.keys.filter { !requiredKeys.contains($0) }.sorted()
        guard !dropped.isEmpty else { return nil }
        dropped.forEach { payload[$0] = nil }
        guard let reduced = try? serialize(payload) else { return nil }
        var request = request
        request.httpBody = reduced
        return (request, dropped)
    }

    /// Denken, Denkstärke und Schalter der Chat-Vorlage aus den Modell-Einstellungen.
    /// `chat_template_kwargs` werden zusammengeführt (enable_thinking, preserve_thinking,
    /// verification, eigene Schalter); `reasoning_effort` reicht oMLX an die Vorlage weiter.
    static func applyModelSettings(_ settings: ModelSettings, to payload: [String: Any]) -> [String: Any] {
        var p = applyThinking(settings.thinking ?? .serverDefault, budget: settings.thinkingBudget, to: payload)
        if settings.thinking != .off, let effort = settings.reasoningEffort, !effort.isEmpty { p["reasoning_effort"] = effort }
        var kwargs = p["chat_template_kwargs"] as? [String: Any] ?? [:]
        if let preserve = settings.preserveThinking { kwargs["preserve_thinking"] = preserve }
        if settings.verification == true { kwargs["verification"] = true }
        for (key, value) in settings.templateKwargs where !key.trimmingCharacters(in: .whitespaces).isEmpty {
            kwargs[key.trimmingCharacters(in: .whitespaces)] = ModelSettings.jsonValue(value)
        }
        if !kwargs.isEmpty { p["chat_template_kwargs"] = kwargs }
        return p
    }

    /// Setzt die Thinking-Steuerung. `chat_template_kwargs.enable_thinking` verstehen oMLX,
    /// LM Studio, llama.cpp und vLLM; `think` ist Ollamas Feld (andere Adapter entfernen es);
    /// `thinking_budget` begrenzt die Denk-Tokens bei oMLX.
    static func applyThinking(_ mode: ThinkingMode, budget: Int?, to payload: [String: Any]) -> [String: Any] {
        var p = payload
        switch mode {
        case .serverDefault:
            break
        case .off:
            p = EndpointManager.disableThinkingModifiers(p)
        case .on:
            p["chat_template_kwargs"] = ["enable_thinking": true]
            p["think"] = true
            if let budget, budget > 0 { p["thinking_budget"] = budget }
        }
        return p
    }

    /// Fertiger URLRequest. Nicht-streamende Requests bekommen den doppelten Leerlauf-Timeout,
    /// weil bis zur fertigen Antwort keine Bytes fließen.
    func urlRequest(payload: [String: Any], stream: Bool) throws -> URLRequest {
        guard let url = EndpointManager.chatCompletionsURL(for: profile) else {
            throw EndpointManager.EndpointError.invalidURL
        }
        let timeout = stream ? profile.effectiveRequestTimeout : profile.effectiveRequestTimeout * 2
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if stream { request.setValue("text/event-stream", forHTTPHeaderField: "Accept") }
        EndpointManager.authHeaders(for: profile).forEach { request.setValue($1, forHTTPHeaderField: $0) }
        // Sortierte Schlüssel: Swift-Dictionaries haben je Prozessstart eine zufällige Reihenfolge, und
        // die Chat-Vorlage rendert die Tool-Schemas in genau dieser Reihenfolge. Sortiert bleibt der
        // Prefix-Cache des Servers auch nach einem Neustart der App gültig.
        request.httpBody = try Self.serialize(payload)
        return request
    }

    /// Deterministisches JSON für Requests (gleicher Inhalt → gleiche Bytes).
    static func serialize(_ payload: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
    }
}
