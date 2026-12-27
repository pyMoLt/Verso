import AVFoundation
import XCTest
@testable import Verso

/// Vorlauf und Parallelität beim Vorlesen, Schnitt und Aufteilung von Ton.
final class SpeechScalingTests: XCTestCase {
    // MARK: Vorlauf

    func testWindowEndsAfterLookahead() {
        func next(_ current: Int, ahead: Int?, done: Set<Int>, start: Int = 0, count: Int = 20) -> Int? {
            ReadAloudWindow.next(start: start, current: current, count: count, ahead: ahead) { done.contains($0) }
        }
        XCTAssertEqual(next(0, ahead: 2, done: []), 0)
        XCTAssertEqual(next(0, ahead: 2, done: [0, 1]), 2)
        XCTAssertNil(next(0, ahead: 2, done: [0, 1, 2]), "Vorlauf voll")
        XCTAssertEqual(next(1, ahead: 2, done: [0, 1, 2]), 3, "Die Wiedergabe rückt vor")
        XCTAssertEqual(next(0, ahead: 2, done: [0, 2]), 1, "Lücken zuerst")
        XCTAssertEqual(next(6, ahead: 2, done: [6, 7, 8], start: 6), 5, "Zwei Sätze davor für das Zurückspringen")
        XCTAssertNil(next(6, ahead: 2, done: [4, 5, 6, 7, 8], start: 6))
        XCTAssertNil(next(20, ahead: 4, done: []), "Alles gelesen, es fehlt neuer Text")
        XCTAssertEqual(next(0, ahead: nil, done: Set(0..<19)), 19, "Ganz erzeugen hat keine Grenze")
        XCTAssertNil(next(0, ahead: 8, done: [], count: 0))
    }

    /// Zählt, welche Sätze erzeugt wurden und wie viele zugleich in Arbeit waren.
    private actor Studio {
        private(set) var made: [String] = []
        private(set) var mostAtOnce = 0
        private var active = 0
        func speak(_ text: String, seconds: Double, pause: Duration) async throws -> SynthesizedAudio {
            made.append(text)
            active += 1
            mostAtOnce = max(mostAtOnce, active)
            defer { active -= 1 }
            try await Task.sleep(for: pause)
            return SynthesizedAudio(samples: [Float](repeating: 0, count: Int(24_000 * seconds)), sampleRate: 24_000)
        }
    }

    /// Lässt vorlesen, ohne dass je ein echtes Modell oder Ton im Spiel ist.
    @MainActor private func read(tier: ResolvedEnergyTier, start: ReadAloudStart, seconds: Double = 30, sentences: Int = 14) async throws -> (made: Int, atOnce: Int, state: ReadAloudController.State) {
        let before = EnergyState.profile, controller = ReadAloudController.shared, host = SpeechEngineHost.shared, studio = Studio()
        let settings = controller.settings, factors = SpeechModelStore.shared.realtimeFactors
        EnergyState.update(EffectiveEnergyProfile(tier: tier, hardware: VersoHardwareProfile(chipName: "Apple M5 Pro", physicalMemoryGB: 48, coreTiers: [], totalCores: 12, isDesktop: false)), omlxWatts: nil)
        PressureGate.levelOverride = 1
        SpeechModelStore.shared.realtimeFactors["supertonic3"] = 50
        host.stub = .init(voice: SpeechVoice(engine: .supertonic3, language: .de, name: "F1", displayName: "Clara")) { try await studio.speak($0, seconds: seconds, pause: .milliseconds(20)) }
        controller.isMuted = true
        controller.settings.start = start
        defer {
            controller.stop()
            controller.isMuted = false
            controller.settings = settings
            host.stub = nil
            PressureGate.levelOverride = nil
            SpeechModelStore.shared.realtimeFactors = factors
            EnergyState.update(before, omlxWatts: nil)
        }
        let text = (0..<sentences).map { "Dies ist der Satz Nummer \($0) in diesem längeren Text." }.joined(separator: " ")
        controller.start(messageId: UUID(), sessionId: UUID(), markdown: text)
        XCTAssertEqual(controller.segments.count, sentences)
        try await Task.sleep(for: .milliseconds(700))
        return (await studio.made.count, await studio.mostAtOnce, controller.state)
    }

