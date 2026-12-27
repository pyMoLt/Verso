import Foundation

// MARK: - Katalog

/// Ein Reranker, der auf diesem Mac läuft. Aufgenommen ist nur, was im Test richtige Werte geliefert hat.
nonisolated enum LocalRerankerID: String, CaseIterable, Codable, Identifiable, Sendable {
    case multilingualSmall = "multilingual-reranker-small"
    case bgeM3CoreML = "bge-reranker-v2-m3-coreml"
    case qwen3CoreML = "qwen3-reranker-0.6b-coreml"
    case jinaV3 = "jina-reranker-v3"
    case miniLM = "mmarco-minilm-multilingual"
    case jinaV2 = "jina-reranker-v2-multilingual"
    case bgeM3 = "bge-reranker-v2-m3"
    case qwen3 = "qwen3-reranker-0.6b"
    case nemotron = "nemotron-3.5-rerank-1b"

    static let recommended = LocalRerankerID.multilingualSmall

    enum Speed: Int, Sendable { case slow = 1, medium, fast, veryFast }

    /// Womit das Modell rechnet.
    enum Runtime: Sendable {
        /// llama.cpp auf der GPU
        case llamaMetal
        /// Core ML auf der Neural Engine, ohne Last für die GPU
        case coreMLANE
    }

    var runtime: Runtime {
        switch self {
        case .bgeM3CoreML, .qwen3CoreML: .coreMLANE
        default: .llamaMetal
        }
    }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .multilingualSmall: "Multilingual Reranker small"
        case .bgeM3CoreML: "BGE Reranker v2-M3 (Neural Engine)"
        case .qwen3CoreML: "Qwen3 Reranker 0.6B (Neural Engine)"
        case .jinaV3: "Jina Reranker v3"
        case .miniLM: "mMiniLM multilingual"
        case .jinaV2: "Jina Reranker v2"
        case .bgeM3: "BGE Reranker v2-M3"
        case .qwen3: "Qwen3 Reranker 0.6B"
        case .nemotron: "Nemotron 3.5 Rerank 1B"
        }
    }

    /// Herausgeber und Größe des Modells.
    var origin: String {
        switch self {
        case .multilingualSmall: "Horizon Labs · " + L("141 Mio. Parameter")
        case .miniLM: "Sentence Transformers · " + L("118 Mio. Parameter")
        case .jinaV2: "Jina AI · " + L("278 Mio. Parameter")
        case .bgeM3, .bgeM3CoreML: "BAAI · " + L("568 Mio. Parameter")
        case .qwen3, .qwen3CoreML: "Qwen · " + L("596 Mio. Parameter")
        case .jinaV3: "Jina AI · " + L("597 Mio. Parameter")
        case .nemotron: "NVIDIA · " + L("1 Mrd. Parameter")
        }
    }

    var summary: String {
        switch self {
        case .multilingualSmall: L("Beste Wahl für die Recherche: klein, sehr schnell und in über 40 Sprachen sicher.")
        case .bgeM3CoreML: L("Rechnet auf der Neural Engine: schont den Akku und lässt die GPU für das Hauptmodell frei.")
        case .qwen3CoreML: L("Gründlich und sparsam, ebenfalls auf der Neural Engine.")
        case .jinaV3: L("Vergleicht alle Textstellen in einem Durchgang miteinander. Sehr treffsicher.")
        case .miniLM: L("Das kleinste Modell. Etwas gröber, dafür kaum spürbar.")
        case .jinaV2: L("Schnell und treffsicher, auch zwischen Deutsch und Englisch.")
        case .bgeM3: L("Bewährter Allrounder für viele Sprachen.")
        case .qwen3: L("Sortiert Unpassendes besonders gründlich aus.")
        case .nemotron: L("Für gründliche Recherchen, braucht am meisten Zeit und Platz.")
        }
    }

    /// Gerundete Stufe (1…3) aus eigenen Messungen und veröffentlichten Vergleichen.
    var accuracy: Int {
        switch self {
        case .miniLM: 1
        case .multilingualSmall, .jinaV2, .bgeM3, .bgeM3CoreML, .qwen3, .qwen3CoreML: 2
        case .jinaV3, .nemotron: 3
        }
    }

    var speed: Speed {
        switch self {
        case .multilingualSmall, .miniLM: .veryFast
        case .jinaV2, .jinaV3, .bgeM3CoreML, .qwen3CoreML: .fast
        case .bgeM3, .qwen3: .medium
        case .nemotron: .slow
        }
    }

    /// Arbeitsspeicher, solange das Modell geladen ist (gemessen, gerundet).
    var memoryMB: Int {
        switch self {
        case .multilingualSmall, .miniLM, .jinaV2, .bgeM3: 300
        case .bgeM3CoreML: 350
        case .qwen3CoreML: 450
        case .jinaV3: 500
        case .nemotron: 550
        case .qwen3: 700
        }
    }

    var license: String {
        switch self {
        case .multilingualSmall, .miniLM, .bgeM3, .bgeM3CoreML, .qwen3, .qwen3CoreML: "Apache 2.0"
        case .jinaV2, .jinaV3: "CC BY-NC 4.0"
        case .nemotron: "OpenMDW 1.1"
        }
    }

    var scoring: LlamaRerankModel.Scoring {
        switch self {
        case .multilingualSmall, .miniLM, .jinaV2, .bgeM3, .bgeM3CoreML, .qwen3CoreML: .logit
        case .qwen3: .probability
        case .jinaV3: .listwise
        case .nemotron: .linearHead
        }
    }

    /// Dateien des Modells; die erste ist die eigentliche Modelldatei.
    var files: [ModelFile] {
        switch self {
        case .multilingualSmall:
            [ModelFile(repo: "Q-P1NG/multilingual-reranker-small-GGUF", "multilingual-reranker-small-v1.2-Q8_0.gguf",
                       bytes: 164_358_208, sha256: "fdc769dc038e490edba23cb6313c96d7272e93e7be5945487fb7f136af27478d")]
        case .bgeM3CoreML:
            [ModelFile(repo: "ozymandias211/bge-reranker-v2-m3-coreml-int8", revision: "133ec00eabcb5e049d53e52c0b8dfd098e250a32",
                       "reranker.mlpackage/Data/com.apple.CoreML/weights/weight.bin",
                       bytes: 569_861_760, sha256: "978f051402970a0ff62e3bed4cb65dfa05c41be9bf295321c1f916d5ede17b9a"),
             ModelFile(repo: "ozymandias211/bge-reranker-v2-m3-coreml-int8", revision: "133ec00eabcb5e049d53e52c0b8dfd098e250a32",
                       "reranker.mlpackage/Data/com.apple.CoreML/model.mlmodel",
                       bytes: 316_240, sha256: "f443f8181f5d510b21e987351b0998c6d8d81ef5e03c4bd4c4c3efcad842470f"),
             ModelFile(repo: "ozymandias211/bge-reranker-v2-m3-coreml-int8", revision: "133ec00eabcb5e049d53e52c0b8dfd098e250a32",
                       "reranker.mlpackage/Manifest.json",
                       bytes: 617, sha256: "03490d03e49de00a94d6810f6758f8c0400426c9cfdc74e16e7e5a6d7ec642e8"),
             ModelFile(repo: "BAAI/bge-reranker-v2-m3", revision: "953dc6f6f85a1b2dbfca4c34a2796e7dde08d41e", "tokenizer.json",
                       bytes: 17_098_273, sha256: "69564b696052886ed0ac63fa393e928384e0f8caada38c1f4864a9bfbf379c15"),
             ModelFile(repo: "BAAI/bge-reranker-v2-m3", revision: "953dc6f6f85a1b2dbfca4c34a2796e7dde08d41e", "tokenizer_config.json",
                       bytes: 1_173, sha256: "7e4c1cc848840aeccdd763458c18dd525eb0f795c992e00ebe9c28554e7db2d4")]
        case .qwen3CoreML:
            [("Qwen3Reranker.mlmodelc/weights/weight.bin", 598_934_464, "55a35f46fdda6129daf0f346a35fb1f3a1e49e4c8405c6ab65f2c9f3b13e9776"),
             ("Qwen3Reranker.mlmodelc/model.mil", 7_137_226, "8df1324548aa3585be89f00627f887571f3ac40b6b816ab8f9439842e32ad9b8"),
             ("Qwen3Reranker.mlmodelc/coremldata.bin", 939, "27758036bde2510df206f4343146f90509785307dc8a607665e7fa96a0cabf2b"),
             ("Qwen3Reranker.mlmodelc/analytics/coremldata.bin", 243, "28c83e3735a90ab9d4f38cf31a31c5eb9b078ec9700443aba000fb8988a9ddf9"),
             ("tokenizer.json", 11_422_654, "aeb13307a71acd8fe81861d94ad54ab689df773318809eed3cbe794b4492dae4"),
             ("config.json", 2_038, "184530324f224da2898a7ee094e6b2e68a137d263e4fc936582865536eb828f6")].map {
                ModelFile(repo: "OpenInfinity/Qwen3-Reranker-0.6B-coreml-int8", revision: "fe2abe84c51c36e064a7ba103c38ecf110d9d66d", $0.0, bytes: $0.1, sha256: $0.2)
            }
        case .jinaV3:
            [ModelFile(repo: "jinaai/jina-reranker-v3-GGUF", revision: "4bbace80cf59987f6fec850519012341c06810d5", "jina-reranker-v3-Q4_K_M.gguf",
                       bytes: 397_308_512, sha256: "ac307418158012c3c87a83e40835b2090cf979c5ac8e38f36322bc2e1ca43f51"),
             ModelFile(repo: "jinaai/jina-reranker-v3-GGUF", revision: "4bbace80cf59987f6fec850519012341c06810d5", "projector.safetensors",
                       bytes: 3_145_912, sha256: "9d67c38edb8f2010e26b9877aef98c0d1fd975ffb734a03597e318cb5de74a09")]
        case .miniLM:
            [ModelFile(repo: "keisuke-miyako/mmarco-mMiniLMv2-L12-H384-v1-gguf-q8_0", "mmarco-mMiniLMv2-L12-H384-v1-Q8_0.gguf",
                       bytes: 132_584_000, sha256: "91d70301828ba735c22eda56adb649f48975f371337e8c8b046326b885e26eed")]
        case .jinaV2:
            [ModelFile(repo: "gpustack/jina-reranker-v2-base-multilingual-GGUF", "jina-reranker-v2-base-multilingual-Q8_0.gguf",
                       bytes: 305_339_552, sha256: "4dba405265ce8f00a4c6fa29d483585c11f5020ff37d61a1161c4e9be6348c18")]
        case .bgeM3:
            [ModelFile(repo: "gpustack/bge-reranker-v2-m3-GGUF", "bge-reranker-v2-m3-Q8_0.gguf",
                       bytes: 635_676_416, sha256: "a43c7c9b11a4c1517e5bf95151960e1621d1b72f7a493364b01e386cf1aaa1d3")]
        case .qwen3:
            [ModelFile(repo: "ggml-org/Qwen3-Reranker-0.6B-Q8_0-GGUF", "qwen3-reranker-0.6b-q8_0.gguf",
                       bytes: 639_153_184, sha256: "22c9979ce4fbcdc5acdc310c6641c32797eff1aa980b8f7a2db8a8ea23429a48")]
        case .nemotron:
            [ModelFile(repo: "vitalyff/Nemotron-3.5-Rerank-1B-GGUF", "Nemotron-3.5-Rerank-1B-f16.gguf",
                       bytes: 2_289_854_432, sha256: "7cdbb108ceca09d794066ae40970b95020e68a42bbe1836b264298ea42df5df9")]
        }
    }

    var downloadBytes: Int64 { files.reduce(0) { $0 + $1.bytes } }

    // MARK: Dateien

    static var root: URL { AppStorageLocation.root.appendingPathComponent("models/reranker", isDirectory: true) }

    /// Eigener Ordner für Modelle aus mehreren Dateien; `nil`, wenn eine Datei direkt in `root` liegt.
    var folder: URL? { files.count > 1 ? Self.root.appendingPathComponent(rawValue, isDirectory: true) : nil }

    /// Die Modelldatei (bei Core ML ohne Bedeutung, dort zählt der Ordner).
    var file: URL { (folder ?? Self.root).appendingPathComponent(files[0].localPath) }

    var isInstalled: Bool { folder.map(ModelInstaller.isComplete) ?? Self.hasSize(files[0].bytes, at: file) }

    private static func hasSize(_ bytes: Int64, at url: URL) -> Bool {
        (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init) == bytes
    }
}

// MARK: - Laden und Löschen

nonisolated extension LocalRerankerID: DownloadableModel {
    func install(progress: @escaping @Sendable (Double) -> Void) async throws { try await install(fetch: ModelInstaller.huggingFace, progress: progress) }

    func install(fetch: ModelInstaller.Fetch, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let folder else { return try await ModelInstaller.install(files[0], at: file, fetch: fetch, progress: progress) }
        let model = self
        try await ModelInstaller.install(files, into: folder, fetch: fetch, finish: { partial in
            if model.runtime == .coreMLANE { try await CoreMLRerankModel.compileIfNeeded(in: partial) }
        }, progress: progress)
        // Beim allerersten Laden richtet macOS das Modell für die Neural Engine ein. Das dauert und soll
        // nicht erst bei der ersten Suche passieren.
        if runtime == .coreMLANE { try await CoreMLRerankModel.prepareNeuralEngine(self) }
    }

    func remove() async {
        await LocalRerankerEngine.shared.unload()
        try? FileManager.default.removeItem(at: folder ?? file)
    }
}

@MainActor
final class LocalRerankerStore: LocalModelStore<LocalRerankerID> {
    static let shared = LocalRerankerStore()
}
