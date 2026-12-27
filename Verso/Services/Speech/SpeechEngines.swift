import Foundation
import AVFoundation
import CoreML
import FluidAudio
import PhononTTS
import os

// MARK: - Sprach-Engines

/// Eine Engine spricht einen Satz in einer Sprache mit einer Stimme.
protocol SpeechEngine: Actor {
    nonisolated var id: SpeechEngineID { get }
    func synthesize(_ text: String, voice: String, language: SpeechLanguage, speed: Double) async throws -> SynthesizedAudio
    func unload() async
}

enum SpeechEngineError: LocalizedError {
    case notInstalled(String)
    case noVoice
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .notInstalled(let name): L("\(name) ist noch nicht geladen. Lade es unter Einstellungen → Vorlesen.")
        case .noVoice: L("Für diese Sprache ist keine Stimme installiert.")
        case .failed(let reason): L("Vorlesen fehlgeschlagen: \(reason)")
        }
    }
}

// MARK: macOS-Stimmen

actor AppleSpeechEngine: SpeechEngine {
    nonisolated let id: SpeechEngineID = .apple
    private let synthesizer = AVSpeechSynthesizer()

    /// Rang einer Stimme (kleiner = besser): natürliche Stimmen vor den Roboterstimmen (Eloquence:
    /// „Shelley“, „Rocko“ …) und Spaßstimmen („Zarvox“, „Bells“ …), dann die Qualität, dann die
    /// Standardstimme von macOS. Die erste Stimme liest vor, solange der Nutzer keine wählt.
    nonisolated static func rank(isNovelty: Bool, identifier: String, quality: Int, isSystemDefault: Bool) -> Int {
        let robotic = isNovelty || identifier.contains(".eloquence.") || identifier.contains(".speech.synthesis.voice.")
        let tiny = identifier.contains(".super-compact.") ? 3 : 0
        return (isNovelty ? 200 : robotic ? 100 : 0) + tiny - quality * 10 - (isSystemDefault ? 5 : 0)
    }

    /// Installierte Stimmen einer Sprache, beste zuerst. Kommt sofort aus dem Speicher und ist leer, bis
    /// `AppleVoiceCache` fertig geladen hat.
    nonisolated static func voices(_ language: SpeechLanguage) -> [SpeechVoice] { AppleVoiceCache.shared.voices(language) }

    /// Aus der Stimmenliste von macOS ausgesucht und sortiert.
    fileprivate nonisolated static func ranked(_ all: [AVSpeechSynthesisVoice], _ language: SpeechLanguage) -> [SpeechVoice] {
        let standard = AVSpeechSynthesisVoice(language: language.systemLocale)?.identifier
        func voiceRank(_ voice: AVSpeechSynthesisVoice) -> Int {
            rank(isNovelty: voice.voiceTraits.contains(.isNoveltyVoice), identifier: voice.identifier,
                 quality: voice.quality.rawValue, isSystemDefault: voice.identifier == standard)
        }
        return all
            .filter { $0.language.hasPrefix(language.localePrefix) }
            .map { (voice: $0, rank: voiceRank($0)) }
            .sorted { ($0.rank, $0.voice.name) < ($1.rank, $1.voice.name) }
            .map(\.voice)
            .map { voice in
                let quality: String
                switch voice.quality {
                case .premium: quality = " · " + L("Premium")
                case .enhanced: quality = " · " + L("Erweitert")
                default: quality = ""
                }
                return SpeechVoice(engine: .apple, language: language, name: voice.identifier,
                                   displayName: "\(voice.name) (\(voice.language))\(quality)")
            }
    }

    func synthesize(_ text: String, voice: String, language: SpeechLanguage, speed: Double) async throws -> SynthesizedAudio {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(identifier: voice)
            ?? AVSpeechSynthesisVoice(language: language.rawValue)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        let collector = AppleSpeechCollector(text: text)
        let synthesizer = self.synthesizer
        return try await withCheckedThrowingContinuation { continuation in
            synthesizer.write(utterance, toBufferCallback: { buffer in
                collector.append(buffer, continuation: continuation)
            }, toMarkerCallback: { markers in
                collector.add(markers)
            })
        }
    }

    func unload() async {}
}

extension Notification.Name {
    /// Die Stimmen von macOS sind geladen oder haben sich geändert.
    nonisolated static let appleVoicesChanged = Notification.Name("AppleVoicesChanged")
}