    @MainActor func testSavingEnergyStaysTwoSentencesAhead() async throws {
        let run = try await read(tier: .saver, start: .buffered)
        XCTAssertEqual(run.made, 3, "Der laufende Satz und zwei voraus")
        XCTAssertEqual(run.atOnce, 1)
        XCTAssertEqual(run.state, .playing)
    }

    @MainActor func testMaximumMakesSeveralSentencesAtOnce() async throws {
        let run = try await read(tier: .maximum, start: .instant)
        XCTAssertEqual(run.made, 9, "Der laufende Satz und acht voraus")
        XCTAssertEqual(run.atOnce, 4)
    }

    @MainActor func testCompleteMakesEverything() async throws {
        let run = try await read(tier: .balanced, start: .complete, seconds: 2)
        XCTAssertEqual(run.made, 14)
        XCTAssertEqual(run.atOnce, 2)
        XCTAssertEqual(run.state, .playing)
    }

    /// Rückt die Wiedergabe weiter, geht die Erzeugung von selbst weiter.
    @MainActor func testGenerationFollowsPlayback() async throws {
        let run = try await read(tier: .saver, start: .instant, seconds: 0.1, sentences: 8)
        XCTAssertGreaterThan(run.made, 3)
    }

    // MARK: Ton schneiden

    func testTrimmingFadesOnlyAtCuts() {
        let rate = 24_000, silence = [Float](repeating: 0, count: rate), tone = [Float](repeating: 0.5, count: rate)
        let cut = AudioTrim.trimSilence(silence + tone + silence, sampleRate: rate)
        XCTAssertLessThan(cut.count, tone.count + rate / 4)
        XCTAssertEqual(cut.first, 0)
        XCTAssertEqual(cut.last, 0)
        XCTAssertEqual(cut[cut.count / 2], 0.5)
        XCTAssertEqual(AudioTrim.trimSilence(tone, sampleRate: rate), tone, "Ohne Schnitt bleibt der Ton unberührt")
    }

    /// Sehr kurzer Ton: Ohne Vorlauf liegt der Schnitt am Ton selbst, die Blende steigt gleichmäßig.
    func testFadeRisesSmoothly() {
        let rate = 1_000, audio = [Float](repeating: 0, count: 200) + [Float](repeating: 1, count: 400) + [Float](repeating: 0, count: 200)
        let cut = AudioTrim.trimSilence(audio, sampleRate: rate, keepSeconds: 0)
        XCTAssertEqual(cut.count, 400)
        for index in 1..<10 { XCTAssertGreaterThan(cut[index], cut[index - 1]) }
        XCTAssertEqual(cut[12], 1)
        XCTAssertLessThan(cut[398], cut[390])
    }

    // MARK: Transkription

    func testLongRecordingsUseSeveralWorkers() {
        defer { PressureGate.levelOverride = nil }
        PressureGate.levelOverride = 1
        let hardware = VersoHardwareProfile(chipName: "Apple M5 Pro", physicalMemoryGB: 48, coreTiers: [], totalCores: 15, isDesktop: false)
        func sections(_ seconds: Int, _ tier: ResolvedEnergyTier) -> Int {
            TranscriptionService.parallelSections(sampleCount: seconds * 16_000, energy: EffectiveEnergyProfile(tier: tier, hardware: hardware))
        }
        XCTAssertEqual(sections(45, .maximum), 1, "Diktate laufen in einem Stück")
        XCTAssertEqual([sections(600, .saver), sections(600, .balanced), sections(600, .maximum)], [1, 2, 4])
        PressureGate.levelOverride = 2
        XCTAssertEqual(sections(600, .maximum), 1)
    }

