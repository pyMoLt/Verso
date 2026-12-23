import Foundation
import AppKit
import Combine
import FluidAudio
import os

// MARK: - Modellkatalog und Downloads

/// Ein ladbares Modell (Vorlesen oder Transkription).
nonisolated enum SpeechModelID: String, CaseIterable, Codable, Identifiable, Sendable {
    case supertonic3
    case phonon40m
    case phonon31m
    case pocket
    case kokoro
    case parakeet
    case parakeetUltra
    case parakeetV2
    case nemotron
    case appleSpeech

    /// Vorlesen, in der Reihenfolge der Einstellungen.
    static let speaking: [SpeechModelID] = [.phonon40m, .supertonic3, .pocket, .kokoro, .phonon31m]
    /// Spracherkennung, die empfohlene zuerst.
    static let transcription: [SpeechModelID] = [.parakeetUltra, .nemotron, .parakeet, .parakeetV2, .appleSpeech]
    var isTranscription: Bool { engine == nil }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .supertonic3: "Supertonic 3"
        case .phonon40m: "Phonon 40m"
        case .phonon31m: "Phonon 31m"
        case .pocket: "Pocket TTS"
        case .kokoro: "Kokoro"
        case .parakeet: "Parakeet v3"
        case .parakeetUltra: "Parakeet Ultra"
        case .parakeetV2: "Parakeet v2"
        case .nemotron: "Nemotron 3.5"
        case .appleSpeech: L("Apple Spracherkennung")
        }
    }

    var engine: SpeechEngineID? {
        switch self {
        case .supertonic3: .supertonic3
        case .phonon40m: .phonon40m
        case .phonon31m: .phonon31m
        case .pocket: .pocket
        case .kokoro: .kokoro
        case .parakeet, .parakeetUltra, .parakeetV2, .nemotron, .appleSpeech: nil
        }
    }

    var languages: [SpeechLanguage] {
        switch self {
        case .supertonic3: [.de, .en, .it, .es, .fr]
        case .phonon40m: [.de, .en, .fr, .es]
        case .phonon31m, .kokoro: [.en]
        case .pocket: [.de, .en, .it, .es, .fr]
        case .parakeet, .parakeetUltra, .nemotron, .appleSpeech: [.de, .en, .it, .es, .fr]
        case .parakeetV2: [.en]
        }
    }

    /// Wird je Sprache geladen (eine Karte, mehrere Sprachpakete).
    var installsPerLanguage: Bool { self == .phonon40m || self == .pocket }

    var license: String {
        switch self {
        case .supertonic3: "OpenRAIL-M"
        case .phonon40m: L("nur privat, Bedingungen auf Hugging Face")
        case .phonon31m, .kokoro: "Apache 2.0"
        case .pocket: "CC-BY 4.0"
        case .parakeet, .parakeetUltra, .parakeetV2: "CC-BY 4.0"
        case .nemotron: "NVIDIA Open Model License"
        case .appleSpeech: "macOS"
        }
    }

    var sizeNote: String {
        switch self {
        case .supertonic3: L("ca. 0,3 GB")
        case .phonon40m: L("ca. 0,3 GB je Sprache")
        case .phonon31m: L("ca. 0,3 GB")
        case .pocket: L("ca. 0,5 GB je Sprache, Französisch 1,9 GB")
        case .kokoro: L("ca. 0,3 GB")
        case .parakeet: L("ca. 0,5 GB")
        case .parakeetUltra, .nemotron, .parakeetV2: L("ca. 0,6 GB")
        case .appleSpeech: L("von macOS verwaltet")
        }
    }

    var speedNote: String {
        switch self {
        case .supertonic3: L("sehr schnell")
        case .phonon40m, .phonon31m: L("schnell, Neural Engine")
        case .pocket: L("mittel")
        case .kokoro: L("schnell")
        case .parakeet, .parakeetUltra, .parakeetV2: L("sehr schnell")
        case .nemotron: L("live beim Sprechen")
        case .appleSpeech: L("schnell")
        }
    }

    var summary: String {
        switch self {
        case .supertonic3: L("Klare Stimmen in fünf Sprachen, zehn Sprecher.")
        case .phonon40m: L("Sehr natürliches Deutsch und Englisch. Geschützt: Bedingungen auf Hugging Face akzeptieren.")
        case .phonon31m: L("Kleineres Phonon-Modell, nur Englisch, frei nutzbar.")
        case .pocket: L("Natürlicher Klang, 24 Stimmen in jeder Sprache.")
        case .kokoro: L("Beliebte englische Stimmen.")
        case .parakeet: L("Bewährter Erkenner für europäische Sprachen.")
        case .parakeetUltra: L("Empfohlen: genaueste Fassung von Parakeet, europäische Sprachen.")
        case .parakeetV2: L("Nur Englisch, dort besonders genau.")
        case .nemotron: L("Zeigt den Text schon, während du sprichst.")
        case .appleSpeech: L("Eingebaut in macOS, kein eigenes Modell nötig.")
        }
    }

    /// Hugging-Face-Repo für geschützte Modelle (Zugriffsprüfung).
    func gatedRepo(language: SpeechLanguage) -> String? {
        self == .phonon40m ? "gradium/phonon-40m-\(language.rawValue)" : nil
    }
}

