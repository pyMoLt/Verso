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
        /// Alle Texte stehen in einem Durchgang, die Vektoren an festen Marken ergeben die Werte (Jina v3).
        case listwise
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
    private let projector: ListwiseProjector?
    private let width: Int
    private let limits: Limits

    /// Texte je Durchgang und Threads: genug für die Auslastung der GPU, klein genug für wenig Speicher.
    struct Limits: Equatable, Sendable {
        var batchTokens = 4_096
        var sequences = 8
        var threads = 4

        init(batchTokens: Int = 4_096, sequences: Int = 8, threads: Int = 4) {
            (self.batchTokens, self.sequences, self.threads) = (batchTokens, sequences, threads)
        }

        init(_ energy: EffectiveEnergyProfile) {
            self.init(batchTokens: energy.rerankBatchTokens, sequences: energy.rerankMaxSequences, threads: energy.llamaThreads)
        }
    }

    private static let listwiseContext = 8_192
    private static let listwiseWindow = 8_128
    /// Mehr Texte je Durchgang verwässern den Vergleich.
    private static let listwiseDocuments = 20
    private static let maxDocumentTokens = 480
    private static let maxQueryTokens = 128

    static let backend: Void = {
        // Ohne diese Angabe hält Metal nach dem Entladen einen Thread am Leben, der dauernd aufwacht.
        setenv("GGML_METAL_NO_RESIDENCY", "1", 1)
        llama_log_set({ _, _, _ in }, nil)
        llama_backend_init()
    }()

    init(file: URL, scoring: Scoring, limits: Limits = Limits()) throws {
        _ = Self.backend
        self.scoring = scoring
        self.limits = limits
        let isListwise = scoring == .listwise
        var modelParameters = llama_model_default_params()
        modelParameters.n_gpu_layers = 999
        guard let model = llama_model_load_from_file(file.path, modelParameters) else { throw ModelError.cannotLoad }
        var parameters = llama_context_default_params()
        let tokens = UInt32(isListwise ? Self.listwiseContext : limits.batchTokens)
        parameters.n_ctx = tokens
        parameters.n_batch = tokens
        // Ein langer Prompt darf in Teilen durch die GPU, ein Bündel kurzer Texte muss am Stück hinein.
        parameters.n_ubatch = isListwise ? 1_024 : tokens
        parameters.n_seq_max = isListwise ? 1 : UInt32(limits.sequences)
        parameters.n_threads = Int32(limits.threads)
        parameters.n_threads_batch = Int32(limits.threads)
        parameters.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_ENABLED
        parameters.offload_kqv = true
        parameters.kv_unified = true
        parameters.embeddings = true
        parameters.pooling_type = switch scoring {
        case .listwise: LLAMA_POOLING_TYPE_NONE
        case .linearHead: LLAMA_POOLING_TYPE_MEAN
        case .logit, .probability: LLAMA_POOLING_TYPE_RANK
        }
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
        projector = isListwise ? try? ListwiseProjector(file: file.deletingLastPathComponent().appendingPathComponent("projector.safetensors")) : nil
        // Ab hier räumt `deinit` auf.
        if scoring == .linearHead, head?.weights.count != width { throw ModelError.cannotLoad }
        if isListwise, projector?.inputWidth != width { throw ModelError.cannotLoad }
    }

    deinit {
        llama_batch_ext_free(batch)
        llama_free(context)
        llama_model_free(model)
    }

    /// Werte von 0 bis 1 in der Reihenfolge der Texte. `rest`: Pause nach so viel Rechenzeit (Sekunden).
    func scores(query: String, documents: [String], deadline: Date, rest: (Double) -> Double = { _ in 0 }) throws -> [Double] {
        guard !documents.isEmpty else { return [] }
        if let projector { return try listwiseScores(query: query, documents: documents, projector: projector, deadline: deadline, rest: rest) }
        // Nach Länge sortiert füllen sich die Durchgänge gleichmäßig.
        let inputs = documents.enumerated().map { (index: $0.offset, tokens: tokens(query: query, document: $0.element)) }
            .sorted { $0.tokens.count < $1.tokens.count }
        var result = [Double](repeating: 0, count: documents.count)
        var start = 0
        while start < inputs.count {
            try Task.checkCancellation()
            guard Date() < deadline else { throw ModelError.tooSlow }
            let began = Date()
            reset()
            var end = start, used = 0
            while end < inputs.count, end - start < limits.sequences, used + inputs[end].tokens.count <= limits.batchTokens {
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
                case .logit, .listwise: Self.sigmoid(Double(output[0]))
                }
            }
            start = end
            if start < inputs.count { Self.pause(since: began, deadline: deadline, rest: rest) }
        }
        return result
    }

    /// Alle Texte und die Frage in einem Prompt; passen nicht alle hinein, folgt ein weiterer Durchgang.
    private func listwiseScores(query: String, documents: [String], projector: ListwiseProjector, deadline: Date, rest: (Double) -> Double) throws -> [Double] {
        let question = String(query.prefix(Self.maxQueryTokens * 4))
        let texts = documents.map { detokenizedPrefix(of: String($0.prefix(Self.maxDocumentTokens * 4))) }
        guard let documentMark = tokenize(ListwisePrompt.documentMark, special: true).first,
              let queryMark = tokenize(ListwisePrompt.queryMark, special: true).first else { throw ModelError.cannotProcess }
        func prompt(_ range: Range<Int>) -> [llama_token] { tokenize(ListwisePrompt.build(query: question, documents: Array(texts[range])), special: true) }

        var result: [Double] = []
        while result.count < texts.count {
            try Task.checkCancellation()
            guard Date() < deadline else { throw ModelError.tooSlow }
            let began = Date(), start = result.count
            var end = min(texts.count, start + Self.listwiseDocuments)
            var tokens = prompt(start..<end)
            while tokens.count > Self.listwiseWindow, end - start > 1 {
                end = start + max(1, min(end - start - 1, (end - start) * Self.listwiseWindow / tokens.count))
                tokens = prompt(start..<end)
            }
            let marks = tokens.indices.filter { tokens[$0] == documentMark }
            guard tokens.count <= Self.listwiseContext, marks.count == end - start, let queryPosition = tokens.lastIndex(of: queryMark) else { throw ModelError.cannotProcess }
            reset()
            try add(tokens, sequence: 0) { $0 == queryPosition || tokens[$0] == documentMark }
            try process()
            func vector(_ position: Int) throws -> [Float] {
                guard let output = llama_get_embeddings_ith(context, Int32(position)) else { throw ModelError.cannotProcess }
                return Array(UnsafeBufferPointer(start: output, count: width))
            }
            result += projector.scores(query: try vector(queryPosition), documents: try marks.map(vector))
            if result.count < texts.count { Self.pause(since: began, deadline: deadline, rest: rest) }
        }
        return result
    }

    /// Pause im Sparmodus, solange danach noch genug Zeit für den nächsten Durchgang bleibt.
    private static func pause(since began: Date, deadline: Date, rest: (Double) -> Double) {
        let worked = Date().timeIntervalSince(began), pause = rest(worked)
        guard pause > 0, Date().addingTimeInterval(pause + 2 * worked) < deadline else { return }
        Thread.sleep(forTimeInterval: pause)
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

    private func add(_ tokens: [llama_token], sequence: Int32, wantsOutput: (Int) -> Bool = { _ in true }) throws {
        for (position, token) in tokens.enumerated() {
            let index = llama_batch_ext_add_token(batch, sequence, token)
            guard index >= 0 else { throw ModelError.cannotProcess }
            var positions: [llama_pos] = [llama_pos(position), 0, 0, 0]
            _ = llama_batch_ext_set_pos(batch, index, &positions)
            _ = llama_batch_ext_set_output_embd(batch, index, wantsOutput(position))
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