    func testAudioIsSplitWhereItIsQuiet() {
        let rate = 1_000
        var samples = [Float](repeating: 0.4, count: 200 * rate)
        for index in (58_600..<59_000) { samples[index] = 0 }
        let pieces = AudioPieces.split(samples, sampleRate: rate, seconds: 60)
        XCTAssertEqual(pieces.first?.lowerBound, 0)
        XCTAssertEqual(pieces.last?.upperBound, samples.count)
        for (left, right) in zip(pieces, pieces.dropFirst()) { XCTAssertEqual(left.upperBound, right.lowerBound, "Nichts fehlt, nichts doppelt") }
        XCTAssertTrue((58_600..<59_000).contains(pieces[0].upperBound), "\(pieces[0])")
        XCTAssertEqual(AudioPieces.split(Array(samples.prefix(80 * rate)), sampleRate: rate, seconds: 60).count, 1, "Kein kurzer Rest")
        XCTAssertEqual(AudioPieces.split([], sampleRate: rate, seconds: 60), [0..<0])
    }

    // MARK: Angaben auf den Karten

    func testSpeedIsRelativeAndMeasured() {
        XCTAssertEqual(SpeechSpeed.shown(.veryFast, measuredFactor: nil), .veryFast)
        XCTAssertEqual(SpeechSpeed.shown(.veryFast, measuredFactor: 40), .veryFast)
        XCTAssertEqual(SpeechSpeed.shown(.aboveRealtime, measuredFactor: 0.7), .underRealtime)
        XCTAssertEqual(SpeechModelID.supertonic3.license, "OpenRAIL-M")
        XCTAssertEqual(SpeechModelID.phonon40m.license, "CC BY-NC 4.0")
        XCTAssertTrue(SpeechModelID.supertonic3.usesNeuralEngine)
    }

    func testOldSupertonicInstallationKeepsSpeaking() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("supertonic-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        XCTAssertFalse(SpeechModelPaths.hasSupertonicForNeuralEngine(in: folder), "Ohne die neue Fassung bleibt es bei der alten")
    }

    @MainActor func testCardsShareTheWidth() {
        XCTAssertEqual(CardGrid<SpeechModelID, Never>.columns(width: 0, minWidth: 250, spacing: 12, limit: 3), 1)
        XCTAssertEqual(CardGrid<SpeechModelID, Never>.columns(width: 511, minWidth: 250, spacing: 12, limit: 3), 1)
        XCTAssertEqual(CardGrid<SpeechModelID, Never>.columns(width: 512, minWidth: 250, spacing: 12, limit: 3), 2)
        XCTAssertEqual(CardGrid<SpeechModelID, Never>.columns(width: 2_000, minWidth: 250, spacing: 12, limit: 3), 3)
    }
}

/// Stimme wechseln, messen und behalten.
@MainActor
final class VoiceChoiceTests: XCTestCase {
    private let clara = SpeechVoice(engine: .supertonic3, language: .de, name: "F1", displayName: "Clara", isFemale: true)
    private let henrik = SpeechVoice(engine: .supertonic3, language: .de, name: "M1", displayName: "Henrik", isFemale: false)

    /// Der erste Satz lädt das Modell noch. Er darf es nicht zu langsam aussehen lassen.
    func testLoadingDoesNotCountAsSlow() {
        var meter = SpeechSpeedMeter()
        XCTAssertFalse(meter.begin(.supertonic3))
        XCTAssertFalse(meter.begin(.supertonic3), "Zugleich begonnene Sätze warten auf dasselbe Laden")
        meter.finished(.supertonic3)
        XCTAssertTrue(meter.begin(.supertonic3))
        XCTAssertFalse(meter.begin(.kokoro))
        meter.unloaded(.supertonic3)
        XCTAssertFalse(meter.begin(.supertonic3))
    }