/// Stimmen von macOS im Speicher. Die Abfrage beim System kann mehrere Sekunden dauern, deshalb läuft sie
/// einmal im Hintergrund und nur dann erneut, wenn macOS geänderte Stimmen meldet.
nonisolated final class AppleVoiceCache: @unchecked Sendable {
    static let shared = AppleVoiceCache()

    private let lock = NSLock()
    private var voices: [SpeechLanguage: [SpeechVoice]]?
    private var loading: Task<Void, Never>?

    private init() {
        NotificationCenter.default.addObserver(forName: AVSpeechSynthesizer.availableVoicesDidChangeNotification, object: nil, queue: nil) { [weak self] _ in
            self?.reload()
        }
    }

    /// Sofort, was bekannt ist. Beim ersten Mal stößt das die Abfrage an.
    func voices(_ language: SpeechLanguage) -> [SpeechVoice] {
        if let known = lock.withLock({ voices }) { return known[language] ?? [] }
        _ = request()
        return []
    }

    /// Wartet, bis die Stimmen da sind.
    func load() async {
        if lock.withLock({ voices != nil }) { return }
        await request().value
    }

    private func request() -> Task<Void, Never> {
        lock.withLock {
            if let loading { return loading }
            let task = Task.detached(priority: .utility) { [weak self] in
                let all = AVSpeechSynthesisVoice.speechVoices()
                var found: [SpeechLanguage: [SpeechVoice]] = [:]
                for language in SpeechLanguage.allCases { found[language] = AppleSpeechEngine.ranked(all, language) }
                self?.store(found)
            }
            loading = task
            return task
        }
    }

    private func store(_ found: [SpeechLanguage: [SpeechVoice]]) {
        let isNew = lock.withLock {
            defer { voices = found; loading = nil }
            return voices != found
        }
        if isNew { NotificationCenter.default.post(name: .appleVoicesChanged, object: nil) }
    }

    /// Bis die neue Liste da ist, gilt die alte.
    private func reload() {
        guard lock.withLock({ voices != nil }) else { return }
        _ = request()
    }
}

/// Sammelt Puffer und Wort-Markierungen von `AVSpeechSynthesizer.write`.
private nonisolated final class AppleSpeechCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Float] = []
    private var sampleRate: Double = 22_050
    private var wordOffsets: [Int] = []
    private var finished = false
    let text: String

    init(text: String) { self.text = text }

    func add(_ markers: [AVSpeechSynthesisMarker]) {
        lock.lock(); defer { lock.unlock() }
        for marker in markers where marker.mark == .word {
            wordOffsets.append(Int(marker.byteSampleOffset))
        }
    }

    func append(_ buffer: AVAudioBuffer, continuation: CheckedContinuation<SynthesizedAudio, Error>) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        guard let pcm = buffer as? AVAudioPCMBuffer, pcm.frameLength > 0 else {
            // Leerer Puffer = Ende.
            finished = true
            let rate = sampleRate
            let audio = SynthesizedAudio(samples: samples, sampleRate: rate,
                                         wordStarts: wordOffsets.isEmpty ? nil : wordOffsets.map { Double($0) / rate })
            lock.unlock()
            continuation.resume(returning: audio)
            return
        }
        sampleRate = pcm.format.sampleRate
        let count = Int(pcm.frameLength)
        if let floats = pcm.floatChannelData {
            samples.append(contentsOf: UnsafeBufferPointer(start: floats[0], count: count))
        } else if let ints = pcm.int16ChannelData {
            samples.append(contentsOf: UnsafeBufferPointer(start: ints[0], count: count).map { Float($0) / 32_768 })
        }
        lock.unlock()
    }
}

// MARK: Supertonic 3 (FluidAudio, Core ML)

