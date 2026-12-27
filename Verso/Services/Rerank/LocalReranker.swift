import Dispatch
import Foundation

/// Hält höchstens einen Reranker im Speicher und gibt ihn nach einer Pause wieder frei.
actor LocalRerankerEngine {
    static let shared = LocalRerankerEngine()

    /// Eigene Warteschlange: Das Rechnen blockiert keinen Thread der App.
    private let queue = DispatchSerialQueue(label: "verso.reranker", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private enum Model {
        case llama(LlamaRerankModel, LlamaRerankModel.Limits)
        case coreML(CoreMLRerankModel)
    }

    private var loaded: (id: LocalRerankerID, model: Model)?
    private var unloading: Task<Void, Never>?

    var loadedModel: LocalRerankerID? { loaded?.id }

    func scores(_ id: LocalRerankerID, query: String, documents: [String], timeout: TimeInterval) async throws -> [Double] {
        unloading?.cancel()
        defer { unloadLater() }
        let energy = EnergyState.profile
        let deadline = Date().addingTimeInterval(timeout)
        switch id.runtime {
        case .llamaMetal:
            let limits = LlamaRerankModel.Limits(energy)
            return try llama(id, limits).scores(query: query, documents: documents, deadline: deadline) { energy.pause(afterWork: $0) }
        case .coreMLANE:
            return try await coreML(id).scores(query: query, documents: documents, concurrency: PressureGate.workers(energy.coreMLConcurrency),
                                               priority: energy.priority, deadline: deadline)
        }
    }

    /// Nach einem Wechsel des Energiemodus lädt das Modell mit den neuen Grenzen neu.
    private func llama(_ id: LocalRerankerID, _ limits: LlamaRerankModel.Limits) throws -> LlamaRerankModel {
        if let loaded, loaded.id == id, case .llama(let model, limits) = loaded.model { return model }
        loaded = nil
        let model = try LlamaRerankModel(file: id.file, scoring: id.scoring, limits: limits)
        loaded = (id, .llama(model, limits))
        return model
    }

    private func coreML(_ id: LocalRerankerID) async throws -> CoreMLRerankModel {
        if let loaded, loaded.id == id, case .coreML(let model) = loaded.model { return model }
        loaded = nil
        let model = try await CoreMLRerankModel(id)
        loaded = (id, .coreML(model))
        return model
    }

    /// Eine laufende Bewertung behält ihr Modell bis zum Ende.
    func unload() {
        unloading?.cancel()
        unloading = nil
        loaded = nil
    }

    /// Eine Antwort sucht oft mehrmals hintereinander; danach soll der Speicher bald wieder frei sein.
    private func unloadLater() {
        unloading?.cancel()
        unloading = Task { [weak self] in
            try? await Task.sleep(for: .seconds(EnergyState.profile.rerankerIdleSeconds))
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
