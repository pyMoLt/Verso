import Combine
import Foundation

// MARK: - Katalog

/// Ein Reranker, der auf diesem Mac läuft. Aufgenommen ist nur, was im Test richtige Werte geliefert hat.
nonisolated enum LocalRerankerID: String, CaseIterable, Codable, Identifiable, Sendable {
    case multilingualSmall = "multilingual-reranker-small"
    case miniLM = "mmarco-minilm-multilingual"
    case jinaV2 = "jina-reranker-v2-multilingual"
    case bgeM3 = "bge-reranker-v2-m3"
    case qwen3 = "qwen3-reranker-0.6b"
    case nemotron = "nemotron-3.5-rerank-1b"

    static let recommended = LocalRerankerID.multilingualSmall

    enum Speed: Int, Sendable { case slow = 1, medium, fast, veryFast }

    /// Quelle, Größe und Prüfsumme der Modelldatei.
    struct Download: Sendable {
        let repo: String
        let file: String
        let bytes: Int64
        let sha256: String
    }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .multilingualSmall: "Multilingual Reranker small"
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
        case .bgeM3: "BAAI · " + L("568 Mio. Parameter")
        case .qwen3: "Qwen · " + L("596 Mio. Parameter")
        case .nemotron: "NVIDIA · " + L("1 Mrd. Parameter")
        }
    }

    var summary: String {
        switch self {
        case .multilingualSmall: L("Beste Wahl für die Recherche: klein, sehr schnell und in über 40 Sprachen sicher.")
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
        case .multilingualSmall, .jinaV2, .bgeM3, .qwen3: 2
        case .nemotron: 3
        }
    }

    var speed: Speed {
        switch self {
        case .multilingualSmall, .miniLM: .veryFast
        case .jinaV2: .fast
        case .bgeM3, .qwen3: .medium
        case .nemotron: .slow
        }
    }

    /// Arbeitsspeicher, solange das Modell geladen ist (gemessen, gerundet).
    var memoryMB: Int {
        switch self {
        case .multilingualSmall, .miniLM, .jinaV2, .bgeM3: 300
        case .nemotron: 550
        case .qwen3: 700
        }
    }

    var license: String {
        switch self {
        case .multilingualSmall, .miniLM, .bgeM3, .qwen3: "Apache 2.0"
        case .jinaV2: "CC BY-NC 4.0"
        case .nemotron: "OpenMDW 1.1"
        }
    }

    /// Der Herausgeber erlaubt keine gewerbliche Nutzung.
    var isPrivateUseOnly: Bool { self == .jinaV2 }

    var scoring: LlamaRerankModel.Scoring {
        switch self {
        case .multilingualSmall, .miniLM, .jinaV2, .bgeM3: .logit
        case .qwen3: .probability
        case .nemotron: .linearHead
        }
    }

    var download: Download {
        switch self {
        case .multilingualSmall:
            Download(repo: "Q-P1NG/multilingual-reranker-small-GGUF", file: "multilingual-reranker-small-v1.2-Q8_0.gguf",
                     bytes: 164_358_208, sha256: "fdc769dc038e490edba23cb6313c96d7272e93e7be5945487fb7f136af27478d")
        case .miniLM:
            Download(repo: "keisuke-miyako/mmarco-mMiniLMv2-L12-H384-v1-gguf-q8_0", file: "mmarco-mMiniLMv2-L12-H384-v1-Q8_0.gguf",
                     bytes: 132_584_000, sha256: "91d70301828ba735c22eda56adb649f48975f371337e8c8b046326b885e26eed")
        case .jinaV2:
            Download(repo: "gpustack/jina-reranker-v2-base-multilingual-GGUF", file: "jina-reranker-v2-base-multilingual-Q8_0.gguf",
                     bytes: 305_339_552, sha256: "4dba405265ce8f00a4c6fa29d483585c11f5020ff37d61a1161c4e9be6348c18")
        case .bgeM3:
            Download(repo: "gpustack/bge-reranker-v2-m3-GGUF", file: "bge-reranker-v2-m3-Q8_0.gguf",
                     bytes: 635_676_416, sha256: "a43c7c9b11a4c1517e5bf95151960e1621d1b72f7a493364b01e386cf1aaa1d3")
        case .qwen3:
            Download(repo: "ggml-org/Qwen3-Reranker-0.6B-Q8_0-GGUF", file: "qwen3-reranker-0.6b-q8_0.gguf",
                     bytes: 639_153_184, sha256: "22c9979ce4fbcdc5acdc310c6641c32797eff1aa980b8f7a2db8a8ea23429a48")
        case .nemotron:
            Download(repo: "vitalyff/Nemotron-3.5-Rerank-1B-GGUF", file: "Nemotron-3.5-Rerank-1B-f16.gguf",
                     bytes: 2_289_854_432, sha256: "7cdbb108ceca09d794066ae40970b95020e68a42bbe1836b264298ea42df5df9")
        }
    }

    // MARK: Dateien

    static var root: URL { AppStorageLocation.root.appendingPathComponent("models/reranker", isDirectory: true) }
    var file: URL { Self.root.appendingPathComponent(download.file) }
    var isInstalled: Bool { Self.hasSize(download.bytes, at: file) }

    private static func hasSize(_ bytes: Int64, at url: URL) -> Bool {
        (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init) == bytes
    }

    /// Dieselbe Datei aus einer anderen App auf diesem Mac.
    var copyOnThisMac: URL? {
        guard let base = SpeechModelSources.baseOverride ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        return ["Hippo/Models/rerankers", "Hippo/Models/catalog/\(rawValue)"]
            .map { base.appendingPathComponent($0).appendingPathComponent(download.file) }
            .first { Self.hasSize(download.bytes, at: $0) }
    }
}

