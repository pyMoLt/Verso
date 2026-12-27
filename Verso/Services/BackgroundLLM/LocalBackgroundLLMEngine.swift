import Foundation
import llama
import os

/// Eine Nachricht an das Modell.
nonisolated struct LocalLLMMessage: Equatable, Sendable {
    var role: String
    var content: String
}

/// Hält höchstens ein kleines Sprachmodell im Speicher und beantwortet damit Nebenaufgaben, eine nach der anderen.
nonisolated final class LocalBackgroundLLMEngine: @unchecked Sendable {
    static let shared = LocalBackgroundLLMEngine()

    /// Alles, was das Modell betrifft, läuft nur auf dieser Warteschlange.
    private let queue = DispatchQueue(label: "verso.background-llm")
    private var loaded: (id: LocalBackgroundModelID, context: Int, model: LocalLLM)?
    /// Zählt Aufträge: Der geplante Entladevorgang gilt nur, wenn danach nichts mehr kam.
    private var generation = 0

    private init() {}

    var loadedModel: LocalBackgroundModelID? { queue.sync { loaded?.id } }

    /// Antwort des Modells. `wantsJSON`: Die Antwort endet mit dem ersten vollständigen JSON-Objekt und muss eines enthalten.
    func complete(_ id: LocalBackgroundModelID, messages: [LocalLLMMessage], maxTokens: Int, wantsJSON: Bool) async throws -> String {
        let energy = EnergyState.profile
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
                queue.async(qos: energy.qos, flags: .enforceQoS) { [self] in
                    generation += 1
                    defer { unloadLater(after: energy.backgroundIdleSeconds) }
                    continuation.resume(with: Result {
                        if cancelled.withLock({ $0 }) { throw CancellationError() }
                        let model = try model(id, energy)
                        return try model.answer(messages, emptyThought: id.needsEmptyThought, maxTokens: maxTokens, wantsJSON: wantsJSON) { cancelled.withLock { $0 } }
                    })
                }
            }
        } onCancel: { cancelled.withLock { $0 = true } }
    }

    private func model(_ id: LocalBackgroundModelID, _ energy: EffectiveEnergyProfile) throws -> LocalLLM {
        if let loaded, loaded.id == id, loaded.context == energy.backgroundContext {
            loaded.model.setThreads(energy.llamaThreads)
            return loaded.model
        }
        loaded = nil
        let model = try LocalLLM(file: id.url, context: energy.backgroundContext, threads: energy.llamaThreads)
        loaded = (id, energy.backgroundContext, model)
        return model
    }

    /// Wartet eine laufende Antwort ab und gibt dann den Speicher frei.
    func unload() async {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                generation += 1
                loaded = nil
                continuation.resume()
            }
        }
    }

    private func unloadLater(after seconds: Double) {
        // Bei knappem Speicher nicht auf den nächsten Auftrag warten.
        if PressureGate.isUnderPressure { loaded = nil; return }
        let current = generation
        queue.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, self.generation == current else { return }
            self.loaded = nil
        }
    }
}