actor SupertonicEngine: SpeechEngine {
    nonisolated let id: SpeechEngineID = .supertonic3
    /// Fertig geladene Instanzen, die gerade nichts zu tun haben. Eine Instanz spricht immer nur einen Satz;
    /// für mehrere Sätze zugleich gibt es mehrere.
    private var idle: [Supertonic3Manager] = []
    private var styles: [String: Supertonic3VoiceStyle] = [:]
    /// Steigt beim Entladen: Instanzen von davor kommen nicht zurück in den Vorrat.
    private var epoch = 0

    nonisolated static let speakers: [(id: String, name: String, female: Bool)] = [
        ("F1", "Clara", true), ("M1", "Henrik", false), ("F2", "Hannah", true), ("M2", "Jakob", false),
        ("F3", "Maren", true), ("M3", "Simon", false), ("F4", "Sofie", true), ("M4", "Niklas", false),
        ("F5", "Elena", true), ("M5", "David", false),
    ]

    nonisolated static func voices(_ language: SpeechLanguage) -> [SpeechVoice] {
        speakers.map { SpeechVoice(engine: .supertonic3, language: language, name: $0.id, displayName: $0.name, isFemale: $0.female) }
    }

    func synthesize(_ text: String, voice: String, language: SpeechLanguage, speed: Double) async throws -> SynthesizedAudio {
        let directory = SpeechModelPaths.supertonic
        guard SpeechModelPaths.isInstalled(directory) else { throw SpeechEngineError.notInstalled("Supertonic 3") }
        let began = epoch
        let manager = try await borrow(from: directory)
        do {
            let audio = try await speak(text, voice: voice, language: language, with: manager, directory: directory)
            await giveBack(manager, from: began)
            return audio
        } catch {
            await giveBack(manager, from: began)
            throw error
        }
    }

    private func borrow(from directory: URL) async throws -> Supertonic3Manager {
        if let free = idle.popLast() { return free }
        let manager = Supertonic3Manager(directory: directory, computeUnits: .cpuAndNeuralEngine, vectorEstimator: SpeechModelPaths.supertonicVariant(in: directory))
        try await manager.initialize()
        return manager
    }

    private func giveBack(_ manager: Supertonic3Manager, from began: Int) async {
        if began == epoch, idle.count < PressureGate.workers(EnergyState.profile.ttsWorkers) { idle.append(manager) } else { await manager.cleanup() }
    }

    private func speak(_ text: String, voice: String, language: SpeechLanguage, with manager: Supertonic3Manager, directory: URL) async throws -> SynthesizedAudio {
        let style: Supertonic3VoiceStyle
        if let cached = styles[voice] {
            style = cached
        } else {
            let resolved = Supertonic3Voice(name: voice) ?? .default
            style = try await Supertonic3ResourceDownloader.loadVoiceStyle(resolved, directory: directory)
            styles[voice] = style
        }
        let result = try await manager.synthesize(text: text, language: language.rawValue, style: style,
                                                  speed: Float(Supertonic3Constants.defaultSpeed))
        return SynthesizedAudio(samples: AudioTrim.trimSilence(result.samples, sampleRate: Supertonic3Constants.sampleRate),
                                sampleRate: Double(Supertonic3Constants.sampleRate), wordStarts: nil)
    }

    func unload() async {
        epoch += 1
        let released = idle
        idle = []
        styles.removeAll()
        for manager in released { await manager.cleanup() }
    }
}

// MARK: Pocket TTS (FluidAudio)

actor PocketEngine: SpeechEngine {
    nonisolated let id: SpeechEngineID = .pocket
    private var managers: [SpeechLanguage: PocketTtsManager] = [:]

    nonisolated static func voices(_ language: SpeechLanguage) -> [SpeechVoice] {
        PocketVoices.voices(language).map {
            let name = $0
            return SpeechVoice(engine: .pocket, language: language, name: name, displayName: PocketVoices.displayName(name),
                               isFemale: PocketVoices.all.first { $0.name == name }?.female)
        }
    }

    func synthesize(_ text: String, voice: String, language: SpeechLanguage, speed: Double) async throws -> SynthesizedAudio {
        let directory = SpeechModelPaths.pocket(language)
        guard SpeechModelPaths.isInstalled(directory) else { throw SpeechEngineError.notInstalled("Pocket TTS (\(language.title))") }
        let manager: PocketTtsManager
        if let existing = managers[language] {
            manager = existing
        } else {
            manager = PocketTtsManager(defaultVoice: PocketVoices.native(language), language: PocketVoices.pack(language),
                                       directory: directory)
            try await manager.initialize()
            managers[language] = manager
        }
        let result = try await manager.synthesizeDetailed(text: text, voice: voice)
        return SynthesizedAudio(samples: AudioTrim.trimSilence(result.samples, sampleRate: 24_000), sampleRate: 24_000, wordStarts: nil)
    }

    func unload() async {
        for manager in managers.values { await manager.cleanup() }
        managers.removeAll()
    }
}

