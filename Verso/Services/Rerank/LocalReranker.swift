import Dispatch
import Foundation

/// Hält höchstens einen Reranker im Speicher und gibt ihn nach einer Pause wieder frei.
actor LocalRerankerEngine {
    static let shared = LocalRerankerEngine()

    /// Eigene Warteschlange: Das Rechnen blockiert keinen Thread der App.
    private let queue = DispatchSerialQueue(label: "verso.reranker", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private var loaded: (id: LocalRerankerID, model: LlamaRerankModel)?
    private var unloading: Task<Void, Never>?
    /// Eine Antwort sucht oft mehrmals hintereinander; danach soll der Speicher bald wieder frei sein.
    private static let keepLoaded = Duration.seconds(60)

    var loadedModel: LocalRerankerID? { loaded?.id }

    func scores(_ id: LocalRerankerID, query: String, documents: [String], timeout: TimeInterval) throws -> [Double] {
        unloading?.cancel()
        defer { unloadLater() }
        if loaded?.id != id {
            loaded = nil
            loaded = (id, try LlamaRerankModel(file: id.file, scoring: id.scoring))
        }
        guard let model = loaded?.model else { return [] }
        return try model.scores(query: query, documents: documents, deadline: Date().addingTimeInterval(timeout))
    }

    func unload() {
        unloading?.cancel()
        unloading = nil
        loaded = nil
    }

    private func unloadLater() {
        unloading = Task { [weak self] in
            try? await Task.sleep(for: Self.keepLoaded)
            guard !Task.isCancelled else { return }
            await self?.unload()
        }
    }
}

/// Reranker auf diesem Mac.
nonisolated struct LocalReranker: Reranker {
    let model: LocalRerankerID
    var timeout: TimeInterval = 8

    func scores(query: String, documents: [String]) async throws -> [Double] {
        try await LocalRerankerEngine.shared.scores(model, query: query, documents: documents, timeout: timeout)
    }
}
