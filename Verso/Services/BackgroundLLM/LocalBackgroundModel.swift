import Foundation

/// Wer die Nebenaufgaben (Titel, Themen, Glossar, Formeln) erledigt.
nonisolated enum BackgroundModelSource: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Derselbe Server wie beim Hauptmodell, auf Wunsch mit einem kleineren Modell.
    case sameEndpoint
    /// Ein anderer eingerichteter Server.
    case otherEndpoint
    /// Ein kleines Modell auf diesem Mac.
    case onDevice
    var id: String { rawValue }

    var title: String {
        switch self {
        case .sameEndpoint: L("Wie Hauptmodell")
        case .otherEndpoint: L("Anderer Endpunkt")
        case .onDevice: L("Lokal (Mac)")
        }
    }
}

/// Kleine Sprachmodelle für Nebenaufgaben, die auf diesem Mac laufen (llama.cpp, nur Text).
nonisolated enum LocalBackgroundModelID: String, CaseIterable, Codable, Identifiable, Sendable {
    case qwen35_08b = "qwen3.5-0.8b"
    case lfm25_12b = "lfm2.5-1.2b"
    case qwen35_2b = "qwen3.5-2b"
    case qwen35_4b = "qwen3.5-4b"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .qwen35_08b: "Qwen3.5 0.8B"
        case .lfm25_12b: "LFM2.5 1.2B"
        case .qwen35_2b: "Qwen3.5 2B"
        case .qwen35_4b: "Qwen3.5 4B"
        }
    }

    var summary: String {
        switch self {
        case .qwen35_08b: L("Das kleinste: für Titel und Themen, wenn der Arbeitsspeicher knapp ist.")
        case .lfm25_12b: L("Sehr schnell und sicher in deutschen Texten.")
        case .qwen35_2b: L("Guter Mittelweg für Titel, Themen und kurze Glossare.")
        case .qwen35_4b: L("Das genaueste, auch für Glossare und Formeln.")
        }
    }

    /// 1…3
    var speed: Int {
        switch self {
        case .qwen35_08b, .lfm25_12b: 3
        case .qwen35_2b: 2
        case .qwen35_4b: 1
        }
    }

    /// 1…3
    var accuracy: Int {
        switch self {
        case .qwen35_08b: 1
        case .lfm25_12b, .qwen35_2b: 2
        case .qwen35_4b: 3
        }
    }

    /// Arbeitsspeicher, solange das Modell geladen ist (gerundet).
    var memoryMB: Int {
        switch self {
        case .qwen35_08b: 1_300
        case .lfm25_12b: 1_600
        case .qwen35_2b: 2_200
        case .qwen35_4b: 3_600
        }
    }

    var license: String { self == .lfm25_12b ? "LFM Open License" : "Apache 2.0" }

    /// Die Vorlage der Qwen-Modelle erwartet vor der Antwort einen leeren Gedankengang, sonst denken sie erst lange nach.
    var needsEmptyThought: Bool { self != .lfm25_12b }

    var file: ModelFile {
        switch self {
        case .qwen35_08b:
            ModelFile(repo: "unsloth/Qwen3.5-0.8B-GGUF", revision: "6ab461498e2023f6e3c1baea90a8f0fe38ab64d0", "Qwen3.5-0.8B-Q8_0.gguf",
                      bytes: 811_843_840, sha256: "0ad885ffd4bb022fc4f0d33a3308fa108ef8613159d3b3a67e23abca056b7a6c")
        case .lfm25_12b:
            ModelFile(repo: "LiquidAI/LFM2.5-1.2B-Instruct-GGUF", revision: "8ed288026e23958ad9dfa92d53ed773a8eee7125", "LFM2.5-1.2B-Instruct-Q8_0.gguf",
                      bytes: 1_246_253_888, sha256: "f6b981dcb86917fa463f78a362320bd5e2dc45445df147287eedb85e5a30d26a")
        case .qwen35_2b:
            ModelFile(repo: "unsloth/Qwen3.5-2B-GGUF", revision: "f6d5376be1edb4d416d56da11e5397a961aca8ae", "Qwen3.5-2B-Q4_K_M.gguf",
                      bytes: 1_280_835_840, sha256: "aaf42c8b7c3cab2bf3d69c355048d4a0ee9973d48f16c731c0520ee914699223")
        case .qwen35_4b:
            ModelFile(repo: "unsloth/Qwen3.5-4B-GGUF", revision: "e87f176479d0855a907a41277aca2f8ee7a09523", "Qwen3.5-4B-Q4_K_M.gguf",
                      bytes: 2_740_937_888, sha256: "00fe7986ff5f6b463e62455821146049db6f9313603938a70800d1fb69ef11a4")
        }
    }

    static func recommended(for memoryClass: HardwareMemoryClass, physicalGB: Int) -> LocalBackgroundModelID {
        if physicalGB < 12 { return .qwen35_08b }
        return memoryClass == .gb16 ? .qwen35_2b : .qwen35_4b
    }

    static var root: URL { AppStorageLocation.root.appendingPathComponent("models/background-llm", isDirectory: true) }
    var url: URL { Self.root.appendingPathComponent(file.localPath) }
}

nonisolated extension LocalBackgroundModelID: DownloadableModel {
    var isInstalled: Bool {
        (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init) == file.bytes
    }

    func install(progress: @escaping @Sendable (Double) -> Void) async throws { try await ModelInstaller.install(file, at: url, progress: progress) }

    func remove() async {
        await LocalBackgroundLLMEngine.shared.unload()
        try? FileManager.default.removeItem(at: url)
    }
}

@MainActor
final class LocalBackgroundModelStore: LocalModelStore<LocalBackgroundModelID> {
    static let shared = LocalBackgroundModelStore()
}