// MARK: Kokoro (FluidAudio, Englisch)

actor KokoroEngine: SpeechEngine {
    nonisolated let id: SpeechEngineID = .kokoro
    private var manager: KokoroAneManager?

    nonisolated static let englishVoices: [(id: String, name: String)] = [
        ("af_heart", "Heart"), ("af_bella", "Bella"), ("af_nicole", "Nicole"), ("am_michael", "Michael"),
        ("am_fenrir", "Fenrir"), ("am_puck", "Puck"), ("bf_emma", "Emma (UK)"), ("bm_george", "George (UK)"),
        ("bm_fable", "Fable (UK)"), ("af_alloy", "Alloy"), ("af_sarah", "Sarah"), ("af_sky", "Sky"), ("am_adam", "Adam"),
        ("am_onyx", "Onyx"), ("bf_lily", "Lily (UK)"), ("bm_daniel", "Daniel (UK)"),
    ]

    nonisolated static func voices(_ language: SpeechLanguage) -> [SpeechVoice] {
        guard language == .en else { return [] }
        return englishVoices.map {
            SpeechVoice(engine: .kokoro, language: .en, name: $0.id, displayName: $0.name, isFemale: $0.id.dropFirst().hasPrefix("f"))
        }
    }

    func synthesize(_ text: String, voice: String, language: SpeechLanguage, speed: Double) async throws -> SynthesizedAudio {
        let directory = SpeechModelPaths.kokoro
        guard SpeechModelPaths.isInstalled(directory) else { throw SpeechEngineError.notInstalled("Kokoro") }
        if manager == nil {
            let manager = KokoroAneManager(variant: .english, directory: directory)
            try await manager.initialize()
            self.manager = manager
        }
        guard let manager else { throw SpeechEngineError.notInstalled("Kokoro") }
        let result = try await manager.synthesizeDetailed(text: text, voice: voice)
        return SynthesizedAudio(samples: result.samples, sampleRate: Double(result.sampleRate), wordStarts: nil)
    }

    func unload() async {
        await manager?.cleanup()
        manager = nil
    }
}

// MARK: Phonon (xn-ptts, Neural Engine)

actor PhononEngine: SpeechEngine {
    nonisolated let id: SpeechEngineID
    private var loaded: [String: Phonon] = [:]

    init(id: SpeechEngineID) { self.id = id }

    nonisolated static func voices(_ engine: SpeechEngineID, _ language: SpeechLanguage) -> [SpeechVoice] {
        let model: SpeechModelID = engine == .phonon31m ? .phonon31m : .phonon40m
        guard model.languages.contains(language) else { return [] }
        let key = SpeechModelPaths.phononKey(model, language)
        return SpeechModelPaths.phononVoices(key).map {
            SpeechVoice(engine: engine, language: language, name: $0, displayName: $0)
        }
    }

    private static func phononLanguage(_ language: SpeechLanguage) -> PhononTTS.Language {
        switch language {
        case .de: .german
        case .fr: .french
        case .es: .spanish
        case .it: .italian
        case .en: .english
        }
    }

    func synthesize(_ text: String, voice: String, language: SpeechLanguage, speed: Double) async throws -> SynthesizedAudio {
        let model: SpeechModelID = id == .phonon31m ? .phonon31m : .phonon40m
        let key = SpeechModelPaths.phononKey(model, language)
        let directory = SpeechModelPaths.phononCoreML(key)
        guard SpeechModelPaths.isInstalled(SpeechModelPaths.phonon(key)) else {
            throw SpeechEngineError.notInstalled("\(model.title) (\(language.title))")
        }
        let phonon: Phonon
        if let existing = loaded[key] {
            phonon = existing
        } else {
            phonon = try await Phonon.load(models: directory, language: Self.phononLanguage(language), computeUnit: .neuralEngine)
            loaded[key] = phonon
        }
        let wanted = voice.precomposedStringWithCanonicalMapping.lowercased()
        if let match = phonon.voices.first(where: { $0.precomposedStringWithCanonicalMapping.lowercased() == wanted }),
           phonon.voice != match {
            try await phonon.setVoice(match)
        }
        let samples = try await phonon.synthesize(text)
        return SynthesizedAudio(samples: AudioTrim.trimSilence(samples, sampleRate: Int(Phonon.sampleRate)), sampleRate: Phonon.sampleRate, wordStarts: nil)
    }

    func unload() async { loaded.removeAll() }
}

