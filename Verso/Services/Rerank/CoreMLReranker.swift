import CoreML
import Foundation
import Tokenizers

/// Ein Reranker als Core-ML-Modell auf der Neural Engine: Die GPU bleibt frei, der Verbrauch ist gering.
/// `LocalRerankerEngine` hält höchstens einen im Speicher.
nonisolated final class CoreMLRerankModel: @unchecked Sendable {
    private let id: LocalRerankerID
    private let modelURL: URL
    private let tokenizer: any Tokenizer
    private let lock = NSLock()
    /// Geladene Fassungen je Eingabelänge.
    private var loaded: [Int: MLModel] = [:]

    init(_ id: LocalRerankerID) async throws {
        guard let folder = id.folder, id.isInstalled else { throw LlamaRerankModel.ModelError.cannotLoad }
        self.id = id
        modelURL = folder.appendingPathComponent(Self.compiledName(id))
        do { tokenizer = try await AutoTokenizer.from(modelFolder: folder, strict: false) }
        catch { throw LlamaRerankModel.ModelError.cannotLoad }
    }

    // MARK: Bewerten

    /// Werte von 0 bis 1 in der Reihenfolge der Texte; bis zu `concurrency` Texte rechnen gleichzeitig.
    func scores(query: String, documents: [String], concurrency: Int, priority: TaskPriority, deadline: Date) async throws -> [Double] {
        guard !documents.isEmpty else { return [] }
        let inputs = documents.map { tokens(query: query, document: $0) }
        for length in Set(inputs.map { length(for: $0.count) }).sorted() { _ = try await model(length) }
        var result = [Double](repeating: 0, count: documents.count)
        try await withThrowingTaskGroup(of: (Int, Double).self) { group in
            var next = 0
            func enqueue() {
                guard next < inputs.count else { return }
                let index = next
                next += 1
                group.addTask(priority: priority) { (index, try await self.score(inputs[index])) }
            }
            for _ in 0..<max(1, min(concurrency, inputs.count)) { enqueue() }
            for try await (index, value) in group {
                guard Date() < deadline else { throw LlamaRerankModel.ModelError.tooSlow }
                result[index] = value
                enqueue()
            }
        }
        return result
    }

    private func score(_ tokens: [Int]) async throws -> Double {
        let length = length(for: tokens.count)
        let model = try await model(length)
        let input = try features(tokens, length: length)
        let output = try await model.prediction(from: input, options: MLPredictionOptions())
        guard let values = output.featureNames.lazy.compactMap({ output.featureValue(for: $0)?.multiArrayValue }).first else { throw LlamaRerankModel.ModelError.cannotProcess }
        // Qwen3 liefert „nein“ und „ja“, BGE einen einzelnen Wert.
        let logit = id == .qwen3CoreML && values.count >= 2 ? values[1].doubleValue - values[0].doubleValue : values[0].doubleValue
        guard logit.isFinite else { throw LlamaRerankModel.ModelError.cannotProcess }
        return 1 / (1 + exp(-logit))
    }

    private func features(_ tokens: [Int], length: Int) throws -> MLFeatureProvider {
        let used = min(tokens.count, length)
        // Qwen3 liest die Antwort an der letzten Stelle ab: Dort füllt der Leerraum von links auf.
        let offset = id == .qwen3CoreML ? length - used : 0
        let shape = [1, NSNumber(value: length)]
        let ids = try MLMultiArray(shape: shape, dataType: .int32)
        ids.withUnsafeMutableBufferPointer(ofType: Int32.self) { buffer, _ in
            buffer.update(repeating: id == .qwen3CoreML ? Self.qwenPadding : Self.bgePadding)
            for index in 0..<used { buffer[offset + index] = Int32(tokens[index]) }
        }
        if id == .qwen3CoreML {
            let mask = try MLMultiArray(shape: shape, dataType: .float16)
            mask.withUnsafeMutableBufferPointer(ofType: Float16.self) { buffer, _ in
                for index in 0..<length { buffer[index] = index < offset ? 0 : 1 }
            }
            return try MLDictionaryFeatureProvider(dictionary: ["input_ids": ids, "mask": mask])
        }
        let mask = try MLMultiArray(shape: shape, dataType: .int32)
        mask.withUnsafeMutableBufferPointer(ofType: Int32.self) { buffer, _ in
            for index in 0..<length { buffer[index] = index < used ? 1 : 0 }
        }
        return try MLDictionaryFeatureProvider(dictionary: ["input_ids": ids, "attention_mask": mask])
    }

    // MARK: Eingabe

    private static let bgePadding: Int32 = 1
    private static let qwenPadding: Int32 = 151_643
    private static let maxQueryTokens = 128

    /// Eingabelängen, für die das Modell eine eigene Fassung mitbringt. Kurze Texte rechnen in kurzen schneller.
    static func lengths(_ id: LocalRerankerID) -> [Int] {
        id == .qwen3CoreML ? [128, 160, 192, 224, 256, 320, 384, 512, 768] : [512]
    }

    /// Die kleinste Fassung, in die der Text passt.
    static func length(_ id: LocalRerankerID, for count: Int) -> Int {
        let all = lengths(id)
        return all.first { $0 >= count } ?? all[all.count - 1]
    }

    private func length(for count: Int) -> Int { Self.length(id, for: count) }

    private func tokens(query: String, document: String) -> [Int] {
        func encode(_ text: String) -> [Int] { tokenizer.encode(text: text, addSpecialTokens: false) }
        guard id == .qwen3CoreML else {
            // Frage und Text als Paar: <s> Frage </s></s> Text </s>
            let question = encode(query).prefix(Self.maxQueryTokens)
            let text = encode(String(document.prefix(2_400))).prefix(512 - question.count - 4)
            return [0] + question + [2, 2] + text + [2]
        }
        let question = tokenizer.decode(tokens: Array(encode(query).prefix(Self.maxQueryTokens)))
        let before = encode(Self.qwenBefore + "<Instruct>: \(Self.qwenInstruction)\n<Query>: \(question)\n<Document>: ")
        let after = encode(Self.qwenAfter)
        return before + encode(String(document.prefix(3_000))).prefix(768 - before.count - after.count) + after
    }

    private static let qwenInstruction = "Given a web search query, retrieve relevant passages that answer the query"
    private static let qwenBefore = "<|im_start|>system\nJudge whether the Document meets the requirements based on the Query and the Instruct provided. Note that the answer can only be \"yes\" or \"no\".<|im_end|>\n<|im_start|>user\n"
    private static let qwenAfter = "<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n"

    // MARK: Modell laden

    private func model(_ length: Int) async throws -> MLModel {
        if let known = lock.withLock({ loaded[length] }) { return known }
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuAndNeuralEngine
        if id == .qwen3CoreML { configuration.functionName = "L\(length)" }
        guard let model = try? await MLModel.load(contentsOf: modelURL, configuration: configuration) else { throw LlamaRerankModel.ModelError.cannotLoad }
        return lock.withLock {
            if let known = loaded[length] { return known }
            loaded[length] = model
            return model
        }
    }

    private static func compiledName(_ id: LocalRerankerID) -> String { id == .qwen3CoreML ? "Qwen3Reranker.mlmodelc" : "reranker.mlmodelc" }

    // MARK: Einrichten beim Laden

    /// Übersetzt ein `.mlpackage` einmal für diesen Mac und wirft das Paket danach weg (es wäre doppelt so groß).
    static func compileIfNeeded(in folder: URL) async throws {
        let package = folder.appendingPathComponent("reranker.mlpackage")
        if FileManager.default.fileExists(atPath: package.path) {
            let compiled = try await MLModel.compileModel(at: package)
            try FileManager.default.moveItem(at: compiled, to: folder.appendingPathComponent("reranker.mlmodelc"))
            try FileManager.default.removeItem(at: package)
        }
        // Dem Modell liegt nur `tokenizer.json` bei; welche Art Tokenizer das ist, steht in dieser Datei.
        let configuration = folder.appendingPathComponent("tokenizer_config.json")
        if !FileManager.default.fileExists(atPath: configuration.path) {
            try Data(#"{"tokenizer_class":"Qwen2Tokenizer","eos_token":"<|endoftext|>","pad_token":"<|endoftext|>"}"#.utf8).write(to: configuration)
        }
    }

    /// Lädt jede Fassung einmal. macOS merkt sich die Einrichtung für die Neural Engine.
    static func prepareNeuralEngine(_ id: LocalRerankerID) async throws {
        let model = try await CoreMLRerankModel(id)
        for length in lengths(id) {
            try Task.checkCancellation()
            _ = try await model.model(length)
        }
    }
}
