import Foundation
import AVFoundation
import Combine
import FluidAudio
import os

// MARK: - Transkription auf dem Gerät (Parakeet und Nemotron über FluidAudio, Apple über macOS)

actor TranscriptionService {
    static let shared = TranscriptionService()

    private enum Loaded {
        /// Die geladenen Modelle; der Erkenner darüber ist leicht und entsteht je Auftrag passend zum Energiemodus.
        case parakeet(AsrModels, SpeechModelID)
        case nemotron(StreamingNemotronMultilingualAsrManager)
        case apple

        var model: SpeechModelID {
            switch self {
            case .parakeet(_, let model): model
            case .nemotron: .nemotron
            case .apple: .appleSpeech
            }
        }
    }

    private var loaded: Loaded?
    /// Laufende Erkennungen und Live-Diktat: Solange bleibt das Modell im Speicher.
    private var running = 0
    private var isLive = false
    private var idleTask: Task<Void, Never>?
    private var unloadPolicy: ModelUnloadPolicy = .afterIdle
    /// Gewählter Erkenner; `nil` = der beste geladene.
    private var preferred: SpeechModelID?
    /// `nil` = automatisch.
    private var language: SpeechLanguage?
    private var appLanguage: SpeechLanguage = .de

    func setUnloadPolicy(_ policy: ModelUnloadPolicy) { unloadPolicy = policy }

    func configure(model: SpeechModelID?, language: SpeechLanguage?, appLanguage: SpeechLanguage) {
        preferred = model
        self.language = language
        self.appLanguage = appLanguage
    }

    /// Der Erkenner, der jetzt drankommt: der gewählte, sonst der beste geladene.
    nonisolated static func active(preferred: SpeechModelID?) -> SpeechModelID? {
        if let preferred, SpeechModelPaths.isInstalled(preferred) { return preferred }
        return SpeechModelID.transcription.first { SpeechModelPaths.isInstalled($0) }
    }

    enum TranscriptionError: LocalizedError {
        case notInstalled
        case unreadable(String)
        case empty

        var errorDescription: String? {
            switch self {
            case .notInstalled: L("Es ist noch kein Spracherkenner geladen. Wähle einen unter Einstellungen → Transkription.")
            case .unreadable(let name): L("„\(name)“ ließ sich nicht als Audio lesen.")
            case .empty: L("In der Aufnahme war keine Sprache zu hören.")
            }
        }
    }

    /// Abschnitt eines Transkripts mit Zeitmarke.
    struct Section: Sendable, Equatable {
        var start: TimeInterval
        var text: String
    }

    var isLoaded: Bool { loaded != nil }

    private func engine() async throws -> Loaded {
        idleTask?.cancel()
        guard let model = Self.active(preferred: preferred) else { throw TranscriptionError.notInstalled }
        if let loaded, loaded.model == model { return loaded }
        await unload()
        let next: Loaded
        switch model {
        case .nemotron:
            guard let folder = SpeechModelPaths.nemotronModels else { throw TranscriptionError.notInstalled }
            let manager = StreamingNemotronMultilingualAsrManager()
            try await manager.loadModels(from: folder)
            next = .nemotron(manager)
        case .appleSpeech:
            next = .apple
        default:
            guard let folder = SpeechModelPaths.parakeetFolder(model) else { throw TranscriptionError.notInstalled }
            // `loadLocal` liest nur diese Dateien. `load` löscht bei einem Fehler alles und lädt ungefragt neu.
            let models = try await Task.detached(priority: .userInitiated) { try AsrModels.loadLocal(from: folder.models, version: folder.version) }.value
            next = .parakeet(models, model)
        }
        loaded = next
        return next
    }

    // MARK: Live-Diktat (nur Nemotron)

    /// Beginnt ein Live-Diktat; `false`, wenn der aktive Erkenner erst am Ende Text liefert.
    func beginLive() async throws -> Bool {
        guard Self.active(preferred: preferred) == .nemotron, case .nemotron(let manager) = try await engine() else { return false }
        await manager.reset()
        await manager.setLanguage(language?.systemLocale)
        isLive = true
        return true
    }

    /// Nimmt neue Samples und gibt den bisherigen Text zurück.
    func feedLive(_ samples: [Float]) async throws -> String {
        guard case .nemotron(let manager)? = loaded else { return "" }
        if !samples.isEmpty { _ = try await manager.process(samples: samples) }
        return await manager.getPartialTranscript()
    }

    func endLive() async throws -> String {
        isLive = false
        guard case .nemotron(let manager)? = loaded else { return "" }
        defer { scheduleUnload() }
        let text = try await manager.finish()
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Diktat verworfen: Das Modell darf wieder aus dem Speicher.
    func cancelLive() {
        guard isLive else { return }
        isLive = false
        scheduleUnload()
    }

    /// 16-kHz-Mono-Samples → Text.
    func transcribe(samples: [Float]) async throws -> String {
        try await transcribeSections(samples: samples).map(\.text).joined(separator: " ")
    }

    /// Text in Abschnitten von etwa `sectionSeconds` mit Zeitmarken.
    func transcribeSections(samples: [Float], sectionSeconds: Double = 60) async throws -> [Section] {
        guard samples.count > 1_600 else { throw TranscriptionError.empty }
        running += 1
        defer { running -= 1; scheduleUnload() }
        let words: [(String, TimeInterval)]
        var text = ""
        switch try await engine() {
        case .parakeet(let models, _):
            (text, words) = try await parakeet(models, samples)
        case .nemotron(let manager):
            await manager.reset()
            await manager.setLanguage(language?.systemLocale)
            _ = try await manager.process(samples: samples)
            let result = try await manager.finishWithTokenTimings()
            text = result.text
            words = buildWordTimings(from: result.timings).map { ($0.word, $0.startTime) }
        case .apple:
            words = try await AppleTranscriber.transcribe(samples, language: language ?? appLanguage)
            text = words.map(\.0).joined(separator: " ")
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw TranscriptionError.empty }
        return words.isEmpty ? [Section(start: 0, text: text)] : Self.sections(from: words, length: sectionSeconds)
    }

    /// Lange Aufnahmen zerlegt der Erkenner selbst in Abschnitte und rechnet mehrere davon zugleich; wie viele,
    /// bestimmt der Energiemodus. Kurze Diktate laufen in einem Stück.
    nonisolated static func parallelSections(sampleCount: Int, energy: EffectiveEnergyProfile) -> Int {
        sampleCount > 60 * 16_000 ? PressureGate.workers(energy.asrWorkers) : 1
    }

    private func parakeet(_ models: AsrModels, _ samples: [Float]) async throws -> (String, [(String, TimeInterval)]) {
        let energy = EnergyState.profile
        let manager = AsrManager(config: ASRConfig(parallelChunkConcurrency: Self.parallelSections(sampleCount: samples.count, energy: energy)), models: models)
        let hint = language.flatMap { Language(rawValue: $0.rawValue) }
        var texts: [String] = [], words: [(String, TimeInterval)] = []
        // Leiser Betrieb beim Energiesparen braucht Pausen, also Teile von etwa einer Minute.
        let pieces = energy.dutyPercent < 100 ? AudioPieces.split(samples, sampleRate: 16_000, seconds: 60) : [0..<samples.count]
        for (index, piece) in pieces.enumerated() {
            try Task.checkCancellation()
            let began = Date()
            var state = TdtDecoderState.make()
            let result = try await manager.transcribe(Array(samples[piece]), decoderState: &state, language: hint)
            texts.append(result.text)
            let offset = Double(piece.lowerBound) / 16_000
            words += buildWordTimings(from: result.tokenTimings ?? []).map { ($0.word, $0.startTime + offset) }
            if index < pieces.count - 1 { try await Task.sleep(for: .seconds(energy.pause(afterWork: Date().timeIntervalSince(began)))) }
        }
        return (texts.joined(separator: " "), words)
    }

    /// Wörter mit Startzeit → Abschnitte (am Satzende nach Ablauf der Länge getrennt).
    nonisolated static func sections(from words: [(String, TimeInterval)], length: Double) -> [Section] {
        var result: [Section] = []
        var current: [String] = []
        var start: TimeInterval = words.first?.1 ?? 0
        for (word, time) in words {
            if current.isEmpty { start = time }
            current.append(word)
            let endsSentence = word.last.map { ".!?".contains($0) } ?? false
            if time - start >= length, endsSentence {
                result.append(Section(start: start, text: current.joined(separator: " ")))
                current = []
            }
        }
        if !current.isEmpty { result.append(Section(start: start, text: current.joined(separator: " "))) }
        return result.map { Section(start: $0.start, text: $0.text.replacingOccurrences(of: " ([,.!?;:])", with: "$1", options: .regularExpression)) }
    }

    /// Bei knappem Speicher: sofort entladen, aber keine laufende Erkennung stören.
    func unloadIfIdle() async {
        guard running == 0, !isLive else { return }
        await unload()
    }

    func unload() async {
        idleTask?.cancel()
        switch loaded {
        case .nemotron(let manager): await manager.cleanup()
        case .parakeet, .apple, nil: break
        }
        loaded = nil
        malloc_zone_pressure_relief(nil, 0)
    }

    private func scheduleUnload() {
        idleTask?.cancel()
        guard running == 0, !isLive else { return }
        switch unloadPolicy {
        case .never: return
        case .afterEach:
            idleTask = Task { [weak self] in await self?.unload() }
            return
        case .afterIdle: break
        }
        idleTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(EnergyState.profile.asrIdleSeconds))
            guard !Task.isCancelled else { return }
            await self?.unload()
        }
    }

    // MARK: Audiodateien lesen

    /// Liest jede Datei mit Tonspur (m4a, mp3, wav, aac, mp4, mov) als 16 kHz mono.
    nonisolated static func samples(from url: URL) async throws -> [Float] {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw TranscriptionError.unreadable(url.lastPathComponent)
        }
        let reader = try AVAssetReader(asset: asset)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        reader.add(output)
        guard reader.startReading() else { throw TranscriptionError.unreadable(url.lastPathComponent) }
        var samples: [Float] = []
        while let buffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            var data = [Float](repeating: 0, count: length / MemoryLayout<Float>.size)
            data.withUnsafeMutableBytes { pointer in
                _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: pointer.baseAddress!)
            }
            samples.append(contentsOf: data)
        }
        guard reader.status == .completed, !samples.isEmpty else { throw TranscriptionError.unreadable(url.lastPathComponent) }
        return samples
    }

    /// Markdown für den Anhang „Transkript – Datei.md“.
    nonisolated static func markdown(fileName: String, sections: [Section]) -> String {
        var lines = ["# " + L("Transkript – \(fileName)"), ""]
        for section in sections {
            let minutes = Int(section.start) / 60, seconds = Int(section.start) % 60
            lines.append(String(format: "**[%02d:%02d]** ", minutes, seconds) + section.text)
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }
}