// MARK: Stille kürzen

nonisolated enum AudioTrim {
    /// Kürzt lange Stille am Anfang und Ende. An jeder Schnittkante blendet der Ton weich ein oder aus: Ein
    /// harter Schnitt knackt und nimmt leisen Konsonanten den Ansatz.
    static func trimSilence(_ samples: [Float], sampleRate: Int, thresholdDB: Float = -48, keepSeconds: Double = 0.08) -> [Float] {
        guard !samples.isEmpty else { return samples }
        let threshold = powf(10, thresholdDB / 20)
        let window = max(1, Int(Double(sampleRate) * 0.02))
        var firstLoud: Int?
        var lastLoud: Int?
        var offset = 0
        while offset < samples.count {
            let end = min(samples.count, offset + window)
            var peak: Float = 0
            for index in offset..<end where abs(samples[index]) > peak { peak = abs(samples[index]) }
            if peak > threshold {
                if firstLoud == nil { firstLoud = offset }
                lastLoud = end
            }
            offset = end
        }
        guard let first = firstLoud, let last = lastLoud else { return samples }
        let keep = Int(Double(sampleRate) * keepSeconds)
        let start = max(0, first - keep), end = min(samples.count, last + keep)
        var result = Array(samples[start..<end])
        if start > 0 { fade(&result, seconds: 0.010, sampleRate: sampleRate, isIn: true) }
        if end < samples.count { fade(&result, seconds: 0.015, sampleRate: sampleRate, isIn: false) }
        return result
    }

    /// Blende als halbe Kosinuswelle, höchstens ein Viertel des Tons lang.
    private static func fade(_ samples: inout [Float], seconds: Double, sampleRate: Int, isIn: Bool) {
        let length = min(Int(Double(sampleRate) * seconds), samples.count / 4)
        for step in 0..<length {
            let gain = 0.5 * (1 - cosf(.pi * Float(step) / Float(length)))
            samples[isIn ? step : samples.count - 1 - step] *= gain
        }
    }
}

// MARK: - Engines verwalten (Laden, Entladen, Stimmen)

/// Misst nur Sätze, die mit geladenem Modell beginnen. Beim ersten Satz lädt es noch, und beim allerersten richtet
/// macOS die Neural Engine ein: Gemessen wäre jedes Modell zu langsam und verlöre seinen Platz als Standardstimme.
nonisolated struct SpeechSpeedMeter {
    private var loaded: Set<SpeechEngineID> = []

    /// Ob der jetzt beginnende Satz zählt.
    func begin(_ engine: SpeechEngineID) -> Bool { loaded.contains(engine) }
    mutating func finished(_ engine: SpeechEngineID) { loaded.insert(engine) }
    mutating func unloaded(_ engine: SpeechEngineID) { loaded.remove(engine) }
}

@MainActor
final class SpeechEngineHost {
    static let shared = SpeechEngineHost()

    private let apple = AppleSpeechEngine()
    private let supertonic = SupertonicEngine()
    private let pocket = PocketEngine()
    private let kokoro = KokoroEngine()
    private let phonon40 = PhononEngine(id: .phonon40m)
    private let phonon31 = PhononEngine(id: .phonon31m)
    private var idleTimer: Timer?
    var unloadPolicy: ModelUnloadPolicy = .afterIdle

    /// Nur Tests: feste Stimme und erfundener Ton statt echter Modelle.
    struct Stub {
        var voice: SpeechVoice
        var synthesize: @Sendable (String) async throws -> SynthesizedAudio
    }
    var stub: Stub?

    private init() {}

    func engine(_ id: SpeechEngineID) -> any SpeechEngine {
        switch id {
        case .apple: apple
        case .supertonic3: supertonic
        case .pocket: pocket
        case .kokoro: kokoro
        case .phonon40m: phonon40
        case .phonon31m: phonon31
        }
    }