nonisolated enum SpeechModelState: Equatable, Sendable {
    case notInstalled
    case downloading(Double, String)
    case ready
    case termsRequired(String)
    case noToken
    case failed(String)
}

/// Ordner und Prüfungen der Modelle unter `models/`.
nonisolated enum SpeechModelPaths {
    static var root: URL { AppStorageLocation.root.appendingPathComponent("models", isDirectory: true) }
    static var supertonic: URL { root.appendingPathComponent("supertonic3", isDirectory: true) }
    static var kokoro: URL { root.appendingPathComponent("kokoro", isDirectory: true) }
    /// Parakeet: FluidAudio legt die Dateien in einen Ordner mit dem Repo-Namen neben dem
    /// angegebenen Ziel – deshalb ein eigener Elternordner (Marker und Löschen dort).
    static var parakeet: URL { root.appendingPathComponent("parakeet", isDirectory: true) }
    static var parakeetModels: URL {
        parakeet.appendingPathComponent(AsrModels.defaultCacheDirectory(for: .v3).lastPathComponent, isDirectory: true)
    }
    /// Ordner eines Parakeet-Modells samt Fassung; `nil` für andere Erkenner.
    static func parakeetFolder(_ model: SpeechModelID) -> (home: URL, models: URL, version: AsrModelVersion)? {
        let version: AsrModelVersion
        let name: String
        switch model {
        case .parakeet: (version, name) = (.v3, "parakeet")
        case .parakeetUltra: (version, name) = (.ultra, "parakeet-ultra")
        case .parakeetV2: (version, name) = (.v2, "parakeet-v2")
        default: return nil
        }
        let home = root.appendingPathComponent(name, isDirectory: true)
        return (home, home.appendingPathComponent(AsrModels.defaultCacheDirectory(for: version).lastPathComponent, isDirectory: true), version)
    }
    static var nemotron: URL { root.appendingPathComponent("nemotron", isDirectory: true) }
    /// Der Ordner mit `metadata.json` (FluidAudio legt Sprache und Fenster als Unterordner an).
    static var nemotronModels: URL? {
        let files = FileManager.default.enumerator(at: nemotron, includingPropertiesForKeys: nil)
        while let url = files?.nextObject() as? URL { if url.lastPathComponent == "metadata.json" { return url.deletingLastPathComponent() } }
        return nil
    }
    static var appleSpeech: URL { root.appendingPathComponent("apple-speech", isDirectory: true) }
    static func pocket(_ language: SpeechLanguage) -> URL { root.appendingPathComponent("pocket/\(language.rawValue)", isDirectory: true) }
    static func phonon(_ key: String) -> URL { root.appendingPathComponent("phonon/\(key)", isDirectory: true) }
    static func phononCoreML(_ key: String) -> URL { phonon(key).appendingPathComponent("coreml", isDirectory: true) }
    static func marker(_ directory: URL) -> URL { directory.appendingPathComponent("verso-installed.json") }

    static func isInstalled(_ directory: URL) -> Bool {
        FileManager.default.fileExists(atPath: marker(directory).path)
    }

    static func writeMarker(_ directory: URL, version: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("{\"version\":\"\(version)\"}".utf8).write(to: marker(directory), options: .atomic)
    }

    static func directories(for model: SpeechModelID, language: SpeechLanguage?) -> [URL] {
        switch model {
        case .supertonic3: [supertonic]
        case .kokoro: [kokoro]
        case .parakeet, .parakeetUltra, .parakeetV2: [parakeetFolder(model)?.home ?? parakeet]
        case .nemotron: [nemotron]
        case .appleSpeech: [appleSpeech]
        case .phonon31m: [phonon("en-31m")]
        case .phonon40m: (language.map { [$0] } ?? SpeechModelID.phonon40m.languages).map { phonon($0.rawValue) }
        case .pocket: (language.map { [$0] } ?? SpeechModelID.pocket.languages).map { pocket($0) }
        }
    }

    static func isInstalled(_ model: SpeechModelID, language: SpeechLanguage? = nil) -> Bool {
        let dirs = directories(for: model, language: language)
        return language == nil && model.installsPerLanguage ? dirs.contains(where: isInstalled) : dirs.allSatisfy(isInstalled)
    }

    static func installedLanguages(_ model: SpeechModelID) -> [SpeechLanguage] {
        model.languages.filter { isInstalled(model, language: $0) }
    }

    static func size(of directory: URL) -> Int64 {
        guard let items = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.totalFileAllocatedSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in items {
            total += Int64((try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0)
        }
        return total
    }

    /// Phonon: Ordnername je Sprache (40m) bzw. „en-31m“.
    static func phononKey(_ model: SpeechModelID, _ language: SpeechLanguage) -> String {
        model == .phonon31m ? "en-31m" : language.rawValue
    }

    /// Stimmen eines installierten Phonon-Modells (aus voices.json).
    static func phononVoices(_ key: String) -> [String] {
        let url = phonon(key).appendingPathComponent("raw/voices.json")
        guard let data = try? Data(contentsOf: url),
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return list.compactMap { $0["name"] as? String }
    }
}

/// Lädt, prüft und entfernt Modelle; Zustand für die Modellkarten.
@MainActor
final class SpeechModelStore: ObservableObject {
    static let shared = SpeechModelStore()

    /// Zustand je Modell und (bei Sprachpaketen) Sprache: Schlüssel „model“ bzw. „model/de“.
    @Published private(set) var states: [String: SpeechModelState] = [:]
    /// Gemessener Echtzeitfaktor je Engine (über 1 = schneller als Abspielen).
    @Published var realtimeFactors: [String: Double] = UserDefaults.standard.dictionary(forKey: "speechRealtimeFactors") as? [String: Double] ?? [:] {
        didSet { UserDefaults.standard.set(realtimeFactors, forKey: "speechRealtimeFactors") }
    }
    private var tasks: [String: Task<Void, Never>] = [:]

    static func key(_ model: SpeechModelID, _ language: SpeechLanguage?) -> String {
        language.map { "\(model.rawValue)/\($0.rawValue)" } ?? model.rawValue
    }

    func state(_ model: SpeechModelID, language: SpeechLanguage? = nil) -> SpeechModelState {
        if let state = states[Self.key(model, language)] { return state }
        return SpeechModelPaths.isInstalled(model, language: language) ? .ready : .notInstalled
    }

    func refresh() { objectWillChange.send() }

    func isSlow(_ engine: SpeechEngineID) -> Bool {
        (realtimeFactors[engine.rawValue] ?? 2) < 1
    }

    // MARK: Laden

    func install(_ model: SpeechModelID, language: SpeechLanguage? = nil) {
        let key = Self.key(model, language)
        guard tasks[key] == nil else { return }
        states[key] = .downloading(0, L("Starte …"))
        tasks[key] = Task { [weak self] in
            do {
                try await SpeechModelInstaller.install(model, language: language) { progress, step in
                    Task { @MainActor in self?.states[key] = .downloading(progress, step) }
                }
                self?.states[key] = nil
                if SpeechModelID.speaking.contains(model) {
                    for language in language.map({ [$0] }) ?? model.languages { SpeechEngineHost.shared.prewarm(language, settings: ReadAloudController.shared.settings) }
                }
            } catch is CancellationError {
                self?.states[key] = nil
            } catch let error as SpeechModelInstaller.InstallError {
                switch error {
                case .noToken: self?.states[key] = .noToken
                case .termsRequired(let repo): self?.states[key] = .termsRequired(repo)
                case .failed(let message): self?.states[key] = .failed(message)
                }
            } catch {
                self?.states[key] = .failed(UserFacingError.reason(error))
            }
            self?.tasks[key] = nil
            self?.refresh()
        }
    }

    func cancel(_ model: SpeechModelID, language: SpeechLanguage? = nil) {
        let key = Self.key(model, language)
        tasks[key]?.cancel()
        tasks[key] = nil
        states[key] = nil
    }

    func remove(_ model: SpeechModelID, language: SpeechLanguage? = nil) async {
        if let engine = model.engine { await SpeechEngineHost.shared.unload(engine) }
        if model.isTranscription { await TranscriptionService.shared.unload() }
        for directory in SpeechModelPaths.directories(for: model, language: language) {
            try? FileManager.default.removeItem(at: directory)
        }
        states[Self.key(model, language)] = nil
        refresh()
    }

    /// Liegt das Modell schon in einer anderen App auf diesem Mac?
    func isOnThisMac(_ model: SpeechModelID, language: SpeechLanguage? = nil) -> Bool {
        SpeechModelSources.find(model, language: language) != nil
    }

    /// Einmal nach dem Einschalten: Was andere Apps schon geladen haben, steht sofort bereit. Danach nie
    /// wieder von selbst – gelöscht bleibt gelöscht.
    func adoptLocalModels(speaking: Bool, transcription: Bool, language: SpeechLanguage) {
        // Der Merker liegt bei den Modellen im Datenordner: Test- und Demo-Starts teilen sich die
        // UserDefaults mit der echten App und hätten ihn dort für den Nutzer verbraucht.
        func firstTime(_ name: String) -> Bool {
            let marker = SpeechModelPaths.root.appendingPathComponent(".adopted-" + name)
            guard !FileManager.default.fileExists(atPath: marker.path) else { return false }
            try? FileManager.default.createDirectory(at: SpeechModelPaths.root, withIntermediateDirectories: true)
            return FileManager.default.createFile(atPath: marker.path, contents: nil)
        }
        if speaking, firstTime("voices") {
            if !SpeechModelID.speaking.contains(where: { SpeechModelPaths.isInstalled($0) }) {
                for (model, lang) in [(SpeechModelID.supertonic3, SpeechLanguage?.none), (.phonon40m, language)]
                where isOnThisMac(model, language: lang) { install(model, language: lang) }
            }
        }
        if transcription, firstTime("transcription") {
            if !SpeechModelID.transcription.contains(where: { SpeechModelPaths.isInstalled($0) }),
               let found = SpeechModelID.transcription.first(where: { isOnThisMac($0) }) { install(found) }
        }
    }

    func size(_ model: SpeechModelID) -> Int64 {
        SpeechModelPaths.directories(for: model, language: nil).reduce(0) { $0 + SpeechModelPaths.size(of: $1) }
    }
}

/// Die eigentlichen Downloads (ohne Oberfläche, testbar).
nonisolated enum SpeechModelInstaller {
    enum InstallError: LocalizedError, Equatable {
        case noToken
        case termsRequired(String)
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .noToken: L("Für dieses Modell braucht Verso einen Hugging-Face-Token.")
            case .termsRequired(let repo): L("Bitte die Bedingungen von \(repo) auf Hugging Face akzeptieren.")
            case .failed(let message): message
            }
        }
    }

    typealias Progress = @Sendable (Double, String) -> Void

    static func install(_ model: SpeechModelID, language: SpeechLanguage?, progress: @escaping Progress) async throws {
        // Schon durch eine andere App geladen: übernehmen statt noch einmal laden.
        if let source = SpeechModelSources.find(model, language: language) {
            progress(0.1, L("Übernehme von diesem Mac …"))
            try await adopt(model, language: language, from: source, progress)
            progress(1, L("Fertig"))
            return
        }
        switch model {
        case .supertonic3:
            try await installSupertonic(progress)
        case .kokoro:
            progress(0.05, L("Lade Kokoro …"))
            let directory = SpeechModelPaths.kokoro
            let manager = KokoroAneManager(variant: .english, directory: directory)
            try await manager.initialize()
            await manager.cleanup()
            try SpeechModelPaths.writeMarker(directory, version: "fluidaudio-0.18.7")
        case .pocket:
            let languages = language.map { [$0] } ?? [.de]
            for lang in languages {
                progress(0.05, L("Lade Pocket TTS (\(lang.title)) …"))
                let directory = SpeechModelPaths.pocket(lang)
                let manager = PocketTtsManager(defaultVoice: PocketVoices.native(lang), language: PocketVoices.pack(lang),
                                               directory: directory)
                try await manager.initialize()
                await manager.cleanup()
                try SpeechModelPaths.writeMarker(directory, version: "fluidaudio-0.18.7")
            }
        case .phonon40m, .phonon31m:
            let lang = model == .phonon31m ? .en : (language ?? .de)
            try await installPhonon(model, language: lang, progress)
        case .parakeet, .parakeetUltra, .parakeetV2:
            guard let folder = SpeechModelPaths.parakeetFolder(model) else { return }
            progress(0.02, L("Lade \(model.title) …"))
            _ = try await AsrModels.download(to: folder.models, version: folder.version) { update in
                progress(0.02 + 0.95 * update.fractionCompleted, L("Lade \(model.title) …"))
            }
            try SpeechModelPaths.writeMarker(folder.home, version: "fluidaudio-0.18.7")
        case .nemotron:
            progress(0.02, L("Lade \(model.title) …"))
            _ = try await StreamingNemotronMultilingualAsrManager.downloadVariant(languageCode: "de-DE", chunkMs: 1120, to: SpeechModelPaths.nemotron) { update in
                progress(0.02 + 0.95 * update.fractionCompleted, L("Lade \(model.title) …"))
            }
            try SpeechModelPaths.writeMarker(SpeechModelPaths.nemotron, version: "fluidaudio-0.18.7")
        case .appleSpeech:
            progress(0.1, L("macOS lädt die Sprachdaten …"))
            try await AppleTranscriber.install([.de, .en])
            try SpeechModelPaths.writeMarker(SpeechModelPaths.appleSpeech, version: "macos")
        }
        progress(1, L("Fertig"))
    }

    /// Übernimmt fertige Dateien einer anderen App. Auf demselben Laufwerk klont APFS sie – das
    /// dauert einen Augenblick und belegt keinen zusätzlichen Platz.
    private static func adopt(_ model: SpeechModelID, language: SpeechLanguage?, from source: URL, _ progress: @escaping Progress) async throws {
        let fm = FileManager.default
        guard let target = SpeechModelPaths.directories(for: model, language: language).first else { return }
        try? fm.removeItem(at: target)
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        do {
            switch model {
            case .phonon40m:
                let key = SpeechModelPaths.phononKey(model, language ?? .de)
                let raw = target.appendingPathComponent("raw", isDirectory: true)
                try fm.createDirectory(at: raw, withIntermediateDirectories: true)
                for file in SpeechModelSources.phononFiles { try fm.copyItem(at: source.appendingPathComponent(file), to: raw.appendingPathComponent(file)) }
                let ready = source.appendingPathComponent("coreml", isDirectory: true)
                if fm.fileExists(atPath: ready.appendingPathComponent("bundle.json").path) {
                    try fm.copyItem(at: ready, to: SpeechModelPaths.phononCoreML(key))
                } else {
                    try await exportPhonon(key, progress)
                }
            default:
                try fm.copyItem(at: source, to: target.appendingPathComponent(source.lastPathComponent, isDirectory: true))
            }
            try SpeechModelPaths.writeMarker(target, version: "adopted")
        } catch {
            try? fm.removeItem(at: target)
            throw error
        }
    }

    private static func installSupertonic(_ progress: @escaping Progress) async throws {
        let directory = SpeechModelPaths.supertonic
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        progress(0.02, L("Lade Supertonic 3 …"))
        try await Supertonic3ResourceDownloader.ensureModels(directory: directory) { update in
            progress(0.02 + 0.8 * update.fractionCompleted, L("Lade Supertonic 3 …"))
        }
        for (index, voice) in Supertonic3Voice.allCases.enumerated() {
            try Task.checkCancellation()
            progress(0.82 + 0.17 * Double(index) / Double(Supertonic3Voice.allCases.count), L("Stimme \(voice.rawValue)"))
            try await Supertonic3ResourceDownloader.downloadVoiceStyle(voice, directory: directory)
        }
        try SpeechModelPaths.writeMarker(directory, version: "fluidaudio-0.18.7")
    }

    /// Phonon: Modell und Stimmen von Hugging Face laden, dann mit dem mitgelieferten Exporter
    /// in ein Core-ML-Paket für die Neural Engine umwandeln.
    private static func installPhonon(_ model: SpeechModelID, language: SpeechLanguage, _ progress: @escaping Progress) async throws {
        let key = SpeechModelPaths.phononKey(model, language)
        let repo = model == .phonon31m ? "gradium/phonon-31m-en" : "gradium/phonon-40m-\(language.rawValue)"
        if model == .phonon40m {
            guard HuggingFaceAccount.hasToken else { throw InstallError.noToken }
            switch await HuggingFaceAccount.access(to: repo) {
            case .granted: break
            case .termsRequired: throw InstallError.termsRequired(repo)
            case .signedOut: throw InstallError.noToken
            case .unreachable: throw InstallError.failed(L("Hugging Face ist nicht erreichbar."))
            }
        }
        guard exporterURL != nil else { throw InstallError.failed(L("Der Core-ML-Export fehlt in dieser App-Version.")) }
        let directory = SpeechModelPaths.phonon(key)
        let raw = directory.appendingPathComponent("raw", isDirectory: true)
        let voices = raw.appendingPathComponent("voices", isDirectory: true)
        try? FileManager.default.removeItem(at: directory)
        try FileManager.default.createDirectory(at: voices, withIntermediateDirectories: true)
        do {
            let files = ["config.json", "tokenizer.json", "model.q8.gguf", "default-voice.safetensors"]
            for (index, file) in files.enumerated() {
                try Task.checkCancellation()
                progress(0.05 + 0.5 * Double(index) / Double(files.count), L("Lade \(file) …"))
                try await HuggingFaceAccount.download(repo: repo, file: file, to: raw.appendingPathComponent(file))
            }
            progress(0.6, L("Lade Stimmen …"))
            let catalogURL = raw.appendingPathComponent("voices.jsonl")
            try await HuggingFaceAccount.download(repo: "gradium/phonon-voices", file: "voices.jsonl", to: catalogURL)
            var entries: [[String: Any]] = []
            for line in (try String(contentsOf: catalogURL, encoding: .utf8)).split(separator: "\n") {
                guard let data = line.data(using: .utf8),
                      let entry = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      entry["language"] as? String == language.rawValue,
                      let name = entry["name"] as? String, let file = entry["filename"] as? String else { continue }
                try Task.checkCancellation()
                try await HuggingFaceAccount.download(repo: "gradium/phonon-voices", file: file,
                                                      to: voices.appendingPathComponent("\(name).safetensors"))
                entries.append(["name": name, "gender": entry["gender"] as? String ?? "", "locale": entry["locale"] as? String ?? ""])
            }
            let list = try JSONSerialization.data(withJSONObject: entries, options: [.prettyPrinted])
            try list.write(to: raw.appendingPathComponent("voices.json"))
            try await exportPhonon(key, progress)
            try SpeechModelPaths.writeMarker(directory, version: "ptts-0.9.0")
        } catch let error as HuggingFaceAccount.HuggingFaceError where error.needsAccess {
            try? FileManager.default.removeItem(at: directory)
            throw InstallError.termsRequired(repo)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    /// Wandelt die Rohdateien (`raw/`) in ein Core-ML-Paket für die Neural Engine um.
    private static func exportPhonon(_ key: String, _ progress: @escaping Progress) async throws {
        guard let exporter = exporterURL else { throw InstallError.failed(L("Der Core-ML-Export fehlt in dieser App-Version.")) }
        progress(0.8, L("Bereite die Neural Engine vor …"))
        let directory = SpeechModelPaths.phonon(key)
        let raw = directory.appendingPathComponent("raw", isDirectory: true)
        let staging = directory.appendingPathComponent("coreml.partial", isDirectory: true)
        let status = try await runProcess(exporter, arguments: [
            "--model", raw.path, "--quant", "q8", "--voices", raw.appendingPathComponent("voices").path, staging.path,
        ], environment: ["RUST_LOG": "warn"])
        guard status == 0, FileManager.default.fileExists(atPath: staging.appendingPathComponent("bundle.json").path) else {
            throw InstallError.failed(status < 0 ? L("Der Core-ML-Export ist abgestürzt.") : L("Der Core-ML-Export ist fehlgeschlagen (\(Int(status)))."))
        }
        try FileManager.default.moveItem(at: staging, to: SpeechModelPaths.phononCoreML(key))
    }

    /// Mitgelieferter Exporter in `Contents/MacOS`.
    static var exporterURL: URL? {
        let url = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("phonon-coreml-export")
        return url.flatMap { FileManager.default.isExecutableFile(atPath: $0.path) ? $0 : nil }
    }

    private static func runProcess(_ executable: URL, arguments: [String], environment: [String: String]) async throws -> Int32 {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments
            var env = ProcessInfo.processInfo.environment
            for (key, value) in environment { env[key] = value }
            process.environment = env
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { finished in
                let status = finished.terminationReason == .uncaughtSignal ? -finished.terminationStatus : finished.terminationStatus
                continuation.resume(returning: status)
            }
            do { try process.run() } catch { continuation.resume(throwing: error) }
        }
    }
}