/// Ein geladenes Sprachmodell (llama.cpp, Metal). Nicht threadsicher.
nonisolated final class LocalLLM {
    enum ModelError: LocalizedError {
        case cannotLoad, tooLong, cannotProcess, noAnswer

        var errorDescription: String? {
            switch self {
            case .cannotLoad: L("Das Modell lässt sich nicht laden. Lösche es und lade es neu.")
            case .tooLong: L("Der Auftrag ist zu lang für das Hintergrundmodell.")
            case .cannotProcess, .noAnswer: L("Das Hintergrundmodell hat keine brauchbare Antwort geliefert.")
            }
        }
    }

    private let model: OpaquePointer
    private let context: OpaquePointer
    private let batch: OpaquePointer
    private let vocab: OpaquePointer
    private let window: Int
    private static let batchTokens = 512

    init(file: URL, context window: Int, threads: Int) throws {
        _ = LlamaRerankModel.backend
        var modelParameters = llama_model_default_params()
        modelParameters.n_gpu_layers = 999
        guard let model = llama_model_load_from_file(file.path, modelParameters) else { throw ModelError.cannotLoad }
        var parameters = llama_context_default_params()
        parameters.n_ctx = UInt32(window)
        parameters.n_batch = UInt32(Self.batchTokens)
        parameters.n_ubatch = UInt32(Self.batchTokens)
        parameters.n_seq_max = 1
        parameters.n_threads = Int32(threads)
        parameters.n_threads_batch = Int32(threads)
        parameters.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_ENABLED
        parameters.offload_kqv = true
        guard let context = llama_init_from_model(model, parameters) else {
            llama_model_free(model)
            throw ModelError.cannotLoad
        }
        guard let batch = llama_batch_ext_init(context), let vocab = llama_model_get_vocab(model) else {
            llama_free(context)
            llama_model_free(model)
            throw ModelError.cannotLoad
        }
        self.model = model
        self.context = context
        self.batch = batch
        self.vocab = vocab
        self.window = window
    }

    deinit {
        llama_batch_ext_free(batch)
        llama_free(context)
        llama_model_free(model)
    }

    func setThreads(_ count: Int) { llama_set_n_threads(context, Int32(count), Int32(count)) }

    // MARK: Antworten

    func answer(_ messages: [LocalLLMMessage], emptyThought: Bool, maxTokens: Int, wantsJSON: Bool, isCancelled: () -> Bool) throws -> String {
        let limit = min(maxTokens, window / 2)
        let prompt = try fittingPrompt(messages, emptyThought: emptyThought, room: window - limit - 8)
        llama_memory_clear(llama_get_memory(context), true)
        var position = 0
        for start in stride(from: 0, to: prompt.count, by: Self.batchTokens) {
            if isCancelled() { throw CancellationError() }
            let part = prompt[start..<min(prompt.count, start + Self.batchTokens)]
            llama_batch_ext_clear(batch)
            for (index, token) in zip(part.indices, part) { try add(token, at: index, wantsOutput: index == prompt.count - 1) }
            try process()
            position = part.endIndex
        }

        let sampler = Self.sampler(greedy: wantsJSON)
        defer { llama_sampler_free(sampler) }
        var bytes: [UInt8] = []
        for _ in 0..<limit {
            if isCancelled() { throw CancellationError() }
            let token = llama_sampler_sample(sampler, context, -1)
            if llama_vocab_is_eog(vocab, token) { break }
            let piece = piece(token)
            bytes += piece
            // Ein Objekt im Gedankengang ist noch nicht die Antwort.
            if wantsJSON, piece.contains(UInt8(ascii: "}")),
               JSONText.firstObject(in: Self.withoutThoughts(String(decoding: bytes, as: UTF8.self))) != nil { break }
            llama_batch_ext_clear(batch)
            try add(token, at: position, wantsOutput: true)
            try process()
            position += 1
        }
        let text = Self.withoutThoughts(String(decoding: bytes, as: UTF8.self))
        guard wantsJSON else {
            guard !text.isEmpty else { throw ModelError.noAnswer }
            return text
        }
        guard let object = JSONText.firstObject(in: text) else { throw ModelError.noAnswer }
        return object
    }

    /// Für festes Format immer das wahrscheinlichste Wort, sonst mit wenig Streuung.
    private static func sampler(greedy: Bool) -> UnsafeMutablePointer<llama_sampler>? {
        let chain = llama_sampler_chain_init(llama_sampler_chain_default_params())
        if greedy {
            llama_sampler_chain_add(chain, llama_sampler_init_greedy())
        } else {
            llama_sampler_chain_add(chain, llama_sampler_init_top_p(0.9, 1))
            llama_sampler_chain_add(chain, llama_sampler_init_temp(0.2))
            llama_sampler_chain_add(chain, llama_sampler_init_dist(LLAMA_DEFAULT_SEED))
        }
        return chain
    }

    /// Gedankengänge gehören nicht zur Antwort, auch kein abgeschnittener.
    static func withoutThoughts(_ text: String) -> String {
        var text = text
        while let start = text.range(of: "<think>") {
            let end = text.range(of: "</think>", range: start.upperBound..<text.endIndex)?.upperBound ?? text.endIndex
            text.removeSubrange(start.lowerBound..<end)
        }
        return text.replacingOccurrences(of: "</think>", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Eingabe

    /// Der Prompt in Tokens. Passt er nicht, verlieren die längsten Nachrichten ihre Mitte: Der Auftrag steht am
    /// Anfang oder am Ende.
    private func fittingPrompt(_ messages: [LocalLLMMessage], emptyThought: Bool, room: Int) throws -> [llama_token] {
        var messages = messages.map { LocalLLMMessage(role: $0.role, content: ControlTokens.removed(from: $0.content)) }
        for _ in 0..<12 {
            let tokens = tokenize(prompt(messages, emptyThought: emptyThought))
            if tokens.count <= room { return tokens }
            guard let longest = messages.indices.max(by: { messages[$0].content.count < messages[$1].content.count }) else { break }
            let length = messages[longest].content.count
            let characters = messages.reduce(0) { $0 + $1.content.count }
            let surplus = Int(Double(characters) * Double(tokens.count - room) / Double(tokens.count)) + 40
            guard length > 400 else { break }
            messages[longest].content = Self.withoutMiddle(messages[longest].content, limit: max(300, length - surplus))
        }
        throw ModelError.tooLong
    }

    static func withoutMiddle(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(limit * 2 / 3)) + "\n…\n" + String(text.suffix(limit - limit * 2 / 3))
    }

    private func prompt(_ messages: [LocalLLMMessage], emptyThought: Bool) -> String {
        let thought = emptyThought ? "<think>\n\n</think>\n\n" : ""
        if let template = llama_model_chat_template(model, nil), let text = Self.applied(template, to: messages) { return text + thought }
        return messages.map { "<|im_start|>\($0.role)\n\($0.content)<|im_end|>\n" }.joined() + "<|im_start|>assistant\n" + thought
    }

    /// Die Vorlage aus der Modelldatei; `nil`, wenn llama.cpp sie nicht kennt.
    private static func applied(_ template: UnsafePointer<CChar>, to messages: [LocalLLMMessage]) -> String? {
        let copies = messages.map { (strdup($0.role), strdup($0.content)) }
        defer { copies.forEach { free($0.0); free($0.1) } }
        let chat = copies.map { llama_chat_message(role: $0.0, content: $0.1) }
        var buffer = [CChar](repeating: 0, count: messages.reduce(1_024) { $0 + 2 * ($1.content.utf8.count + $1.role.utf8.count) + 64 })
        let count = llama_chat_apply_template(template, chat, chat.count, true, &buffer, Int32(buffer.count))
        guard count > 0, count <= buffer.count else { return nil }
        return String(decoding: buffer.prefix(Int(count)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private func tokenize(_ text: String) -> [llama_token] {
        let bytes = Array(text.utf8CString)
        var result = [llama_token](repeating: 0, count: bytes.count + 8)
        let count = llama_tokenize(vocab, bytes, Int32(bytes.count - 1), &result, Int32(result.count), true, true)
        return Array(result.prefix(Int(max(0, count))))
    }

    private func piece(_ token: llama_token) -> [UInt8] {
        var buffer = [CChar](repeating: 0, count: 64)
        var count = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, false)
        if count < 0 {
            buffer = [CChar](repeating: 0, count: Int(-count))
            count = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, false)
        }
        return buffer.prefix(Int(max(0, count))).map { UInt8(bitPattern: $0) }
    }

    private func add(_ token: llama_token, at position: Int, wantsOutput: Bool) throws {
        let index = llama_batch_ext_add_token(batch, 0, token)
        guard index >= 0 else { throw ModelError.cannotProcess }
        var positions: [llama_pos] = [llama_pos(position), 0, 0, 0]
        _ = llama_batch_ext_set_pos(batch, index, &positions)
        _ = llama_batch_ext_set_output_logits(batch, index, wantsOutput)
    }

    private func process() throws {
        guard llama_process(context, LLAMA_PROCESS_TYPE_DECODE, batch) == 0 else { throw ModelError.cannotProcess }
    }
}

/// Findet JSON in freiem Text.
nonisolated enum JSONText {
    /// Das erste vollständige, lesbare JSON-Objekt; `nil`, wenn keines da ist. Ist das äußere noch offen, zählt keines
    /// der inneren: Sonst gälte bei einer Liste schon ihr erster Eintrag als ganze Antwort.
    static func firstObject(in text: String) -> String? {
        var rest = text[...]
        while let start = rest.firstIndex(of: "{"), let end = end(of: rest[start...]) {
            let candidate = String(rest[start...end])
            if (try? JSONSerialization.jsonObject(with: Data(candidate.utf8))) is [String: Any] { return candidate }
            rest = rest[rest.index(after: end)...]
        }
        return nil
    }

    private static func end(of text: Substring) -> String.Index? {
        var depth = 0, isInString = false, isEscaped = false
        for index in text.indices {
            let character = text[index]
            if isInString {
                if isEscaped { isEscaped = false } else if character == "\\" { isEscaped = true } else if character == "\"" { isInString = false }
                continue
            }
            switch character {
            case "\"": isInString = true
            case "{": depth += 1
            case "}":
                depth -= 1
                if depth == 0 { return index }
            default: break
            }
        }
        return nil
    }
}