    private func message(_ voice: SpeechVoice) -> ReadAloudMessageAudio {
        let segments = ReadAloudPreparer.segments(from: "Die Zelle atmet. Sie braucht Sauerstoff.", fixedLanguage: .de, fallback: .de, formulaMode: .simple)
        let tone = SynthesizedAudio(samples: [0.1, 0.2], sampleRate: 2)
        return ReadAloudMessageAudio(segments: segments, audio: [0: tone, 1: tone], durations: [0: 1, 1: 1], voices: [.de: voice])
    }

    /// Auch Antworten, die gerade nicht laufen, verlieren den Ton der alten Stimme.
    func testNewVoiceDropsFinishedAudioEverywhere() {
        var cache = ReadAloudCache()
        let old = UUID(), same = UUID()
        cache[old] = message(clara)
        cache[same] = message(henrik)
        XCTAssertEqual(cache.revoice { _ in henrik }, [old])
        XCTAssertEqual(cache[old]?.audio.count, 0)
        XCTAssertEqual(cache[old]?.voices, [:])
        XCTAssertEqual(cache[same]?.audio.count, 2, "Dieselbe Stimme noch einmal zu wählen, kostet nichts")
    }

    func testRunningTextIsSpokenAgainWithTheNewVoice() async throws {
        let controller = ReadAloudController.shared, host = SpeechEngineHost.shared, settings = controller.settings
        nonisolated final class Log: @unchecked Sendable {
            private let lock = NSLock()
            private var entries: [String] = []
            func add(_ name: String) { lock.withLock { entries.append(name) } }
            func count(_ name: String) -> Int { lock.withLock { entries.filter { $0 == name }.count } }
        }
        let log = Log()
        func use(_ voice: SpeechVoice) {
            host.stub = .init(voice: voice) { _ in log.add(voice.name); return SynthesizedAudio(samples: [Float](repeating: 0.1, count: 48_000), sampleRate: 24_000) }
        }
        controller.isMuted = true
        defer {
            controller.stop()
            host.stub = nil
            controller.settings = settings
            controller.isMuted = false
        }
        use(clara)
        let text = (1...6).map { "Das ist der Satz mit der Nummer \($0) und noch ein paar Worten." }.joined(separator: " ")
        controller.start(messageId: UUID(), sessionId: UUID(), markdown: text)
        for _ in 0..<150 where log.count("F1") < 2 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(controller.currentVoice, clara)
        use(henrik)
        controller.settings.voices["de"] = henrik.id
        for _ in 0..<150 where log.count("M1") < 2 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertGreaterThanOrEqual(log.count("M1"), 2, "Erzeugtes wird mit der neuen Stimme neu gesprochen")
        XCTAssertEqual(controller.currentVoice, henrik)
        XCTAssertTrue(controller.isActive, "Das Vorlesen läuft weiter")
    }

    func testSampleIsPlayableAndNameIsShort() throws {
        let tone = SynthesizedAudio(samples: (0..<24_000).map { sinf(Float($0) * 0.1) * 0.3 }, sampleRate: 24_000)
        XCTAssertEqual(try AVAudioPlayer(data: tone.wavData).duration, 1, accuracy: 0.01)
        XCTAssertEqual(SpeechVoice(engine: .apple, language: .de, name: "x", displayName: "Anna (de-DE)").shortName, "Anna")
    }

    /// Jede Stimme lässt sich anhören, bevor ihr Modell geladen ist. Zwei Modelle ohne mitgelieferte Probe sprechen selbst.
    func testEveryDownloadableVoiceHasASample() {
        for language in SpeechLanguage.allCases {
            for entry in VoiceCatalog.entries(language) where ![.apple, .phonon31m].contains(entry.voice.engine) {
                XCTAssertNotNil(VoiceCatalog.sampleURL(entry.voice), entry.voice.id)
            }
        }
    }
}