/// Pocket-TTS-Sprachpakete und ihre eigene Stimme.
nonisolated enum PocketVoices {
    static func pack(_ language: SpeechLanguage) -> PocketTtsLanguage {
        switch language {
        case .de: .german
        case .en: .english
        case .fr: .french24L
        case .es: .spanish
        case .it: .italian
        }
    }

    static func native(_ language: SpeechLanguage) -> String {
        switch language {
        case .de: "juergen"
        case .fr: "estelle"
        case .es: "lola"
        case .it: "marius"
        case .en: "alba"
        }
    }

    /// Alle Stimmen gibt es in jeder Sprache; FluidAudio lädt die kleine Stimmdatei beim ersten Satz nach.
    static let all: [(name: String, female: Bool)] = [
        ("alba", true), ("anna", true), ("azelma", true), ("bill_boerst", false), ("caro_davy", true), ("charles", false),
        ("cosette", true), ("eponine", true), ("estelle", true), ("eve", true), ("fantine", true), ("george", false),
        ("jane", true), ("javert", false), ("jean", false), ("juergen", false), ("lola", true), ("marius", false),
        ("mary", true), ("michael", false), ("paul", false), ("rafael", false), ("stuart_bell", false), ("vera", true),
    ]

    /// Die Muttersprachstimme zuerst.
    static func voices(_ language: SpeechLanguage) -> [String] {
        [native(language)] + all.map(\.name).filter { $0 != native(language) }
    }

    static func displayName(_ name: String) -> String {
        name == "juergen" ? "Jürgen" : name.split(separator: "_").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }
}