    /// Alle Stimmen einer Sprache aus installierten Engines (macOS-Stimmen immer).
    func voices(_ language: SpeechLanguage) -> [SpeechVoice] {
        var result: [SpeechVoice] = []
        if SpeechModelPaths.isInstalled(.phonon40m, language: language) { result += PhononEngine.voices(.phonon40m, language) }
        if language == .en, SpeechModelPaths.isInstalled(.phonon31m) { result += PhononEngine.voices(.phonon31m, .en) }
        if SpeechModelPaths.isInstalled(.supertonic3) { result += SupertonicEngine.voices(language) }
        if SpeechModelPaths.isInstalled(.pocket, language: language) { result += PocketEngine.voices(language) }
        if language == .en, SpeechModelPaths.isInstalled(.kokoro) { result += KokoroEngine.voices(.en) }
        result += AppleSpeechEngine.voices(language)
        return result
    }

    /// Gewählte Stimme oder die beste installierte (langsame Engines nicht als Standard).
    func voice(for language: SpeechLanguage, settings: ReadAloudSettings) -> SpeechVoice? {
        if let stub { return stub.voice }
        let all = voices(language)
        if let chosen = settings.voices[language.rawValue], let match = all.first(where: { $0.id == chosen }) {
            return match
        }
        let store = SpeechModelStore.shared
        return all.first { !store.isSlow($0.engine) } ?? all.first
    }

    func synthesize(_ text: String, voice: SpeechVoice, speed: Double) async throws -> SynthesizedAudio {
        idleTimer?.invalidate()
        if let stub { return try await stub.synthesize(text) }
        let engine = engine(voice.engine)
        let start = Date(), counts = meter.begin(voice.engine)
        let audio = try await engine.synthesize(text, voice: voice.name, language: voice.language, speed: speed)
        let elapsed = Date().timeIntervalSince(start)
        meter.finished(voice.engine)
        if counts, elapsed > 0.05, audio.duration > 0.5 {
            let factor = audio.duration / elapsed
            let store = SpeechModelStore.shared
            let previous = store.realtimeFactors[voice.engine.rawValue]
            store.realtimeFactors[voice.engine.rawValue] = previous.map { max($0, factor * 0.5 + $0 * 0.5) } ?? factor
        }
        return audio
    }

    /// Welche Sätze für die Tempo-Messung zählen.
    private var meter = SpeechSpeedMeter()

    /// Schon geladene Stimmen (Engine und Sprache).
    private var warm: Set<String> = []

    /// Lädt die Stimme vor, damit der erste Satz nicht darauf wartet. Beim allerersten Mal richtet macOS das
    /// Modell für die Neural Engine ein; das dauert mehrere Sekunden und passiert so unbemerkt.
    /// Auf Verdacht (`isSpeculative`) nicht beim Energiesparen.
    func prewarm(_ language: SpeechLanguage, settings: ReadAloudSettings, isSpeculative: Bool = true) {
        guard !isSpeculative || EnergyState.profile.ttsPrewarms else { return }
        guard let voice = voice(for: language, settings: settings), voice.engine != .apple, !ReadAloudController.shared.isActive else { return }
        let key = "\(voice.engine.rawValue)-\(language.rawValue)"
        guard warm.insert(key).inserted else { return }
        Task {
            _ = try? await engine(voice.engine).synthesize("Hallo.", voice: voice.name, language: language, speed: 1)
            if !ReadAloudController.shared.isActive { finishedSpeaking() }
        }
    }

    /// Nach einem Vorlesen: Regel anwenden.
    func finishedSpeaking() {
        idleTimer?.invalidate()
        switch unloadPolicy {
        case .afterEach: unloadAll()
        case .afterIdle:
            idleTimer = Timer.scheduledTimer(withTimeInterval: EnergyState.profile.ttsIdleSeconds, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.unloadAll() }
            }
        case .never: break
        }
    }

    func unload(_ id: SpeechEngineID) async {
        meter.unloaded(id)
        await engine(id).unload()
    }

    func unloadAll() {
        let engines: [any SpeechEngine] = [supertonic, pocket, kokoro, phonon40, phonon31]
        warm.removeAll()
        engines.forEach { meter.unloaded($0.id) }
        Task {
            for engine in engines { await engine.unload() }
            // Freigegebene Blöcke gibt der Allokator sonst erst bei Gelegenheit an macOS zurück.
            malloc_zone_pressure_relief(nil, 0)
        }
    }
}
