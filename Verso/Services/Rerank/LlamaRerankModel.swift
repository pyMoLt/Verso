import Accelerate
import Foundation
import llama

/// Ein geladener Reranker: bewertet mit llama.cpp (Metal), wie gut Texte zu einer Frage passen.
/// Nicht threadsicher; `LocalRerankerEngine` sorgt dafür, dass immer nur ein Aufruf läuft.
nonisolated final class LlamaRerankModel {
    /// Wie ein Modell zu seinem Wert kommt.
    enum Scoring: Sendable, Equatable {
        /// llama.cpp liefert den Wert als Logit (Cross-Encoder).
        case logit
        /// llama.cpp liefert die Wahrscheinlichkeit für „passt“ (Qwen3).
        case probability
        /// Mittelwert der Token-Vektoren mal Gewichte aus der Modelldatei (Nemotron).
        case linearHead
    }

    enum ModelError: LocalizedError {
        case cannotLoad
        case cannotProcess
        case tooSlow

        var errorDescription: String? {
            switch self {
            case .cannotLoad: L("Das Modell lässt sich nicht laden. Lösche es und lade es neu.")
            case .cannotProcess: L("Der Reranker konnte die Texte nicht bewerten.")
            case .tooSlow: L("Der Reranker war zu langsam.")
            }
        }
    }

    private let scoring: Scoring
    private let model: OpaquePointer
    private let context: OpaquePointer
    private let batch: OpaquePointer
    private let vocab: OpaquePointer
    private let template: String?
    private let head: LinearHead?
    private let width: Int

    /// Texte je Durchgang: genug für die Auslastung der GPU, klein genug für wenig Speicher.
    private static let maxBatchTokens = 4_096
    private static let maxSequences = 8
    private static let maxDocumentTokens = 480
    private static let maxQueryTokens = 128

    private static let backend: Void = {
        // Ohne diese Angabe hält Metal nach dem Entladen einen Thread am Leben, der dauernd aufwacht.
        setenv("GGML_METAL_NO_RESIDENCY", "1", 1)
        llama_log_set({ _, _, _ in }, nil)
        llama_backend_init()
    }()

    init(file: URL, scoring: Scoring) throws {
        _ = Self.backend
        self.scoring = scoring
        var modelParameters = llama_model_default_params()
        modelParameters.n_gpu_layers = 999
        guard let model = llama_model_load_from_file(file.path, modelParameters) else { throw ModelError.cannotLoad }
        var parameters = llama_context_default_params()
        let tokens = UInt32(Self.maxBatchTokens)
        parameters.n_ctx = tokens
        parameters.n_batch = tokens
        parameters.n_ubatch = tokens
        parameters.n_seq_max = UInt32(Self.maxSequences)
        parameters.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_ENABLED
        parameters.offload_kqv = true
        parameters.kv_unified = true
        parameters.embeddings = true
        parameters.pooling_type = scoring == .linearHead ? LLAMA_POOLING_TYPE_MEAN : LLAMA_POOLING_TYPE_RANK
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
        width = Int(llama_model_n_embd(model))
        template = llama_model_chat_template(model, "rerank").map { String(cString: $0) }
        head = scoring == .linearHead ? LinearHead(modelFile: file) : nil
        // Ab hier räumt `deinit` auf.
        if scoring == .linearHead, head?.weights.count != width { throw ModelError.cannotLoad }
    }

    deinit {
        llama_batch_ext_free(batch)
        llama_free(context)
        llama_model_free(model)
    }

    /// Werte von 0 bis 1 in der Reihenfolge der Texte.
    func scores(query: String, documents: [String], deadline: Date) throws -> [Double] {
        guard !documents.isEmpty else { return [] }
        // Nach Länge sortiert füllen sich die Durchgänge gleichmäßig.
        let inputs = documents.enumerated().map { (index: $0.offset, tokens: tokens(query: query, document: $0.element)) }
            .sorted { $0.tokens.count < $1.tokens.count }
        var result = [Double](repeating: 0, count: documents.count)
        var start = 0
        while start < inputs.count {
            try Task.checkCancellation()
            guard Date() < deadline else { throw ModelError.tooSlow }
            reset()
            var end = start, used = 0
            while end < inputs.count, end - start < Self.maxSequences, used + inputs[end].tokens.count <= Self.maxBatchTokens {
                try add(inputs[end].tokens, sequence: Int32(end - start))
                used += inputs[end].tokens.count
                end += 1
            }
            guard end > start else { throw ModelError.cannotProcess }
            try process()
            for position in start..<end {
                guard let output = llama_get_embeddings_seq(context, Int32(position - start)) else { throw ModelError.cannotProcess }
                result[inputs[position].index] = switch scoring {
                case .probability: min(1, max(0, Double(output[0])))
                case .linearHead: Self.sigmoid(head?.logit(UnsafeBufferPointer(start: output, count: width)) ?? 0)
                case .logit: Self.sigmoid(Double(output[0]))
                }
            }
            start = end
        }
        return result
    }

    // MARK: Eingabe

    private func tokens(query: String, document: String) -> [llama_token] {
        let text = String(document.prefix(Self.maxDocumentTokens * 4))
        if scoring == .linearHead {
            // Klammern entschärfen, damit Text nie zu Steuerzeichen wird (Vorgabe der Modellkarte).
            func safe(_ s: String) -> String {
                s.replacingOccurrences(of: "[", with: "[\u{200C}").replacingOccurrences(of: "<", with: "<\u{200C}")
            }
            return Array(tokenize("query: \(safe(query))\n\npassage: \(safe(text))", special: true, addSpecial: true).prefix(Self.maxDocumentTokens + Self.maxQueryTokens))
        }
        if let template {
            let clipped = detokenizedPrefix(of: text)
            return tokenize(template.replacingOccurrences(of: "{query}", with: query).replacingOccurrences(of: "{document}", with: clipped), special: true)
        }
        var end = llama_vocab_eos(vocab)
        if end == -1 { end = llama_vocab_sep(vocab) }
        var result: [llama_token] = llama_vocab_get_add_bos(vocab) ? [llama_vocab_bos(vocab)] : []
        result += tokenize(query, special: false).prefix(Self.maxQueryTokens)
        if llama_vocab_get_add_eos(vocab) { result.append(end) }
        if llama_vocab_get_add_sep(vocab) { result.append(llama_vocab_sep(vocab)) }
        result += tokenize(text, special: false).prefix(Self.maxDocumentTokens)
        if llama_vocab_get_add_eos(vocab) { result.append(end) }
        return result
    }

    /// Kürzt nach Tokens, ohne die Vorlage um den Text herum abzuschneiden.
    private func detokenizedPrefix(of text: String) -> String {
        let count = tokenize(text, special: false).count
        guard count > Self.maxDocumentTokens else { return text }
        return String(text.prefix(text.count * Self.maxDocumentTokens / count))
    }

    private func tokenize(_ text: String, special: Bool, addSpecial: Bool = false) -> [llama_token] {
        let bytes = Array(text.utf8CString)
        var result = [llama_token](repeating: 0, count: bytes.count + 8)
        let count = llama_tokenize(vocab, bytes, Int32(bytes.count - 1), &result, Int32(result.count), addSpecial, special)
        return Array(result.prefix(Int(max(0, count))))
    }

    private func reset() {
        llama_memory_clear(llama_get_memory(context), true)
        llama_batch_ext_clear(batch)
    }

    private func add(_ tokens: [llama_token], sequence: Int32) throws {
        for (position, token) in tokens.enumerated() {
            let index = llama_batch_ext_add_token(batch, sequence, token)
            guard index >= 0 else { throw ModelError.cannotProcess }
            var positions: [llama_pos] = [llama_pos(position), 0, 0, 0]
            _ = llama_batch_ext_set_pos(batch, index, &positions)
            _ = llama_batch_ext_set_output_embd(batch, index, true)
        }
    }

    private func process() throws {
        guard llama_process(context, LLAMA_PROCESS_TYPE_DECODE, batch) == 0 else { throw ModelError.cannotProcess }
    }

    private static func sigmoid(_ x: Double) -> Double { 1 / (1 + exp(-x)) }
}

