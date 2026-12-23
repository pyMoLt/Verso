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
        case .notInstalled(let name): L("\(name) ist noch nicht geladen. Lade es unter Einstellungen → Modelle → Vorlesen.")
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

    /// Installierte Stimmen einer Sprache, beste zuerst.
    nonisolated static func voices(_ language: SpeechLanguage) -> [SpeechVoice] {
        let standard = AVSpeechSynthesisVoice(language: language.systemLocale)?.identifier
        func voiceRank(_ voice: AVSpeechSynthesisVoice) -> Int {
            rank(isNovelty: voice.voiceTraits.contains(.isNoveltyVoice), identifier: voice.identifier,
                 quality: voice.quality.rawValue, isSystemDefault: voice.identifier == standard)
        }
        return AVSpeechSynthesisVoice.speechVoices()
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
    private var manager: Supertonic3Manager?
    private var styles: [String: Supertonic3VoiceStyle] = [:]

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
        if manager == nil {
            let manager = Supertonic3Manager(directory: directory, computeUnits: .cpuAndNeuralEngine)
            try await manager.initialize()
            self.manager = manager
        }
        guard let manager else { throw SpeechEngineError.notInstalled("Supertonic 3") }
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
        await manager?.cleanup()
        manager = nil
        styles.removeAll()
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
        return SynthesizedAudio(samples: result.samples, sampleRate: 24_000, wordStarts: nil)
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
        return SynthesizedAudio(samples: samples, sampleRate: Phonon.sampleRate, wordStarts: nil)
    }

    func unload() async { loaded.removeAll() }
}

// MARK: Stille kürzen

nonisolated enum AudioTrim {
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
        return Array(samples[max(0, first - keep)..<min(samples.count, last + keep)])
    }
}

// MARK: - Engines verwalten (Laden, Entladen, Stimmen)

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
    private var memoryPressure: DispatchSourceMemoryPressure?
    var unloadPolicy: ModelUnloadPolicy = .afterIdle

    private init() {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.unloadAll() }
        }
        source.resume()
        memoryPressure = source
    }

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
        let all = voices(language)
        if let chosen = settings.voices[language.rawValue], let match = all.first(where: { $0.id == chosen }) {
            return match
        }
        let store = SpeechModelStore.shared
        return all.first { !store.isSlow($0.engine) } ?? all.first
    }

    func synthesize(_ text: String, voice: SpeechVoice, speed: Double) async throws -> SynthesizedAudio {
        idleTimer?.invalidate()
        let engine = engine(voice.engine)
        let start = Date()
        let audio = try await engine.synthesize(text, voice: voice.name, language: voice.language, speed: speed)
        let elapsed = Date().timeIntervalSince(start)
        if elapsed > 0.05, audio.duration > 0.5 {
            // Tempo-Messung: gleitender Wert, damit ein langsamer erster Satz (Laden) nicht dauerhaft zählt.
            let factor = audio.duration / elapsed
            let store = SpeechModelStore.shared
            let previous = store.realtimeFactors[voice.engine.rawValue]
            store.realtimeFactors[voice.engine.rawValue] = previous.map { max($0, factor * 0.5 + $0 * 0.5) } ?? factor
        }
        return audio
    }

    /// Schon geladene Stimmen (Engine und Sprache).
    private var warm: Set<String> = []

    /// Lädt die Stimme vor, damit der erste Satz nicht darauf wartet. Beim allerersten Mal richtet macOS das
    /// Modell für die Neural Engine ein; das dauert mehrere Sekunden und passiert so unbemerkt.
    func prewarm(_ language: SpeechLanguage, settings: ReadAloudSettings) {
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
            idleTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.unloadAll() }
            }
        case .never: break
        }
    }

    func unload(_ id: SpeechEngineID) async { await engine(id).unload() }

    func unloadAll() {
        let engines: [any SpeechEngine] = [supertonic, pocket, kokoro, phonon40, phonon31]
        warm.removeAll()
        Task { for engine in engines { await engine.unload() } }
    }
}