/// Zerlegt Ton an leisen Stellen.
nonisolated enum AudioPieces {
    /// Stücke von etwa `seconds`. Geschnitten wird im Umkreis von zwei Sekunden dort, wo es am leisesten ist, damit
    /// kein Wort zerfällt. Der letzte Rest bleibt am vorigen Stück, wenn er kürzer als ein halbes ist.
    static func split(_ samples: [Float], sampleRate: Int, seconds: Double) -> [Range<Int>] {
        let length = max(1, Int(seconds * Double(sampleRate))), radius = min(length / 4, 2 * sampleRate), window = max(1, sampleRate / 10)
        var pieces: [Range<Int>] = [], start = 0
        while samples.count - start > length + length / 2 {
            let target = start + length
            var quietest = target, lowest = Float.infinity
            for begin in stride(from: target - radius, through: min(samples.count, target + radius) - window, by: window / 2) {
                let energy = samples[begin..<begin + window].reduce(Float(0)) { $0 + $1 * $1 }
                if energy < lowest { (lowest, quietest) = (energy, begin + window / 2) }
            }
            pieces.append(start..<quietest)
            start = quietest
        }
        return pieces + [start..<samples.count]
    }
}

// MARK: - Diktat über das Mikrofon

@MainActor
final class DictationRecorder: ObservableObject {
    static let shared = DictationRecorder()