// MARK: - Laden und Löschen

/// Lädt, prüft und entfernt die Reranker; Zustand für die Modellkarten.
@MainActor
final class LocalRerankerStore: ObservableObject {
    static let shared = LocalRerankerStore()

    enum State: Equatable {
        case notInstalled
        case downloading(Double)
        case ready
        case failed(String)
    }

    @Published private var states: [LocalRerankerID: State] = [:]
    private var tasks: [LocalRerankerID: Task<Void, Never>] = [:]

    func state(_ model: LocalRerankerID) -> State { states[model] ?? (model.isInstalled ? .ready : .notInstalled) }

    /// `onReady`: das Modell liegt geprüft auf diesem Mac.
    func install(_ model: LocalRerankerID, onReady: @escaping () -> Void = {}) {
        guard tasks[model] == nil else { return }
        states[model] = .downloading(0)
        tasks[model] = Task { [weak self] in
            do {
                try await LocalRerankerInstaller.install(model) { progress in
                    Task { @MainActor in
                        // Ein später Fortschritt darf einen Abbruch nicht überschreiben.
                        if self?.tasks[model] != nil { self?.states[model] = .downloading(progress) }
                    }
                }
                self?.finish(model, nil)
                onReady()
            } catch is CancellationError {
                self?.finish(model, nil)
            } catch {
                self?.finish(model, (error as? URLError)?.code == .cancelled ? nil : .failed(UserFacingError.message(error)))
            }
        }
    }

    private func finish(_ model: LocalRerankerID, _ state: State?) {
        tasks[model] = nil
        states[model] = state
    }

    func cancel(_ model: LocalRerankerID) { tasks[model]?.cancel() }

    func remove(_ model: LocalRerankerID) async {
        await LocalRerankerEngine.shared.unload()
        try? FileManager.default.removeItem(at: model.file)
        states[model] = nil
        objectWillChange.send()
    }
}

/// Der eigentliche Download (ohne Oberfläche, testbar).
nonisolated enum LocalRerankerInstaller {
    enum InstallError: LocalizedError {
        case damaged
        var errorDescription: String? { L("Die Datei ist beschädigt angekommen. Lade sie noch einmal.") }
    }

    static func install(_ model: LocalRerankerID, progress: @escaping @Sendable (Double) -> Void) async throws {
        let target = model.file
        let partial = target.appendingPathExtension("partial")
        try FileManager.default.createDirectory(at: LocalRerankerID.root, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: partial)
        defer { try? FileManager.default.removeItem(at: partial) }
        if let copy = model.copyOnThisMac {
            // Auf demselben Laufwerk klont APFS die Datei: sofort fertig und ohne zusätzlichen Platz.
            try FileManager.default.copyItem(at: copy.resolvingSymlinksInPath(), to: partial)
        } else {
            let observer = DownloadProgress(total: model.download.bytes, report: progress)
            let session = URLSession(configuration: .default, delegate: observer, delegateQueue: nil)
            defer { session.finishTasksAndInvalidate() }
            try await HuggingFaceAccount.download(repo: model.download.repo, file: model.download.file, to: partial, session: session)
        }
        try Task.checkCancellation()
        guard try FileChecksum.sha256(of: partial) == model.download.sha256 else { throw InstallError.damaged }
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: partial, to: target)
    }

    /// Meldet den Fortschritt der laufenden Übertragung, höchstens in Prozentschritten.
    private final class DownloadProgress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        private let total: Int64
        private let report: @Sendable (Double) -> Void
        private var observation: NSKeyValueObservation?

        init(total: Int64, report: @escaping @Sendable (Double) -> Void) {
            self.total = total
            self.report = report
        }

        func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
            let total = total, report = report
            var last = -1
            observation = task.observe(\.countOfBytesReceived) { task, _ in
                let percent = Int(100 * task.countOfBytesReceived / max(1, total))
                guard percent > last else { return }
                last = percent
                report(min(1, Double(percent) / 100))
            }
        }
    }
}