/// Sprachmodelle, die andere Apps schon auf diesen Mac geladen haben.
nonisolated enum SpeechModelSources {
    static let phononFiles = ["config.json", "tokenizer.json", "model.q8.gguf", "default-voice.safetensors", "voices", "voices.json"]

    /// Test-Haken.
    nonisolated(unsafe) static var baseOverride: URL?
    private static var base: URL? {
        if let baseOverride { return baseOverride }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    }

    static func find(_ model: SpeechModelID, language: SpeechLanguage?) -> URL? {
        guard let base else { return nil }
        let forge = base.appendingPathComponent("AudiobookForge/models", isDirectory: true)
        let fluid = base.appendingPathComponent("FluidAudio/Models", isDirectory: true)
        let folder: URL, needed: [String]
        switch model {
        case .supertonic3:
            folder = forge.appendingPathComponent("supertonic-coreml/supertonic-3")
            needed = ["Vocoder.mlmodelc", "TextEncoder_v2.mlmodelc", "DurationPredictor_v2.mlmodelc", "VectorEstimatorVariants", "tts.json", "unicode_indexer.json", "voice_styles"]
        case .phonon40m:
            folder = forge.appendingPathComponent("phonon/\((language ?? .de).rawValue)")
            needed = phononFiles
        case .parakeet, .parakeetUltra, .parakeetV2:
            guard let version = SpeechModelPaths.parakeetFolder(model)?.version else { return nil }
            folder = fluid.appendingPathComponent(AsrModels.defaultCacheDirectory(for: version).lastPathComponent)
            needed = ["Preprocessor.mlmodelc", "Encoder.mlmodelc", "Decoder.mlmodelc", "parakeet_vocab.json"]
        case .nemotron:
            folder = fluid.appendingPathComponent("nemotron-multilingual/latin/1120ms")
            needed = ["metadata.json", "encoder.mlmodelc", "tokenizer.json"]
        case .phonon31m, .pocket, .kokoro, .appleSpeech:
            return nil
        }
        return needed.allSatisfy { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) } ? folder : nil
    }
}