    @Published private(set) var isRecording = false
    @Published private(set) var isTranscribing = false
    @Published private(set) var level: Float = 0
    /// Bisher erkannter Text beim Live-Diktat (Nemotron).
    @Published private(set) var partial = ""
    private var engine: AVAudioEngine?
    private var liveTask: Task<Bool, Never>?
    private let sink = DictationSampleSink()

    /// Startet die Aufnahme (fragt beim ersten Mal nach der Mikrofon-Erlaubnis).
    func start() async throws {
        guard !isRecording else { return }
        let granted = await AVCaptureDevice.requestAccess(for: .audio)
        guard granted else { throw DictationError.noPermission }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard let tap = Self.tap(from: inputFormat, sink: sink, onLevel: { [weak self] peak in
            Task { @MainActor in self?.level = peak }
        }) else { throw DictationError.noInput }
        _ = sink.take()
        input.installTap(onBus: 0, bufferSize: 4_096, format: inputFormat, block: tap)
        engine.prepare()
        try engine.start()
        self.engine = engine
        isRecording = true
        partial = ""
        // Läuft neben der Aufnahme her. Klappt es nicht, bleibt der Ton im Puffer und wird am Ende erkannt.
        liveTask = Task { [weak self] in
            guard (try? await TranscriptionService.shared.beginLive()) == true else { return false }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 700_000_000)
                guard let self, self.isRecording else { break }
                if let text = try? await TranscriptionService.shared.feedLive(self.sink.take()) { self.partial = text }
            }
            return true
        }
    }

    /// Aufnahme-Baustein: rechnet jeden Puffer auf 16 kHz mono um. Läuft auf dem Audio-Thread, deshalb
    /// ausdrücklich ohne Bindung an den Main-Actor.
    nonisolated static func tap(from inputFormat: AVAudioFormat, sink: DictationSampleSink,
                                onLevel: @escaping @Sendable (Float) -> Void) -> AVAudioNodeTapBlock? {
        // Kein Eingabegerät: macOS meldet dann 0 Hz oder 0 Kanäle.
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0,
              let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: inputFormat, to: target) else { return nil }
        return { buffer, _ in
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * 16_000 / inputFormat.sampleRate + 16)
            guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
            var fed = false
            var error: NSError?
            converter.convert(to: output, error: &error) { _, status in
                if fed { status.pointee = .noDataNow; return nil }
                fed = true
                status.pointee = .haveData
                return buffer
            }
            guard error == nil, let channel = output.floatChannelData else { return }
            let samples = Array(UnsafeBufferPointer(start: channel[0], count: Int(output.frameLength)))
            sink.append(samples)
            onLevel(samples.map(abs).max() ?? 0)
        }
    }

    /// Beendet die Aufnahme und gibt den erkannten Text zurück.
    func stop() async throws -> String {
        guard isRecording, let engine else { return "" }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        self.engine = nil
        isRecording = false
        level = 0
        isTranscribing = true
        defer { isTranscribing = false; partial = "" }
        let task = liveTask
        liveTask = nil
        if await task?.value == true {
            _ = try await TranscriptionService.shared.feedLive(sink.take())
            return try await TranscriptionService.shared.endLive()
        }
        return try await TranscriptionService.shared.transcribe(samples: sink.take())
    }

    func cancel() {
        liveTask?.cancel()
        liveTask = nil
        partial = ""
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        isRecording = false
        level = 0
        _ = sink.take()
        Task { await TranscriptionService.shared.cancelLive() }
    }

    enum DictationError: LocalizedError {
        case noPermission, noInput

        var errorDescription: String? {
            switch self {
            case .noPermission: L("Verso darf das Mikrofon nicht nutzen. Erlaube es in den Systemeinstellungen unter Datenschutz → Mikrofon.")
            case .noInput: L("Kein Mikrofon gefunden.")
            }
        }
    }
}

/// Sammelt Mikrofon-Samples aus dem Audio-Thread.
nonisolated final class DictationSampleSink: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Float] = []

    func append(_ new: [Float]) {
        lock.lock(); defer { lock.unlock() }
        samples.append(contentsOf: new)
    }

    func take() -> [Float] {
        lock.lock(); defer { lock.unlock() }
        let result = samples
        samples = []
        return result
    }
}