/// Letzter Rechenschritt für Modelle, bei denen llama.cpp nur Vektoren liefert: Gewichte und Versatz
/// stehen in den Metadaten der Modelldatei.
nonisolated private struct LinearHead {
    let weights: [Float]
    let bias: Float

    init?(modelFile: URL) {
        guard let file = gguf_init_from_file(modelFile.path, gguf_init_params(no_alloc: true, ctx: nil)) else { return nil }
        defer { gguf_free(file) }
        func floats(_ key: String) -> [Float]? {
            let id = gguf_find_key(file, key)
            guard id >= 0 else { return nil }
            if gguf_get_kv_type(file, id) == GGUF_TYPE_FLOAT32 { return [gguf_get_val_f32(file, id)] }
            guard gguf_get_kv_type(file, id) == GGUF_TYPE_ARRAY, gguf_get_arr_type(file, id) == GGUF_TYPE_FLOAT32,
                  let data = gguf_get_arr_data(file, id) else { return nil }
            return Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: gguf_get_arr_n(file, id)))
        }
        guard let weights = floats("lscout.rerank.head"), let bias = floats("lscout.rerank.bias")?.first else { return nil }
        self.weights = weights
        self.bias = bias
    }

    func logit(_ vector: UnsafeBufferPointer<Float>) -> Double { Double(vDSP.dot(vector, weights) + bias) }
}
