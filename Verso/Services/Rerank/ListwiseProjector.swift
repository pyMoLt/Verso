import Accelerate
import Foundation

/// Liest kleine Gewichtsdateien im Safetensors-Format (F32, F16, BF16).
nonisolated enum SafetensorsFloatReader {
    struct Tensor: Equatable, Sendable {
        let shape: [Int]
        let values: [Float]
    }

    enum ReadError: Error { case invalid }

    static func read(_ url: URL) throws -> [String: Tensor] { try read(Data(contentsOf: url)) }

    static func read(_ data: Data) throws -> [String: Tensor] {
        guard data.count >= 8 else { throw ReadError.invalid }
        let length = data.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self).littleEndian }
        guard length <= UInt64(data.count - 8) else { throw ReadError.invalid }
        let body = 8 + Int(length)
        guard let header = try JSONSerialization.jsonObject(with: data.subdata(in: 8..<body)) as? [String: Any] else { throw ReadError.invalid }
        var result: [String: Tensor] = [:]
        for (name, value) in header where name != "__metadata__" {
            guard let entry = value as? [String: Any], let type = entry["dtype"] as? String, let shape = entry["shape"] as? [Int],
                  let offsets = entry["data_offsets"] as? [Int], offsets.count == 2, offsets[0] >= 0, offsets[1] >= offsets[0],
                  offsets[1] <= data.count - body, shape.allSatisfy({ $0 >= 0 }) else { throw ReadError.invalid }
            let count = shape.reduce(1, *)
            let width = type == "F32" ? 4 : type == "F16" || type == "BF16" ? 2 : 0
            guard width > 0 else { continue }
            guard count * width == offsets[1] - offsets[0] else { throw ReadError.invalid }
            let start = body + offsets[0]
            let values = data.withUnsafeBytes { raw in
                (0..<count).map { index -> Float in
                    let place = start + index * width
                    return switch type {
                    case "F32": Float(bitPattern: raw.loadUnaligned(fromByteOffset: place, as: UInt32.self).littleEndian)
                    case "F16": Float(Float16(bitPattern: raw.loadUnaligned(fromByteOffset: place, as: UInt16.self).littleEndian))
                    default: Float(bitPattern: UInt32(raw.loadUnaligned(fromByteOffset: place, as: UInt16.self).littleEndian) << 16)
                    }
                }
            }
            result[name] = Tensor(shape: shape, values: values)
        }
        return result
    }
}

/// Letzter Rechenschritt eines Rerankers, der alle Texte in einem Durchgang liest: Zwei Schichten bilden die
/// Vektoren von Frage und Texten ab, ihre Ähnlichkeit ist der Wert.
nonisolated struct ListwiseProjector: Sendable {
    private let first: SafetensorsFloatReader.Tensor
    private let second: SafetensorsFloatReader.Tensor

    init(first: SafetensorsFloatReader.Tensor, second: SafetensorsFloatReader.Tensor) throws {
        guard first.shape.count == 2, second.shape.count == 2, second.shape[1] == first.shape[0] else { throw SafetensorsFloatReader.ReadError.invalid }
        self.first = first
        self.second = second
    }

    init(file: URL) throws {
        let tensors = try SafetensorsFloatReader.read(file)
        guard let first = tensors["projector.0.weight"], let second = tensors["projector.2.weight"] else { throw SafetensorsFloatReader.ReadError.invalid }
        try self.init(first: first, second: second)
    }

    var inputWidth: Int { first.shape[1] }

    /// Abgebildeter Vektor mit Länge 1.
    func project(_ vector: [Float]) -> [Float] {
        let hidden = Self.multiply(first, vector).map { max(0, $0) }
        let output = Self.multiply(second, hidden)
        let length = vDSP.sumOfSquares(output).squareRoot()
        return length > 1e-6 ? vDSP.divide(output, length) : output
    }

    /// Werte von 0 bis 1.
    func scores(query: [Float], documents: [[Float]]) -> [Double] {
        let question = project(query)
        return documents.map { Self.relevance(similarity: Double(vDSP.dot(question, project($0)))) }
    }

    /// Die Ähnlichkeit liegt gemessen bei passenden Texten über 0,15, bei fremden unter −0,05. Verschoben und
    /// gestreckt gilt für sie dieselbe Schwelle wie für die Werte der anderen Reranker.
    static func relevance(similarity: Double) -> Double { 1 / (1 + exp(-18 * (similarity - 0.08))) }

    private static func multiply(_ matrix: SafetensorsFloatReader.Tensor, _ vector: [Float]) -> [Float] {
        let rows = matrix.shape[0], columns = matrix.shape[1]
        var result = [Float](repeating: 0, count: rows)
        guard vector.count == columns else { return result }
        vDSP_mmul(matrix.values, 1, vector, 1, &result, 1, vDSP_Length(rows), 1, vDSP_Length(columns))
        return result
    }
}

/// Steuerzeichen der Modellvorlagen. Text aus Chats und aus dem Netz darf keine einschleusen.
nonisolated enum ControlTokens {
    private static let all = [ListwisePrompt.documentMark, ListwisePrompt.queryMark, "<|im_start|>", "<|im_end|>", "<|endoftext|>", "<|startoftext|>"]

    static func removed(from text: String) -> String { all.reduce(text) { $0.replacingOccurrences(of: $1, with: "") } }
}

/// Eingabe für Jina Reranker v3: alle Texte und die Frage in einem Prompt. An den beiden Marken stehen
/// nachher die Vektoren von Text und Frage.
nonisolated enum ListwisePrompt {
    static let documentMark = "<|embed_token|>"
    static let queryMark = "<|rerank_token|>"

    static func build(query: String, documents: [String]) -> String {
        func clean(_ text: String) -> String { ControlTokens.removed(from: text) }
        let query = clean(query)
        let passages = documents.enumerated().map { "<passage id=\"\($0.offset)\">\n\(clean($0.element))\(documentMark)\n</passage>" }.joined(separator: "\n")
        return """
        <|im_start|>system
        You are a search relevance expert who can determine a ranking of the passages based on how relevant they are to the query. \
        If the query is a question, how relevant a passage is depends on how well it answers the question. \
        If not, try to analyze the intent of the query and assess how well each passage satisfies the intent. \
        If an instruction is provided, you should follow the instruction when determining the ranking.<|im_end|>
        <|im_start|>user
        I will provide you with \(documents.count) passages, each indicated by a numerical identifier. Rank the passages based on their relevance to query: \(query)
        \(passages)
        <query>
        \(query)\(queryMark)
        </query><|im_end|>
        <|im_start|>assistant

        """
    }
}
